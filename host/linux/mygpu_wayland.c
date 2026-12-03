#define _GNU_SOURCE

#include "mygpu.h"

#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <drm_fourcc.h>
#include <gbm.h>
#include <libdecor.h>
#include <wayland-client.h>
#include <wayland-cursor.h>
#include <xf86drm.h>
#include <xkbcommon/xkbcommon.h>

#include "linux-dmabuf-unstable-v1-client-protocol.h"
#include "pointer-constraints-unstable-v1-client-protocol.h"
#include "relative-pointer-unstable-v1-client-protocol.h"
#include "xdg-decoration-unstable-v1-client-protocol.h"
#include "xdg-shell-client-protocol.h"
#include "viewporter-client-protocol.h"

#ifndef BTN_LEFT
#define BTN_LEFT 0x110
#endif

#define CSD_TITLEBAR_HEIGHT 34
#define CSD_CLOSE_SIZE 22
#define CSD_CLOSE_MARGIN 6
#define WINDOW_BUFFER_COUNT 2u
#define WINDOW_EVENT_CAPACITY 256u
#define WINDOW_DIMENSION_MAX 16384

struct wayland_state {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_subcompositor *subcompositor;
    struct wp_viewporter *viewporter;
    struct wp_viewport *viewport;
    struct wl_surface *titlebar_surface;
    struct wl_subsurface *titlebar_subsurface;
    struct wl_buffer *titlebar_buffer;
    void *titlebar_map;
    size_t titlebar_size;
    struct wl_shm *shm;
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct wl_keyboard *keyboard;
    struct wl_cursor_theme *cursor_theme;
    struct wl_cursor *default_cursor;
    struct wl_surface *cursor_surface;
    struct zwp_relative_pointer_manager_v1 *relative_pointer_manager;
    struct zwp_relative_pointer_v1 *relative_pointer;
    struct zwp_pointer_constraints_v1 *pointer_constraints;
    struct zwp_locked_pointer_v1 *locked_pointer;
    struct zwp_confined_pointer_v1 *confined_pointer;
    struct zwp_linux_dmabuf_v1 *dmabuf;
    struct xdg_wm_base *wm_base;
    struct zxdg_decoration_manager_v1 *decoration_manager;
    struct wl_surface *surface;
    struct xdg_surface *xdg_surface;
    struct xdg_toplevel *toplevel;
    struct zxdg_toplevel_decoration_v1 *decoration;
    struct libdecor *decor_context;
    struct libdecor_frame *decor_frame;
    const char *title;
    const char *app_id;
    bool configured;
    bool decoration_configured;
    bool server_decorated;
    bool use_libdecor;
    bool use_csd;
    bool running;
    bool xrgb8888_seen;
    /* Buffer geometry remains independent of compositor surface geometry. */
    int surface_width;
    int surface_height;
    int content_y;
    int render_width;
    int render_height;
    int window_width;
    int window_height;
    bool scaled;
    bool pointer_on_titlebar;
    int pointer_x;
    int pointer_y;
    uint32_t pointer_enter_serial;
    bool pointer_inside;
    bool pointer_position_valid;
    bool relative_pointer_requested;
    bool pointer_locked;
    bool pointer_confined;
    bool prefer_pointer_lock;
    bool relative_motion_reported;
    bool absolute_fallback_reported;
    bool keyboard_focused;
    struct xkb_context *xkb_context;
    struct xkb_keymap *xkb_keymap;
    struct xkb_state *xkb_state;
    struct mygpu_window_event events[WINDOW_EVENT_CAPACITY];
    unsigned event_head;
    unsigned event_tail;
};

struct buffer {
    int drm_fd;
    int dma_buf_fd;
    struct gbm_device *gbm;
    struct gbm_bo *bo;
    struct wl_buffer *wl_buffer;
    void *map;
    void *map_data;
    uint32_t stride;
    uint64_t modifier;
    uint64_t size;
    void *client_handle;
    bool external;
    bool busy;
    bool acquired;
    bool dma_acquired;
    bool cpu_reading;
    bool cpu_writing;
};

struct mygpu_window {
    struct wayland_state wl;
    struct buffer buffers[WINDOW_BUFFER_COUNT];
    struct buffer *draw_buffer;
    unsigned next_buffer;
    int content_width;
    int content_height;
};

static int dispatch_wayland(struct wayland_state *wl, int timeout_ms);

static int parse_window_dimension(const char *text, int *value)
{
    char *end;
    long parsed;

    if (!text || !*text) {
        return -1;
    }
    for (const char *p = text; *p; ++p) {
        if (*p < '0' || *p > '9') {
            return -1;
        }
    }
    errno = 0;
    parsed = strtol(text, &end, 10);
    if (errno || *end || parsed < 1 || parsed > WINDOW_DIMENSION_MAX) {
        return -1;
    }
    *value = (int)parsed;
    return 0;
}

static int configure_window_size(struct wayland_state *wl, int width, int height)
{
    const char *window_width = getenv("GROAD_WINDOW_WIDTH");
    const char *window_height = getenv("GROAD_WINDOW_HEIGHT");

    wl->render_width = wl->window_width = width;
    wl->render_height = wl->window_height = height;
    if (window_width || window_height) {
        if (parse_window_dimension(window_width, &wl->window_width) != 0 ||
            parse_window_dimension(window_height, &wl->window_height) != 0) {
            fprintf(stderr, "GROAD_WINDOW_WIDTH and GROAD_WINDOW_HEIGHT must "
                    "both be integers in 1..%d\n", WINDOW_DIMENSION_MAX);
            errno = EINVAL;
            return -1;
        }
    }
    wl->scaled = wl->window_width != width || wl->window_height != height;
    return 0;
}

static int logical_surface_height(const struct wayland_state *wl)
{
    return wl->window_height + wl->content_y;
}

static int logical_window_height(const struct wayland_state *wl)
{
    return logical_surface_height(wl) +
        (wl->titlebar_surface ? CSD_TITLEBAR_HEIGHT + 1 : 0);
}

static double content_pointer_x(const struct wayland_state *wl, double x)
{
    return x * wl->render_width / wl->window_width;
}

static double content_pointer_y(const struct wayland_state *wl, double y)
{
    return (y - wl->content_y) * wl->render_height / wl->window_height;
}

static void queue_window_event(struct wayland_state *wl,
                               const struct mygpu_window_event *event)
{
    unsigned next;

    if (!wl || !event) {
        return;
    }
    next = (wl->event_tail + 1u) % WINDOW_EVENT_CAPACITY;
    if (next == wl->event_head) {
        wl->event_head = (wl->event_head + 1u) % WINDOW_EVENT_CAPACITY;
    }
    wl->events[wl->event_tail] = *event;
    wl->event_tail = next;
}

static void fill_rect(void *map, uint32_t stride, int x0, int y0,
                      int w, int h, uint32_t color)
{
    if (!map || w <= 0 || h <= 0) {
        return;
    }

    for (int y = y0; y < y0 + h; ++y) {
        uint32_t *row = (uint32_t *)((uint8_t *)map + (size_t)y * stride);
        for (int x = x0; x < x0 + w; ++x) {
            row[x] = color;
        }
    }
}

static void draw_csd_titlebar(void *map, uint32_t stride, int width)
{
    const uint32_t title = 0xff2d3239u;
    const uint32_t title_hi = 0xff3b414au;
    const uint32_t title_lo = 0xff1d2228u;
    const uint32_t close_bg = 0xffc94747u;
    const uint32_t close_fg = 0xffffffffu;
    const uint32_t border = 0xff11151au;
    int bx;
    int by;

    fill_rect(map, stride, 0, 0, width, CSD_TITLEBAR_HEIGHT, title);
    fill_rect(map, stride, 0, 0, width, 1, title_hi);
    fill_rect(map, stride, 0, CSD_TITLEBAR_HEIGHT - 1, width, 1, title_lo);
    fill_rect(map, stride, 0, CSD_TITLEBAR_HEIGHT, width, 1, border);

    bx = width - CSD_CLOSE_MARGIN - CSD_CLOSE_SIZE;
    by = (CSD_TITLEBAR_HEIGHT - CSD_CLOSE_SIZE) / 2;
    if (bx < 0) {
        return;
    }

    fill_rect(map, stride, bx, by, CSD_CLOSE_SIZE, CSD_CLOSE_SIZE, close_bg);
    for (int i = 5; i < CSD_CLOSE_SIZE - 5; ++i) {
        uint32_t *row_a =
            (uint32_t *)((uint8_t *)map + (size_t)(by + i) * stride);
        uint32_t *row_b =
            (uint32_t *)((uint8_t *)map +
                         (size_t)(by + CSD_CLOSE_SIZE - 1 - i) * stride);
        row_a[bx + i] = close_fg;
        row_a[bx + i + 1] = close_fg;
        row_b[bx + i] = close_fg;
        row_b[bx + i + 1] = close_fg;
    }
}

static bool csd_close_hit(const struct wayland_state *wl, int x, int y)
{
    int bx = wl->window_width - CSD_CLOSE_MARGIN - CSD_CLOSE_SIZE;
    int by = (CSD_TITLEBAR_HEIGHT - CSD_CLOSE_SIZE) / 2;

    if (wl->titlebar_surface && !wl->pointer_on_titlebar) {
        return false;
    }
    return x >= bx && x < bx + CSD_CLOSE_SIZE &&
           y >= by && y < by + CSD_CLOSE_SIZE;
}

static void dmabuf_format(void *data, struct zwp_linux_dmabuf_v1 *dmabuf,
                          uint32_t format)
{
    struct wayland_state *wl = data;

    (void)dmabuf;
    if (format == DRM_FORMAT_XRGB8888) {
        wl->xrgb8888_seen = true;
    }
}

static void dmabuf_modifier(void *data, struct zwp_linux_dmabuf_v1 *dmabuf,
                            uint32_t format, uint32_t modifier_hi,
                            uint32_t modifier_lo)
{
    struct wayland_state *wl = data;

    (void)dmabuf;
    (void)modifier_hi;
    (void)modifier_lo;
    if (format == DRM_FORMAT_XRGB8888) {
        wl->xrgb8888_seen = true;
    }
}

static const struct zwp_linux_dmabuf_v1_listener dmabuf_listener = {
    .format = dmabuf_format,
    .modifier = dmabuf_modifier,
};

static void buffer_release(void *data, struct wl_buffer *wl_buffer)
{
    struct buffer *buf = data;

    (void)wl_buffer;
    buf->busy = false;
}

static const struct wl_buffer_listener buffer_listener = {
    .release = buffer_release,
};

static void wm_ping(void *data, struct xdg_wm_base *wm_base, uint32_t serial)
{
    (void)data;
    xdg_wm_base_pong(wm_base, serial);
}

static const struct xdg_wm_base_listener wm_listener = {
    .ping = wm_ping,
};

static void xdg_surface_configure(void *data, struct xdg_surface *surface,
                                  uint32_t serial)
{
    struct wayland_state *wl = data;

    xdg_surface_ack_configure(surface, serial);
    wl->configured = true;
}

static const struct xdg_surface_listener xdg_surface_listener = {
    .configure = xdg_surface_configure,
};

static void toplevel_configure(void *data, struct xdg_toplevel *toplevel,
                               int32_t width, int32_t height,
                               struct wl_array *states)
{
    (void)data;
    (void)toplevel;
    (void)width;
    (void)height;
    (void)states;
}

static void toplevel_close(void *data, struct xdg_toplevel *toplevel)
{
    struct wayland_state *wl = data;

    (void)toplevel;
    printf("Wayland window close requested by compositor.\n");
    fflush(stdout);
    wl->running = false;
}

static const struct xdg_toplevel_listener toplevel_listener = {
    .configure = toplevel_configure,
    .close = toplevel_close,
};

static void decoration_configure(
    void *data, struct zxdg_toplevel_decoration_v1 *decoration, uint32_t mode)
{
    struct wayland_state *wl = data;

    (void)decoration;
    wl->decoration_configured = true;
    wl->server_decorated =
        mode == ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE;
}

static const struct zxdg_toplevel_decoration_v1_listener decoration_listener = {
    .configure = decoration_configure,
};

static void libdecor_error(struct libdecor *context,
                           enum libdecor_error error,
                           const char *message)
{
    (void)context;
    fprintf(stderr, "libdecor error %d: %s\n", error,
            message ? message : "(no message)");
}

static struct libdecor_interface libdecor_interface = {
    .error = libdecor_error,
};

static void libdecor_frame_configure(
    struct libdecor_frame *frame,
    struct libdecor_configuration *configuration,
    void *user_data)
{
    struct wayland_state *wl = user_data;
    struct libdecor_state *state =
        libdecor_state_new(wl->window_width, logical_surface_height(wl));

    libdecor_frame_commit(frame, state, configuration);
    libdecor_state_free(state);
    wl->configured = true;
}

static void libdecor_frame_close_cb(struct libdecor_frame *frame,
                                    void *user_data)
{
    struct wayland_state *wl = user_data;

    (void)frame;
    printf("Wayland window close requested by libdecor.\n");
    fflush(stdout);
    wl->running = false;
}

static void libdecor_frame_commit_cb(struct libdecor_frame *frame,
                                     void *user_data)
{
    struct wayland_state *wl = user_data;

    (void)frame;
    wl_surface_commit(wl->surface);
}

static void libdecor_frame_dismiss_popup(struct libdecor_frame *frame,
                                         const char *seat_name,
                                         void *user_data)
{
    (void)frame;
    (void)seat_name;
    (void)user_data;
}

static struct libdecor_frame_interface libdecor_frame_interface = {
    .configure = libdecor_frame_configure,
    .close = libdecor_frame_close_cb,
    .commit = libdecor_frame_commit_cb,
    .dismiss_popup = libdecor_frame_dismiss_popup,
};

static void update_pointer_cursor(struct wayland_state *wl)
{
    struct wl_cursor_image *image;
    struct wl_buffer *buffer;

    if (!wl || !wl->pointer || !wl->pointer_inside ||
        wl->pointer_enter_serial == 0) {
        return;
    }
    if (wl->pointer_locked || wl->pointer_confined) {
        wl_pointer_set_cursor(wl->pointer, wl->pointer_enter_serial,
                              NULL, 0, 0);
        return;
    }
    if (!wl->default_cursor || !wl->cursor_surface ||
        wl->default_cursor->image_count == 0) {
        return;
    }

    image = wl->default_cursor->images[0];
    buffer = wl_cursor_image_get_buffer(image);
    if (!buffer) {
        return;
    }
    wl_pointer_set_cursor(wl->pointer, wl->pointer_enter_serial,
                          wl->cursor_surface,
                          (int32_t)image->hotspot_x,
                          (int32_t)image->hotspot_y);
    wl_surface_attach(wl->cursor_surface, buffer, 0, 0);
    wl_surface_damage(wl->cursor_surface, 0, 0,
                      (int32_t)image->width, (int32_t)image->height);
    wl_surface_commit(wl->cursor_surface);
}

static void hide_pointer_cursor(struct wayland_state *wl)
{
    if (!wl || !wl->pointer || !wl->pointer_inside ||
        wl->pointer_enter_serial == 0) {
        return;
    }
    wl_pointer_set_cursor(wl->pointer, wl->pointer_enter_serial, NULL, 0, 0);
}

static void pointer_enter(void *data, struct wl_pointer *pointer,
                          uint32_t serial, struct wl_surface *surface,
                          wl_fixed_t surface_x, wl_fixed_t surface_y)
{
    struct wayland_state *wl = data;

    (void)pointer;
    wl->pointer_on_titlebar = surface == wl->titlebar_surface;
    wl->pointer_x = wl_fixed_to_int(surface_x);
    wl->pointer_y = wl_fixed_to_int(surface_y);
    wl->pointer_enter_serial = serial;
    wl->pointer_inside = true;
    wl->pointer_position_valid = true;
    update_pointer_cursor(wl);
}

static void pointer_leave(void *data, struct wl_pointer *pointer,
                          uint32_t serial, struct wl_surface *surface)
{
    struct wayland_state *wl = data;

    (void)pointer;
    (void)serial;
    (void)surface;
    wl->pointer_inside = false;
    wl->pointer_enter_serial = 0;
    wl->pointer_position_valid = false;
}

static void pointer_motion(void *data, struct wl_pointer *pointer,
                           uint32_t time, wl_fixed_t surface_x,
                           wl_fixed_t surface_y)
{
    struct wayland_state *wl = data;
    struct mygpu_window_event event = {
        .type = MYGPU_WINDOW_EVENT_POINTER_MOTION,
    };
    int next_x = wl_fixed_to_int(surface_x);
    int next_y = wl_fixed_to_int(surface_y);
    bool use_absolute_fallback;

    (void)pointer;
    (void)time;
    use_absolute_fallback = wl->relative_pointer_requested &&
                            !wl->relative_motion_reported;
    if (!wl->pointer_on_titlebar && wl->pointer_position_valid &&
        (!wl->relative_pointer_requested || use_absolute_fallback)) {
        event.data.motion.dx = next_x - wl->pointer_x;
        event.data.motion.dy = next_y - wl->pointer_y;
        /* Camera deltas remain logical pixels, like raw relative motion;
         * absolute positions use the rendering coordinate space.
         */
        if (!wl->relative_pointer_requested) {
            event.data.motion.dx *= (double)wl->render_width / wl->window_width;
            event.data.motion.dy *= (double)wl->render_height / wl->window_height;
        }
        event.data.motion.x = content_pointer_x(wl, next_x);
        event.data.motion.y = content_pointer_y(wl, next_y);
        event.data.motion.relative = wl->relative_pointer_requested;
        if (event.data.motion.dx != 0.0 || event.data.motion.dy != 0.0) {
            if (use_absolute_fallback &&
                !wl->absolute_fallback_reported) {
                printf("Wayland absolute-pointer fallback active, dx=%.3f dy=%.3f\n",
                       event.data.motion.dx, event.data.motion.dy);
                fflush(stdout);
                wl->absolute_fallback_reported = true;
            }
            queue_window_event(wl, &event);
        }
    }
    wl->pointer_x = next_x;
    wl->pointer_y = next_y;
    wl->pointer_position_valid = true;
}

static void pointer_button(void *data, struct wl_pointer *pointer,
                           uint32_t serial, uint32_t time, uint32_t button,
                           uint32_t state)
{
    struct wayland_state *wl = data;
    struct mygpu_window_event event = {
        .type = MYGPU_WINDOW_EVENT_POINTER_BUTTON,
    };

    (void)pointer;
    (void)time;

    if (wl->use_csd && button == BTN_LEFT &&
        state == WL_POINTER_BUTTON_STATE_PRESSED) {
        if (csd_close_hit(wl, wl->pointer_x, wl->pointer_y)) {
            printf("Wayland window close requested by built-in titlebar.\n");
            fflush(stdout);
            wl->running = false;
            wl_display_flush(wl->display);
            return;
        }
        if ((!wl->titlebar_surface || wl->pointer_on_titlebar) &&
            wl->pointer_y >= 0 && wl->pointer_y < CSD_TITLEBAR_HEIGHT &&
            wl->seat && wl->toplevel) {
            xdg_toplevel_move(wl->toplevel, wl->seat, serial);
            wl_display_flush(wl->display);
            return;
        }
    }

    if (wl->pointer_on_titlebar && state == WL_POINTER_BUTTON_STATE_PRESSED) {
        return;
    }
    event.data.button.button = button;
    event.data.button.pressed =
        state == WL_POINTER_BUTTON_STATE_PRESSED;
    queue_window_event(wl, &event);
}

static void pointer_axis(void *data, struct wl_pointer *pointer,
                         uint32_t time, uint32_t axis, wl_fixed_t value)
{
    struct wayland_state *wl = data;
    struct mygpu_window_event event = {
        .type = MYGPU_WINDOW_EVENT_POINTER_AXIS,
    };

    (void)pointer;
    (void)time;
    if (wl->pointer_on_titlebar) {
        return;
    }
    if (axis == WL_POINTER_AXIS_VERTICAL_SCROLL) {
        event.data.axis.y = wl_fixed_to_double(value);
    } else if (axis == WL_POINTER_AXIS_HORIZONTAL_SCROLL) {
        event.data.axis.x = wl_fixed_to_double(value);
    } else {
        return;
    }
    queue_window_event(wl, &event);
}

static void pointer_frame(void *data, struct wl_pointer *pointer)
{
    (void)data;
    (void)pointer;
}

static void pointer_axis_source(void *data, struct wl_pointer *pointer,
                                uint32_t axis_source)
{
    (void)data;
    (void)pointer;
    (void)axis_source;
}

static void pointer_axis_stop(void *data, struct wl_pointer *pointer,
                              uint32_t time, uint32_t axis)
{
    (void)data;
    (void)pointer;
    (void)time;
    (void)axis;
}

static void pointer_axis_discrete(void *data, struct wl_pointer *pointer,
                                  uint32_t axis, int32_t discrete)
{
    (void)data;
    (void)pointer;
    (void)axis;
    (void)discrete;
}

static void pointer_axis_value120(void *data, struct wl_pointer *pointer,
                                  uint32_t axis, int32_t value120)
{
    (void)data;
    (void)pointer;
    (void)axis;
    (void)value120;
}

static void pointer_axis_relative_direction(void *data,
                                            struct wl_pointer *pointer,
                                            uint32_t axis,
                                            uint32_t direction)
{
    (void)data;
    (void)pointer;
    (void)axis;
    (void)direction;
}

static const struct wl_pointer_listener pointer_listener = {
    .enter = pointer_enter,
    .leave = pointer_leave,
    .motion = pointer_motion,
    .button = pointer_button,
    .axis = pointer_axis,
    .frame = pointer_frame,
    .axis_source = pointer_axis_source,
    .axis_stop = pointer_axis_stop,
    .axis_discrete = pointer_axis_discrete,
    .axis_value120 = pointer_axis_value120,
    .axis_relative_direction = pointer_axis_relative_direction,
};

static void relative_pointer_motion(
    void *data, struct zwp_relative_pointer_v1 *relative_pointer,
    uint32_t utime_hi, uint32_t utime_lo, wl_fixed_t dx, wl_fixed_t dy,
    wl_fixed_t dx_unaccel, wl_fixed_t dy_unaccel)
{
    struct wayland_state *wl = data;
    struct mygpu_window_event event = {
        .type = MYGPU_WINDOW_EVENT_POINTER_MOTION,
    };
    double raw_dx;
    double raw_dy;
    double accelerated_dx;
    double accelerated_dy;

    (void)relative_pointer;
    (void)utime_hi;
    (void)utime_lo;
    raw_dx = wl_fixed_to_double(dx_unaccel);
    raw_dy = wl_fixed_to_double(dy_unaccel);
    accelerated_dx = wl_fixed_to_double(dx);
    accelerated_dy = wl_fixed_to_double(dy);
    if (raw_dx == 0.0 && raw_dy == 0.0 &&
        (accelerated_dx != 0.0 || accelerated_dy != 0.0)) {
        raw_dx = accelerated_dx;
        raw_dy = accelerated_dy;
    }
    event.data.motion.dx = raw_dx;
    event.data.motion.dy = raw_dy;
    if (wl->pointer_on_titlebar) {
        return;
    }
    event.data.motion.x = content_pointer_x(wl, wl->pointer_x);
    event.data.motion.y = content_pointer_y(wl, wl->pointer_y);
    event.data.motion.relative = true;
    if (!wl->relative_motion_reported &&
        (raw_dx != 0.0 || raw_dy != 0.0)) {
        printf("Wayland relative motion active: dx=%.3f dy=%.3f\n",
               raw_dx, raw_dy);
        fflush(stdout);
        wl->relative_motion_reported = true;
    }
    queue_window_event(wl, &event);
}

static const struct zwp_relative_pointer_v1_listener relative_pointer_listener = {
    .relative_motion = relative_pointer_motion,
};

static void locked_pointer_locked(
    void *data, struct zwp_locked_pointer_v1 *locked_pointer)
{
    struct wayland_state *wl = data;

    (void)locked_pointer;
    if (!wl->pointer_locked) {
        printf("Wayland pointer lock active.\n");
        fflush(stdout);
    }
    wl->pointer_locked = true;
    hide_pointer_cursor(wl);
}

static void locked_pointer_unlocked(
    void *data, struct zwp_locked_pointer_v1 *locked_pointer)
{
    struct wayland_state *wl = data;

    (void)locked_pointer;
    if (wl->pointer_locked) {
        printf("Wayland pointer lock released.\n");
        fflush(stdout);
    }
    wl->pointer_locked = false;
    update_pointer_cursor(wl);
}

static const struct zwp_locked_pointer_v1_listener locked_pointer_listener = {
    .locked = locked_pointer_locked,
    .unlocked = locked_pointer_unlocked,
};

static void confined_pointer_confined(
    void *data, struct zwp_confined_pointer_v1 *confined_pointer)
{
    struct wayland_state *wl = data;

    (void)confined_pointer;
    if (!wl->pointer_confined) {
        printf("Wayland pointer confinement active "
               "(relative + absolute-compatible).\n");
        fflush(stdout);
    }
    wl->pointer_confined = true;
    hide_pointer_cursor(wl);
}

static void confined_pointer_unconfined(
    void *data, struct zwp_confined_pointer_v1 *confined_pointer)
{
    struct wayland_state *wl = data;

    (void)confined_pointer;
    if (wl->pointer_confined) {
        printf("Wayland pointer confinement released.\n");
        fflush(stdout);
    }
    wl->pointer_confined = false;
    update_pointer_cursor(wl);
}

static const struct zwp_confined_pointer_v1_listener
confined_pointer_listener = {
    .confined = confined_pointer_confined,
    .unconfined = confined_pointer_unconfined,
};

static void update_relative_pointer(struct wayland_state *wl)
{
    bool can_enable;

    if (!wl) {
        return;
    }
    can_enable = wl->relative_pointer_requested && wl->keyboard_focused &&
                 wl->pointer && wl->surface &&
                 wl->relative_pointer_manager && wl->pointer_constraints;
    if (can_enable && !wl->relative_pointer) {
        wl->relative_pointer =
            zwp_relative_pointer_manager_v1_get_relative_pointer(
                wl->relative_pointer_manager, wl->pointer);
        if (wl->relative_pointer) {
            zwp_relative_pointer_v1_add_listener(
                wl->relative_pointer, &relative_pointer_listener, wl);
        }
    }
    if (can_enable && wl->prefer_pointer_lock &&
        !wl->locked_pointer && !wl->confined_pointer) {
        wl->locked_pointer = zwp_pointer_constraints_v1_lock_pointer(
            wl->pointer_constraints, wl->surface, wl->pointer, NULL,
            ZWP_POINTER_CONSTRAINTS_V1_LIFETIME_PERSISTENT);
        if (wl->locked_pointer) {
            zwp_locked_pointer_v1_add_listener(
                wl->locked_pointer, &locked_pointer_listener, wl);
            hide_pointer_cursor(wl);
        }
    }
    if (can_enable && !wl->prefer_pointer_lock &&
        !wl->confined_pointer && !wl->locked_pointer) {
        wl->confined_pointer =
            zwp_pointer_constraints_v1_confine_pointer(
                wl->pointer_constraints, wl->surface, wl->pointer, NULL,
                ZWP_POINTER_CONSTRAINTS_V1_LIFETIME_PERSISTENT);
        if (wl->confined_pointer) {
            zwp_confined_pointer_v1_add_listener(
                wl->confined_pointer, &confined_pointer_listener, wl);
            hide_pointer_cursor(wl);
        }
    }
    if (!can_enable && wl->locked_pointer) {
        zwp_locked_pointer_v1_destroy(wl->locked_pointer);
        wl->locked_pointer = NULL;
        wl->pointer_locked = false;
        update_pointer_cursor(wl);
    }
    if (!can_enable && wl->confined_pointer) {
        zwp_confined_pointer_v1_destroy(wl->confined_pointer);
        wl->confined_pointer = NULL;
        wl->pointer_confined = false;
        update_pointer_cursor(wl);
    }
    if (!can_enable && wl->relative_pointer) {
        zwp_relative_pointer_v1_destroy(wl->relative_pointer);
        wl->relative_pointer = NULL;
    }
}

static void keyboard_keymap(void *data, struct wl_keyboard *keyboard,
                            uint32_t format, int fd, uint32_t size)
{
    struct wayland_state *wl = data;
    char *mapping;
    struct xkb_keymap *keymap;
    struct xkb_state *state;

    (void)keyboard;
    if (format != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 || size == 0) {
        close(fd);
        return;
    }
    mapping = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (mapping == MAP_FAILED) {
        return;
    }
    keymap = xkb_keymap_new_from_string(
        wl->xkb_context, mapping, XKB_KEYMAP_FORMAT_TEXT_V1,
        XKB_KEYMAP_COMPILE_NO_FLAGS);
    munmap(mapping, size);
    if (!keymap) {
        return;
    }
    state = xkb_state_new(keymap);
    if (!state) {
        xkb_keymap_unref(keymap);
        return;
    }
    xkb_state_unref(wl->xkb_state);
    xkb_keymap_unref(wl->xkb_keymap);
    wl->xkb_keymap = keymap;
    wl->xkb_state = state;
}

static void queue_focus_event(struct wayland_state *wl, bool focused)
{
    struct mygpu_window_event event = {
        .type = MYGPU_WINDOW_EVENT_FOCUS,
    };

    event.data.focus.focused = focused;
    queue_window_event(wl, &event);
}

static void keyboard_enter(void *data, struct wl_keyboard *keyboard,
                           uint32_t serial, struct wl_surface *surface,
                           struct wl_array *keys)
{
    struct wayland_state *wl = data;

    (void)keyboard;
    (void)serial;
    (void)surface;
    (void)keys;
    if (!wl->keyboard_focused) {
        printf("Wayland keyboard focus acquired.\n");
        fflush(stdout);
    }
    wl->keyboard_focused = true;
    update_relative_pointer(wl);
    queue_focus_event(wl, true);
}

static void keyboard_leave(void *data, struct wl_keyboard *keyboard,
                           uint32_t serial, struct wl_surface *surface)
{
    struct wayland_state *wl = data;

    (void)keyboard;
    (void)serial;
    (void)surface;
    if (wl->keyboard_focused) {
        printf("Wayland keyboard focus released.\n");
        fflush(stdout);
    }
    wl->keyboard_focused = false;
    update_relative_pointer(wl);
    queue_focus_event(wl, false);
}

static void keyboard_key(void *data, struct wl_keyboard *keyboard,
                         uint32_t serial, uint32_t time, uint32_t key,
                         uint32_t key_state)
{
    struct wayland_state *wl = data;
    struct mygpu_window_event event = {
        .type = MYGPU_WINDOW_EVENT_KEY,
    };
    xkb_keycode_t xkb_keycode = key + 8u;

    (void)keyboard;
    (void)serial;
    (void)time;
    event.data.key.keycode = key;
    event.data.key.pressed = key_state == WL_KEYBOARD_KEY_STATE_PRESSED;
    if (wl->xkb_state) {
        event.data.key.keysym =
            xkb_state_key_get_one_sym(wl->xkb_state, xkb_keycode);
        event.data.key.utf32 =
            xkb_state_key_get_utf32(wl->xkb_state, xkb_keycode);
    }
    queue_window_event(wl, &event);
}

static void keyboard_modifiers(void *data, struct wl_keyboard *keyboard,
                               uint32_t serial, uint32_t mods_depressed,
                               uint32_t mods_latched, uint32_t mods_locked,
                               uint32_t group)
{
    struct wayland_state *wl = data;

    (void)keyboard;
    (void)serial;
    if (wl->xkb_state) {
        xkb_state_update_mask(wl->xkb_state, mods_depressed, mods_latched,
                              mods_locked, 0, 0, group);
    }
}

static void keyboard_repeat_info(void *data, struct wl_keyboard *keyboard,
                                 int32_t rate, int32_t delay)
{
    (void)data;
    (void)keyboard;
    (void)rate;
    (void)delay;
}

static const struct wl_keyboard_listener keyboard_listener = {
    .keymap = keyboard_keymap,
    .enter = keyboard_enter,
    .leave = keyboard_leave,
    .key = keyboard_key,
    .modifiers = keyboard_modifiers,
    .repeat_info = keyboard_repeat_info,
};

static void seat_capabilities(void *data, struct wl_seat *seat,
                              uint32_t capabilities)
{
    struct wayland_state *wl = data;

    if ((capabilities & WL_SEAT_CAPABILITY_POINTER) && !wl->pointer) {
        wl->pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(wl->pointer, &pointer_listener, wl);
        update_relative_pointer(wl);
    } else if (!(capabilities & WL_SEAT_CAPABILITY_POINTER) && wl->pointer) {
        if (wl->locked_pointer) {
            zwp_locked_pointer_v1_destroy(wl->locked_pointer);
            wl->locked_pointer = NULL;
        }
        if (wl->confined_pointer) {
            zwp_confined_pointer_v1_destroy(wl->confined_pointer);
            wl->confined_pointer = NULL;
        }
        wl->pointer_locked = false;
        wl->pointer_confined = false;
        if (wl->relative_pointer) {
            zwp_relative_pointer_v1_destroy(wl->relative_pointer);
            wl->relative_pointer = NULL;
        }
        wl_pointer_destroy(wl->pointer);
        wl->pointer = NULL;
    }
    if ((capabilities & WL_SEAT_CAPABILITY_KEYBOARD) && !wl->keyboard) {
        wl->keyboard = wl_seat_get_keyboard(seat);
        wl_keyboard_add_listener(wl->keyboard, &keyboard_listener, wl);
    } else if (!(capabilities & WL_SEAT_CAPABILITY_KEYBOARD) &&
               wl->keyboard) {
        wl_keyboard_destroy(wl->keyboard);
        wl->keyboard = NULL;
    }
}

static void seat_name(void *data, struct wl_seat *seat, const char *name)
{
    (void)data;
    (void)seat;
    (void)name;
}

static const struct wl_seat_listener seat_listener = {
    .capabilities = seat_capabilities,
    .name = seat_name,
};

static void registry_global(void *data, struct wl_registry *registry,
                            uint32_t name, const char *interface,
                            uint32_t version)
{
    struct wayland_state *wl = data;

    if (strcmp(interface, wl_compositor_interface.name) == 0) {
        uint32_t bind_version = version < 4 ? version : 4;
        wl->compositor = wl_registry_bind(registry, name,
                                          &wl_compositor_interface,
                                          bind_version);
    } else if (strcmp(interface, wl_subcompositor_interface.name) == 0) {
        wl->subcompositor = wl_registry_bind(registry, name,
                                             &wl_subcompositor_interface, 1);
    } else if (strcmp(interface, wp_viewporter_interface.name) == 0) {
        wl->viewporter = wl_registry_bind(registry, name,
                                          &wp_viewporter_interface, 1);
    } else if (strcmp(interface, wl_shm_interface.name) == 0) {
        wl->shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
    } else if (strcmp(interface, xdg_wm_base_interface.name) == 0) {
        wl->wm_base = wl_registry_bind(registry, name,
                                       &xdg_wm_base_interface, 1);
        xdg_wm_base_add_listener(wl->wm_base, &wm_listener, wl);
    } else if (strcmp(interface, wl_seat_interface.name) == 0) {
        uint32_t bind_version = version < 5 ? version : 5;
        wl->seat = wl_registry_bind(registry, name, &wl_seat_interface,
                                    bind_version);
        wl_seat_add_listener(wl->seat, &seat_listener, wl);
    } else if (strcmp(interface, zwp_linux_dmabuf_v1_interface.name) == 0) {
        uint32_t bind_version = version < 3 ? version : 3;
        wl->dmabuf = wl_registry_bind(registry, name,
                                      &zwp_linux_dmabuf_v1_interface,
                                      bind_version);
        zwp_linux_dmabuf_v1_add_listener(wl->dmabuf, &dmabuf_listener, wl);
    } else if (strcmp(
                   interface,
                   zwp_relative_pointer_manager_v1_interface.name) == 0) {
        wl->relative_pointer_manager = wl_registry_bind(
            registry, name, &zwp_relative_pointer_manager_v1_interface, 1);
    } else if (strcmp(interface,
                      zwp_pointer_constraints_v1_interface.name) == 0) {
        wl->pointer_constraints = wl_registry_bind(
            registry, name, &zwp_pointer_constraints_v1_interface, 1);
    } else if (strcmp(interface,
                      zxdg_decoration_manager_v1_interface.name) == 0) {
        wl->decoration_manager = wl_registry_bind(
            registry, name, &zxdg_decoration_manager_v1_interface, 1);
    }
}

static void registry_remove(void *data, struct wl_registry *registry,
                            uint32_t name)
{
    (void)data;
    (void)registry;
    (void)name;
}

static const struct wl_registry_listener registry_listener = {
    .global = registry_global,
    .global_remove = registry_remove,
};

static bool init_libdecor_window(struct wayland_state *wl)
{
    wl->decor_context = libdecor_new(wl->display, &libdecor_interface);
    if (!wl->decor_context) {
        return false;
    }

    wl->decor_frame = libdecor_decorate(wl->decor_context, wl->surface,
                                        &libdecor_frame_interface, wl);
    if (!wl->decor_frame) {
        libdecor_unref(wl->decor_context);
        wl->decor_context = NULL;
        return false;
    }

    libdecor_frame_set_title(wl->decor_frame, wl->title);
    libdecor_frame_set_app_id(wl->decor_frame, wl->app_id);
    libdecor_frame_set_min_content_size(wl->decor_frame,
                                        wl->window_width,
                                        logical_surface_height(wl));
    libdecor_frame_set_max_content_size(wl->decor_frame,
                                        wl->window_width,
                                        logical_surface_height(wl));
    libdecor_frame_set_capabilities(
        wl->decor_frame,
        LIBDECOR_ACTION_MOVE | LIBDECOR_ACTION_MINIMIZE |
            LIBDECOR_ACTION_CLOSE);
    libdecor_frame_unset_capabilities(
        wl->decor_frame,
        LIBDECOR_ACTION_RESIZE | LIBDECOR_ACTION_FULLSCREEN);
    libdecor_frame_map(wl->decor_frame);
    wl_surface_commit(wl->surface);

    while (!wl->configured) {
        if (libdecor_dispatch(wl->decor_context, -1) < 0) {
            libdecor_frame_unref(wl->decor_frame);
            wl->decor_frame = NULL;
            libdecor_unref(wl->decor_context);
            wl->decor_context = NULL;
            return false;
        }
    }

    wl->use_libdecor = true;
    wl->use_csd = false;
    printf("Wayland decorations handled by libdecor.\n");
    fflush(stdout);
    return true;
}

static void titlebar_buffer_release(void *data, struct wl_buffer *buffer)
{
    (void)data;
    (void)buffer;
    /* Immutable backing stays allocated until the titlebar is destroyed. */
}

static const struct wl_buffer_listener titlebar_buffer_listener = {
    .release = titlebar_buffer_release,
};

/* A scaled fallback titlebar lives outside the GPU buffer, so the requested
 * content size is exact and decorations do not stretch with render resolution.
 * This immutable SHM buffer is retained until the surface is destroyed.
 */
static int init_scaled_titlebar(struct wayland_state *wl)
{
    struct wl_shm_pool *pool;
    int fd;
    int stride = wl->window_width * 4;
    int height = CSD_TITLEBAR_HEIGHT + 1;

    if (!wl->shm || !wl->subcompositor) {
        fprintf(stderr, "Scaled built-in decorations need wl_shm and "
                "wl_subcompositor\n");
        errno = ENOTSUP;
        return -1;
    }
    wl->titlebar_size = (size_t)stride * height;
    fd = memfd_create("groad-titlebar", MFD_CLOEXEC);
    if (fd < 0) {
        return -1;
    }
    if (ftruncate(fd, (off_t)wl->titlebar_size) != 0) {
        close(fd);
        return -1;
    }
    wl->titlebar_map = mmap(NULL, wl->titlebar_size, PROT_READ | PROT_WRITE,
                            MAP_SHARED, fd, 0);
    if (wl->titlebar_map == MAP_FAILED) {
        wl->titlebar_map = NULL;
        close(fd);
        return -1;
    }
    draw_csd_titlebar(wl->titlebar_map, (uint32_t)stride, wl->window_width);
    pool = wl_shm_create_pool(wl->shm, fd, (int32_t)wl->titlebar_size);
    close(fd);
    if (!pool) {
        return -1;
    }
    wl->titlebar_buffer = wl_shm_pool_create_buffer(
        pool, 0, wl->window_width, height, stride, WL_SHM_FORMAT_XRGB8888);
    wl_shm_pool_destroy(pool);
    wl->titlebar_surface = wl_compositor_create_surface(wl->compositor);
    if (!wl->titlebar_buffer || !wl->titlebar_surface) {
        return -1;
    }
    if (wl_buffer_add_listener(wl->titlebar_buffer,
                               &titlebar_buffer_listener, wl) < 0) {
        return -1;
    }
    wl->titlebar_subsurface = wl_subcompositor_get_subsurface(
        wl->subcompositor, wl->titlebar_surface, wl->surface);
    if (!wl->titlebar_subsurface) {
        return -1;
    }
    wl_subsurface_set_position(wl->titlebar_subsurface, 0, -height);
    wl_surface_attach(wl->titlebar_surface, wl->titlebar_buffer, 0, 0);
    wl_surface_damage_buffer(wl->titlebar_surface, 0, 0,
                             wl->window_width, height);
    wl_surface_commit(wl->titlebar_surface);
    xdg_surface_set_window_geometry(wl->xdg_surface, 0, -height,
                                    wl->window_width, wl->window_height + height);
    return 0;
}

static int init_wayland(struct wayland_state *wl, int width, int height,
                        const char *title, const char *app_id)
{
    const char *pointer_mode = getenv("GROAD_WAYLAND_POINTER_MODE");

    if (configure_window_size(wl, width, height) != 0) {
        return -1;
    }
    wl->surface_width = width;
    wl->surface_height = height;
    wl->title = title ? title : "mygpu";
    wl->app_id = app_id ? app_id : "mygpu";
    wl->prefer_pointer_lock =
        pointer_mode && strcmp(pointer_mode, "lock") == 0;
    wl->xkb_context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!wl->xkb_context) {
        fprintf(stderr, "Could not create xkbcommon context\n");
        return -1;
    }

    wl->display = wl_display_connect(NULL);
    if (!wl->display) {
        fprintf(stderr, "Could not connect to Wayland display\n");
        return -1;
    }

    wl->registry = wl_display_get_registry(wl->display);
    wl_registry_add_listener(wl->registry, &registry_listener, wl);
    wl_display_roundtrip(wl->display);
    wl_display_roundtrip(wl->display);

    if (!wl->compositor || !wl->dmabuf) {
        fprintf(stderr,
                "Wayland compositor must expose wl_compositor and "
                "zwp_linux_dmabuf_v1\n");
        return -1;
    }

    if (wl->scaled && !wl->viewporter) {
        fprintf(stderr, "Requested GROAD window scaling needs wp_viewporter "
                "support from the Wayland compositor\n");
        errno = ENOTSUP;
        return -1;
    }

    if (!wl->xrgb8888_seen) {
        fprintf(stderr,
                "Warning: compositor did not advertise XRGB8888 through "
                "linux-dmabuf; trying anyway\n");
    }

    wl->surface = wl_compositor_create_surface(wl->compositor);
    if (!wl->surface) {
        fprintf(stderr, "wl_compositor_create_surface failed\n");
        return -1;
    }
    if (wl->scaled) {
        wl->viewport = wp_viewporter_get_viewport(wl->viewporter, wl->surface);
        if (!wl->viewport) {
            return -1;
        }
        wp_viewport_set_destination(wl->viewport, wl->window_width,
                                     wl->window_height);
    }
    if (wl->shm) {
        wl->cursor_theme = wl_cursor_theme_load(NULL, 24, wl->shm);
        if (wl->cursor_theme) {
            wl->default_cursor =
                wl_cursor_theme_get_cursor(wl->cursor_theme, "left_ptr");
            if (!wl->default_cursor) {
                wl->default_cursor =
                    wl_cursor_theme_get_cursor(wl->cursor_theme, "default");
            }
            wl->cursor_surface =
                wl_compositor_create_surface(wl->compositor);
        }
    }
    update_relative_pointer(wl);

    if (init_libdecor_window(wl)) {
        wl->running = true;
        return 0;
    }

    if (!wl->wm_base) {
        fprintf(stderr, "Wayland compositor must expose xdg_wm_base\n");
        return -1;
    }

    wl->configured = false;
    wl->xdg_surface = xdg_wm_base_get_xdg_surface(wl->wm_base, wl->surface);
    xdg_surface_add_listener(wl->xdg_surface, &xdg_surface_listener, wl);
    wl->toplevel = xdg_surface_get_toplevel(wl->xdg_surface);
    xdg_toplevel_add_listener(wl->toplevel, &toplevel_listener, wl);
    xdg_toplevel_set_title(wl->toplevel, wl->title);
    xdg_toplevel_set_app_id(wl->toplevel, wl->app_id);

    if (wl->decoration_manager) {
        wl->decoration = zxdg_decoration_manager_v1_get_toplevel_decoration(
            wl->decoration_manager, wl->toplevel);
        zxdg_toplevel_decoration_v1_add_listener(
            wl->decoration, &decoration_listener, wl);
        zxdg_toplevel_decoration_v1_set_mode(
            wl->decoration, ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
    }

    wl_surface_commit(wl->surface);
    while (!wl->configured && wl_display_dispatch(wl->display) != -1) {
    }

    wl_display_roundtrip(wl->display);
    wl->use_csd = !wl->server_decorated;
    if (wl->use_csd) {
        if (wl->scaled && init_scaled_titlebar(wl) != 0) {
            return -1;
        }
        printf("Wayland compositor did not provide server-side decorations; "
               "using built-in titlebar.\n");
    } else {
        printf("Wayland server-side decorations enabled.\n");
    }
    fflush(stdout);

    wl->running = true;
    return 0;
}

static bool drm_fd_is_groad(int fd)
{
    drmVersionPtr version = drmGetVersion(fd);
    bool is_groad = false;

    if (version) {
        is_groad = version->name && strcmp(version->name, "groad") == 0;
        drmFreeVersion(version);
    }
    return is_groad;
}

static int open_display_drm_node(const char *preferred)
{
    char path[64];

    if (preferred) {
        int fd = open(preferred, O_RDWR | O_CLOEXEC);
        if (fd < 0) {
            perror(preferred);
            return -1;
        }
        if (drm_fd_is_groad(fd)) {
            fprintf(stderr,
                    "%s is the GROAD render-only node and cannot allocate "
                    "the initial Wayland GBM buffers; select the display "
                    "GPU DRM node instead.\n",
                    preferred);
            close(fd);
            errno = ENODEV;
            return -1;
        }
        return fd;
    }

    for (int i = 128; i < 144; ++i) {
        snprintf(path, sizeof(path), "/dev/dri/renderD%d", i);
        int fd = open(path, O_RDWR | O_CLOEXEC);
        if (fd >= 0) {
            if (drm_fd_is_groad(fd)) {
                close(fd);
                continue;
            }
            return fd;
        }
    }

    for (int i = 0; i < 8; ++i) {
        snprintf(path, sizeof(path), "/dev/dri/card%d", i);
        int fd = open(path, O_RDWR | O_CLOEXEC);
        if (fd >= 0) {
            if (drm_fd_is_groad(fd)) {
                close(fd);
                continue;
            }
            return fd;
        }
    }

    fprintf(stderr, "No display-capable DRM node is accessible\n");
    errno = ENODEV;
    return -1;
}

static int create_dmabuf_buffer(struct wayland_state *wl,
                                const struct mygpu_window_config *cfg,
                                int surface_width, int surface_height,
                                struct buffer *buf)
{
    buf->drm_fd = open_display_drm_node(cfg->drm_dev);
    if (buf->drm_fd < 0) {
        return -1;
    }

    buf->gbm = gbm_create_device(buf->drm_fd);
    if (!buf->gbm) {
        fprintf(stderr, "gbm_create_device failed\n");
        return -1;
    }

    uint32_t flags = GBM_BO_USE_RENDERING | GBM_BO_USE_LINEAR;
    buf->bo = gbm_bo_create(buf->gbm, (uint32_t)surface_width,
                            (uint32_t)surface_height, GBM_FORMAT_XRGB8888,
                            flags);
    if (!buf->bo) {
        buf->bo = gbm_bo_create(buf->gbm, (uint32_t)surface_width,
                                (uint32_t)surface_height, GBM_FORMAT_XRGB8888,
                                GBM_BO_USE_RENDERING);
    }
    if (!buf->bo) {
        fprintf(stderr, "gbm_bo_create failed for %dx%d XRGB8888\n",
                surface_width, surface_height);
        return -1;
    }

    buf->map = gbm_bo_map(buf->bo, 0, 0, (uint32_t)surface_width,
                          (uint32_t)surface_height, GBM_BO_TRANSFER_READ_WRITE,
                          &buf->stride, &buf->map_data);
    if (!buf->map) {
        fprintf(stderr, "gbm_bo_map failed\n");
        return -1;
    }

    buf->modifier = gbm_bo_get_modifier(buf->bo);
    buf->size = (uint64_t)buf->stride * (uint32_t)surface_height;
    buf->client_handle = buf;
    int dma_fd = gbm_bo_get_fd(buf->bo);
    if (dma_fd < 0) {
        perror("gbm_bo_get_fd");
        return -1;
    }

    struct zwp_linux_buffer_params_v1 *params =
        zwp_linux_dmabuf_v1_create_params(wl->dmabuf);
    uint32_t mod_hi = (uint32_t)(buf->modifier >> 32);
    uint32_t mod_lo = (uint32_t)(buf->modifier & 0xffffffffu);
    /* Wayland imports the BO layout, which can differ from its CPU mapping. */
    zwp_linux_buffer_params_v1_add(params, dma_fd, 0, gbm_bo_get_offset(buf->bo, 0),
                                   gbm_bo_get_stride(buf->bo),
                                   mod_hi, mod_lo);
    buf->wl_buffer = zwp_linux_buffer_params_v1_create_immed(
        params, surface_width, surface_height, DRM_FORMAT_XRGB8888, 0);
    zwp_linux_buffer_params_v1_destroy(params);
    close(dma_fd);

    if (!buf->wl_buffer) {
        fprintf(stderr, "Could not create Wayland buffer from DMABUF\n");
        return -1;
    }
    if (wl_buffer_add_listener(buf->wl_buffer, &buffer_listener, buf) < 0) {
        fprintf(stderr, "Could not register Wayland buffer release listener\n");
        return -1;
    }

    printf("DMABUF: %dx%d stride=%u bytes modifier=0x%llx\n",
           surface_width, surface_height, buf->stride,
           (unsigned long long)buf->modifier);
    return 0;
}

static int create_external_dmabuf_buffer(
    struct wayland_state *wl, const struct mygpu_window_dmabuf *source,
    struct buffer *buf)
{
    struct zwp_linux_buffer_params_v1 *params;
    int protocol_fd;

    if (!wl || !source || !buf || source->fd < 0 || !source->map ||
        !source->handle || source->width != (uint32_t)wl->surface_width ||
        source->height != (uint32_t)wl->surface_height ||
        source->stride < source->width * 4u ||
        source->size < (uint64_t)source->stride * source->height) {
        errno = EINVAL;
        return -1;
    }

    memset(buf, 0, sizeof(*buf));
    buf->drm_fd = -1;
    buf->dma_buf_fd = -1;
    buf->external = true;
    buf->map = source->map;
    buf->stride = source->stride;
    buf->modifier = source->modifier;
    buf->size = source->size;
    buf->client_handle = source->handle;

    protocol_fd = fcntl(source->fd, F_DUPFD_CLOEXEC, 0);
    if (protocol_fd < 0) {
        return -1;
    }
    buf->dma_buf_fd = protocol_fd;
    params = zwp_linux_dmabuf_v1_create_params(wl->dmabuf);
    if (!params) {
        close(protocol_fd);
        buf->dma_buf_fd = -1;
        errno = ENOMEM;
        return -1;
    }
    zwp_linux_buffer_params_v1_add(
        params, protocol_fd, 0, 0, source->stride,
        (uint32_t)(source->modifier >> 32),
        (uint32_t)(source->modifier & 0xffffffffu));
    buf->wl_buffer = zwp_linux_buffer_params_v1_create_immed(
        params, (int32_t)source->width, (int32_t)source->height,
        DRM_FORMAT_XRGB8888, 0);
    zwp_linux_buffer_params_v1_destroy(params);
    if (!buf->wl_buffer) {
        errno = EIO;
        return -1;
    }
    if (wl_buffer_add_listener(buf->wl_buffer, &buffer_listener, buf) < 0) {
        wl_buffer_destroy(buf->wl_buffer);
        buf->wl_buffer = NULL;
        errno = EIO;
        return -1;
    }
    return 0;
}

static int map_buffer_for_write(struct mygpu_window *window,
                                struct buffer *buf)
{
    if (buf->map) {
        return 0;
    }

    if (buf->external) {
        errno = EFAULT;
        return -1;
    }

    buf->map = gbm_bo_map(buf->bo, 0, 0,
                          (uint32_t)window->wl.surface_width,
                          (uint32_t)window->wl.surface_height,
                          GBM_BO_TRANSFER_READ_WRITE, &buf->stride,
                          &buf->map_data);
    if (!buf->map) {
        fprintf(stderr, "gbm_bo_map failed\n");
        return -1;
    }

    return 0;
}

static void finish_buffer_writes(struct buffer *buf)
{
    if (buf->external) {
        __sync_synchronize();
        return;
    }
    if (buf->bo && buf->map_data) {
        gbm_bo_unmap(buf->bo, buf->map_data);
        buf->map = NULL;
        buf->map_data = NULL;
    }
}

static int buffer_cpu_sync(struct buffer *buf, uint64_t flags)
{
    struct dma_buf_sync sync = { .flags = flags };
    int result;

    do {
        result = ioctl(buf->dma_buf_fd, DMA_BUF_IOCTL_SYNC, &sync);
    } while (result < 0 && (errno == EINTR || errno == EAGAIN));
    return result;
}

static void submit_buffer(struct mygpu_window *window, struct buffer *buf)
{
    struct wayland_state *wl = &window->wl;

    if (wl->decor_frame) {
        libdecor_frame_set_min_content_size(wl->decor_frame,
                                            wl->window_width,
                                            logical_surface_height(wl));
        libdecor_frame_set_max_content_size(wl->decor_frame,
                                            wl->window_width,
                                            logical_surface_height(wl));
    } else if (wl->toplevel) {
        xdg_toplevel_set_min_size(wl->toplevel,
                                  wl->window_width,
                                  logical_window_height(wl));
        if (wl->scaled) {
            xdg_toplevel_set_max_size(wl->toplevel,
                                      wl->window_width,
                                      logical_window_height(wl));
        }
    }

    wl_surface_attach(wl->surface, buf->wl_buffer, 0, 0);
    wl_surface_damage_buffer(wl->surface, 0, 0,
                             wl->surface_width, wl->surface_height);
    wl_surface_commit(wl->surface);
    wl_display_flush(wl->display);
}

static struct buffer *find_available_buffer(struct mygpu_window *window)
{
    for (unsigned i = 0; i < WINDOW_BUFFER_COUNT; ++i) {
        unsigned index = (window->next_buffer + i) % WINDOW_BUFFER_COUNT;
        struct buffer *buf = &window->buffers[index];

        if (!buf->busy && !buf->acquired) {
            window->next_buffer = (index + 1u) % WINDOW_BUFFER_COUNT;
            return buf;
        }
    }
    return NULL;
}

static struct buffer *acquire_buffer(struct mygpu_window *window)
{
    while (window->wl.running) {
        struct buffer *buf = find_available_buffer(window);

        if (buf) {
            return buf;
        }
        if (dispatch_wayland(&window->wl, 0) < 0) {
            return NULL;
        }
        buf = find_available_buffer(window);
        if (buf) {
            return buf;
        }
        if (dispatch_wayland(&window->wl, -1) < 0) {
            return NULL;
        }
    }

    errno = ECANCELED;
    return NULL;
}

static void cleanup_buffer(struct buffer *buf)
{
    if (buf->wl_buffer) {
        wl_buffer_destroy(buf->wl_buffer);
    }
    if (buf->cpu_reading || buf->cpu_writing) {
        (void)buffer_cpu_sync(buf, DMA_BUF_SYNC_END |
                             (buf->cpu_reading ? DMA_BUF_SYNC_READ : DMA_BUF_SYNC_WRITE));
    }
    if (buf->external && buf->dma_buf_fd >= 0) {
        close(buf->dma_buf_fd);
    }
    if (!buf->external && buf->bo && buf->map_data) {
        gbm_bo_unmap(buf->bo, buf->map_data);
    }
    if (!buf->external && buf->bo) {
        gbm_bo_destroy(buf->bo);
    }
    if (!buf->external && buf->gbm) {
        gbm_device_destroy(buf->gbm);
    }
    if (!buf->external && buf->drm_fd >= 0) {
        close(buf->drm_fd);
    }
    memset(buf, 0, sizeof(*buf));
    buf->drm_fd = -1;
    buf->dma_buf_fd = -1;
}

static void cleanup_wayland(struct wayland_state *wl)
{
    if (wl->locked_pointer) {
        zwp_locked_pointer_v1_destroy(wl->locked_pointer);
    }
    if (wl->confined_pointer) {
        zwp_confined_pointer_v1_destroy(wl->confined_pointer);
    }
    if (wl->relative_pointer) {
        zwp_relative_pointer_v1_destroy(wl->relative_pointer);
    }
    if (wl->cursor_surface) {
        wl_surface_destroy(wl->cursor_surface);
    }
    if (wl->cursor_theme) {
        wl_cursor_theme_destroy(wl->cursor_theme);
    }
    if (wl->titlebar_subsurface) {
        wl_subsurface_destroy(wl->titlebar_subsurface);
    }
    if (wl->titlebar_surface) {
        wl_surface_destroy(wl->titlebar_surface);
    }
    if (wl->titlebar_buffer) {
        wl_buffer_destroy(wl->titlebar_buffer);
    }
    if (wl->titlebar_map) {
        munmap(wl->titlebar_map, wl->titlebar_size);
    }
    if (wl->viewport) {
        wp_viewport_destroy(wl->viewport);
    }
    if (wl->decor_frame) {
        libdecor_frame_unref(wl->decor_frame);
    }
    if (wl->decor_context) {
        libdecor_unref(wl->decor_context);
    }
    if (wl->decoration) {
        zxdg_toplevel_decoration_v1_destroy(wl->decoration);
    }
    if (wl->toplevel) {
        xdg_toplevel_destroy(wl->toplevel);
    }
    if (wl->xdg_surface) {
        xdg_surface_destroy(wl->xdg_surface);
    }
    if (wl->surface) {
        wl_surface_destroy(wl->surface);
    }
    if (wl->dmabuf) {
        zwp_linux_dmabuf_v1_destroy(wl->dmabuf);
    }
    if (wl->decoration_manager) {
        zxdg_decoration_manager_v1_destroy(wl->decoration_manager);
    }
    if (wl->wm_base) {
        xdg_wm_base_destroy(wl->wm_base);
    }
    if (wl->pointer) {
        wl_pointer_destroy(wl->pointer);
    }
    if (wl->keyboard) {
        wl_keyboard_destroy(wl->keyboard);
    }
    if (wl->pointer_constraints) {
        zwp_pointer_constraints_v1_destroy(wl->pointer_constraints);
    }
    if (wl->relative_pointer_manager) {
        zwp_relative_pointer_manager_v1_destroy(
            wl->relative_pointer_manager);
    }
    if (wl->seat) {
        wl_seat_destroy(wl->seat);
    }
    if (wl->shm) {
        wl_shm_destroy(wl->shm);
    }
    if (wl->viewporter) {
        wp_viewporter_destroy(wl->viewporter);
    }
    if (wl->subcompositor) {
        wl_subcompositor_destroy(wl->subcompositor);
    }
    if (wl->compositor) {
        wl_compositor_destroy(wl->compositor);
    }
    if (wl->registry) {
        wl_registry_destroy(wl->registry);
    }
    if (wl->display) {
        wl_display_disconnect(wl->display);
    }
    xkb_state_unref(wl->xkb_state);
    xkb_keymap_unref(wl->xkb_keymap);
    xkb_context_unref(wl->xkb_context);
}

static int dispatch_wayland(struct wayland_state *wl, int timeout_ms)
{
    int fd;
    int rc;
    struct pollfd pfd;

    if (wl->decor_context) {
        /*
         * libdecor owns a private Wayland event queue, while buffers and input
         * use the display's default queue. For a blocking call, first wait for
         * new data without dispatching anything; the caller always performs a
         * nonblocking drain before asking us to wait. This prevents a pending
         * wl_buffer.release from being consumed immediately before poll().
         */
        if (timeout_ms != 0) {
            fd = libdecor_get_fd(wl->decor_context);
            pfd.fd = fd;
            pfd.events = POLLIN;
            pfd.revents = 0;
            rc = poll(&pfd, 1, timeout_ms);
            if (rc < 0) {
                return errno == EINTR ? 0 : -1;
            }
            if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) {
                errno = EPIPE;
                return -1;
            }
            if (rc == 0) {
                return 0;
            }
        }
        rc = libdecor_dispatch(wl->decor_context, 0);
        if (rc < 0) {
            return rc;
        }
        return wl_display_dispatch_pending(wl->display);
    }

    rc = wl_display_dispatch_pending(wl->display);
    if (rc < 0) {
        return rc;
    }
    while (wl_display_prepare_read(wl->display) != 0) {
        rc = wl_display_dispatch_pending(wl->display);
        if (rc < 0) {
            return rc;
        }
    }

    rc = wl_display_flush(wl->display);
    if (rc < 0 && errno != EAGAIN) {
        wl_display_cancel_read(wl->display);
        return rc;
    }
    fd = wl_display_get_fd(wl->display);
    pfd.fd = fd;
    pfd.events = POLLIN;
    pfd.revents = 0;

    rc = poll(&pfd, 1, timeout_ms);
    if (rc > 0 && (pfd.revents & POLLIN)) {
        if (wl_display_read_events(wl->display) < 0) {
            return -1;
        }
    } else {
        wl_display_cancel_read(wl->display);
        if (rc < 0 && errno != EINTR) {
            return rc;
        }
    }

    if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) {
        errno = EPIPE;
        return -1;
    }
    return wl_display_dispatch_pending(wl->display);
}

int mygpu_window_open(struct mygpu_window **out,
                      const struct mygpu_window_config *cfg)
{
    struct mygpu_window *window;

    if (!out || !cfg || cfg->width <= 0 || cfg->height <= 0) {
        errno = EINVAL;
        return -1;
    }

    window = calloc(1, sizeof(*window));
    if (!window) {
        return -1;
    }
    for (unsigned i = 0; i < WINDOW_BUFFER_COUNT; ++i) {
        window->buffers[i].drm_fd = -1;
        window->buffers[i].dma_buf_fd = -1;
    }
    window->content_width = cfg->width;
    window->content_height = cfg->height;

    if (init_wayland(&window->wl, cfg->width, cfg->height,
                     cfg->title, cfg->app_id) != 0) {
        mygpu_window_close(window);
        return -1;
    }

    window->wl.content_y = window->wl.use_csd && !window->wl.titlebar_surface ?
        CSD_TITLEBAR_HEIGHT + 1 : 0;
    window->wl.surface_width = cfg->width;
    window->wl.surface_height = cfg->height + window->wl.content_y;

    for (unsigned i = 0; i < WINDOW_BUFFER_COUNT; ++i) {
        if (create_dmabuf_buffer(&window->wl, cfg,
                                 window->wl.surface_width,
                                 window->wl.surface_height,
                                 &window->buffers[i]) != 0) {
            mygpu_window_close(window);
            return -1;
        }
    }

    printf("Window swapchain: buffers=%u content=%dx%d surface=%dx%d "
           "content_y=%d decoration=%s\n",
           WINDOW_BUFFER_COUNT,
           window->content_width, window->content_height,
           window->wl.surface_width, window->wl.surface_height,
           window->wl.content_y,
           window->wl.use_libdecor ? "libdecor" :
               (window->wl.server_decorated ? "server-side" :
                                              (window->wl.use_csd ?
                                                   "client-side" : "none")));
    if (window->wl.scaled) {
        printf("Wayland content scaling: render=%dx%d window=%dx%d "
               "via compositor wp_viewporter\n",
               window->content_width, window->content_height,
               window->wl.window_width, window->wl.window_height);
    }
    fflush(stdout);

    *out = window;
    return 0;
}

int mygpu_window_begin_frame(struct mygpu_window *window,
                             struct mygpu_framebuffer *fb)
{
    struct buffer *buf;
    uint8_t *content;

    if (!window || !fb) {
        errno = EINVAL;
        return -1;
    }
    buf = acquire_buffer(window);
    if (!buf) {
        return -1;
    }
    buf->acquired = true;
    window->draw_buffer = buf;
    if (map_buffer_for_write(window, buf) != 0) {
        buf->acquired = false;
        window->draw_buffer = NULL;
        return -1;
    }

    content = (uint8_t *)buf->map +
              (size_t)window->wl.content_y * buf->stride;
    fb->pixels = content;
    fb->stride = buf->stride;
    fb->width = window->content_width;
    fb->height = window->content_height;
    fb->handle = buf->client_handle;
    return 0;
}

int mygpu_window_begin_dma_frame(struct mygpu_window *window,
                                 struct mygpu_framebuffer *fb)
{
    struct buffer *buf;

    if (!window || !fb) {
        errno = EINVAL;
        return -1;
    }
    buf = acquire_buffer(window);
    if (!buf) {
        return -1;
    }
    if (!buf->external || !buf->map || buf->dma_buf_fd < 0 ||
        buf->cpu_reading || buf->cpu_writing) {
        errno = EINVAL;
        return -1;
    }
    buf->acquired = true;
    buf->dma_acquired = true;
    window->draw_buffer = buf;
    fb->pixels = (uint8_t *)buf->map +
                  (size_t)window->wl.content_y * buf->stride;
    fb->stride = buf->stride;
    fb->width = window->content_width;
    fb->height = window->content_height;
    fb->handle = buf->client_handle;
    return 0;
}

int mygpu_window_get_framebuffer_info(
    const struct mygpu_window *window, struct mygpu_framebuffer *fb)
{
    if (!window || !fb || window->content_width <= 0 ||
        window->content_height <= 0 || window->buffers[0].stride == 0) {
        errno = EINVAL;
        return -1;
    }

    memset(fb, 0, sizeof(*fb));
    fb->stride = window->buffers[0].stride;
    fb->width = window->content_width;
    fb->height = window->content_height;
    return 0;
}

int mygpu_window_get_surface_layout(
    const struct mygpu_window *window,
    struct mygpu_window_surface_layout *layout)
{
    if (!window || !layout || window->wl.surface_width <= 0 ||
        window->wl.surface_height <= 0 || window->wl.content_y < 0) {
        errno = EINVAL;
        return -1;
    }
    layout->surface_width = (uint32_t)window->wl.surface_width;
    layout->surface_height = (uint32_t)window->wl.surface_height;
    layout->content_width = (uint32_t)window->content_width;
    layout->content_height = (uint32_t)window->content_height;
    layout->content_y = (uint32_t)window->wl.content_y;
    return 0;
}

int mygpu_window_import_dmabufs(
    struct mygpu_window *window,
    const struct mygpu_window_dmabuf *buffers,
    unsigned buffer_count)
{
    if (!window || !buffers || buffer_count != WINDOW_BUFFER_COUNT) {
        errno = EINVAL;
        return -1;
    }
    for (unsigned i = 0; i < WINDOW_BUFFER_COUNT; ++i) {
        if (window->buffers[i].busy || window->buffers[i].acquired) {
            errno = EBUSY;
            return -1;
        }
    }
    for (unsigned i = 0; i < WINDOW_BUFFER_COUNT; ++i) {
        cleanup_buffer(&window->buffers[i]);
    }
    for (unsigned i = 0; i < WINDOW_BUFFER_COUNT; ++i) {
        if (create_external_dmabuf_buffer(&window->wl, &buffers[i],
                                          &window->buffers[i]) != 0) {
            for (unsigned j = 0; j <= i; ++j) {
                cleanup_buffer(&window->buffers[j]);
            }
            return -1;
        }
    }
    window->draw_buffer = NULL;
    window->next_buffer = 0;
    printf("Window swapchain imported from DMA-BUF: buffers=%u "
           "surface=%dx%d modifier=linear\n",
           WINDOW_BUFFER_COUNT, window->wl.surface_width,
           window->wl.surface_height);
    fflush(stdout);
    return 0;
}

static struct buffer *frame_buffer(struct mygpu_window *window,
                                   const struct mygpu_framebuffer *fb)
{
    if (!window || !fb || !fb->handle) {
        return NULL;
    }
    for (unsigned i = 0; i < WINDOW_BUFFER_COUNT; ++i) {
        if (fb->handle == window->buffers[i].client_handle) {
            return &window->buffers[i];
        }
    }
    return NULL;
}

int mygpu_window_frame_cpu_access(struct mygpu_window *window,
                                  const struct mygpu_framebuffer *fb,
                                  bool begin)
{
    struct buffer *buf = frame_buffer(window, fb);

    if (!buf || !buf->acquired || buf->busy || !buf->dma_acquired ||
        buf->cpu_writing || buf->cpu_reading == begin) {
        errno = EINVAL;
        return -1;
    }
    if (buffer_cpu_sync(buf, DMA_BUF_SYNC_READ |
                            (begin ? DMA_BUF_SYNC_START : DMA_BUF_SYNC_END))) {
        return -1;
    }
    buf->cpu_reading = begin;
    return 0;
}

int mygpu_window_submit_frame(struct mygpu_window *window,
                              const struct mygpu_framebuffer *fb)
{
    struct buffer *buf = frame_buffer(window, fb);

    if (!buf || !buf->acquired || buf->busy || buf->cpu_reading || buf->cpu_writing) {
        errno = EINVAL;
        return -1;
    }

    if (window->wl.use_csd && !window->wl.titlebar_surface) {
        if (buf->dma_acquired &&
            buffer_cpu_sync(buf, DMA_BUF_SYNC_START | DMA_BUF_SYNC_WRITE)) {
            return -1;
        }
        buf->cpu_writing = buf->dma_acquired;
        draw_csd_titlebar(buf->map, buf->stride,
                          window->wl.surface_width);
        if (buf->dma_acquired &&
            buffer_cpu_sync(buf, DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE)) {
            return -1;
        }
        buf->cpu_writing = false;
    }

    finish_buffer_writes(buf);
    buf->busy = true;
    buf->acquired = false;
    buf->dma_acquired = false;
    if (window->draw_buffer == buf) {
        window->draw_buffer = NULL;
    }
    submit_buffer(window, buf);
    return 0;
}

void mygpu_window_cancel_frame(struct mygpu_window *window,
                               const struct mygpu_framebuffer *fb)
{
    struct buffer *buf = frame_buffer(window, fb);

    if (!buf || !buf->acquired || buf->busy) {
        return;
    }
    const int saved = errno;
    if ((buf->cpu_reading || buf->cpu_writing) &&
        !buffer_cpu_sync(buf, DMA_BUF_SYNC_END |
                         (buf->cpu_reading ? DMA_BUF_SYNC_READ : DMA_BUF_SYNC_WRITE))) {
        buf->cpu_reading = false;
        buf->cpu_writing = false;
    }
    buf->acquired = false;
    buf->dma_acquired = false;
    if (window->draw_buffer == buf) {
        window->draw_buffer = NULL;
    }
    errno = saved;
}

void mygpu_window_submit(struct mygpu_window *window)
{
    struct mygpu_framebuffer fb = {0};

    if (!window || !window->draw_buffer) {
        return;
    }
    fb.handle = window->draw_buffer->client_handle;
    (void)mygpu_window_submit_frame(window, &fb);
}

int mygpu_window_dispatch(struct mygpu_window *window, bool block)
{
    unsigned event_tail;
    bool running;
    int rc;

    if (!window) {
        errno = EINVAL;
        return -1;
    }

    event_tail = window->wl.event_tail;
    running = window->wl.running;
    rc = dispatch_wayland(&window->wl, 0);
    if (rc < 0 || !block || rc > 0 ||
        event_tail != window->wl.event_tail ||
        running != window->wl.running) {
        return rc;
    }
    return dispatch_wayland(&window->wl, -1);
}

int mygpu_window_next_event(struct mygpu_window *window,
                            struct mygpu_window_event *event)
{
    struct wayland_state *wl;

    if (!window || !event) {
        errno = EINVAL;
        return -1;
    }
    wl = &window->wl;
    if (wl->event_head == wl->event_tail) {
        memset(event, 0, sizeof(*event));
        return 0;
    }
    *event = wl->events[wl->event_head];
    wl->event_head = (wl->event_head + 1u) % WINDOW_EVENT_CAPACITY;
    return 1;
}

int mygpu_window_set_relative_pointer(struct mygpu_window *window,
                                      bool enabled)
{
    struct wayland_state *wl;
    bool was_requested;

    if (!window) {
        errno = EINVAL;
        return -1;
    }
    wl = &window->wl;
    was_requested = wl->relative_pointer_requested;
    wl->relative_pointer_requested = enabled;
    if (enabled && !was_requested) {
        wl->relative_motion_reported = false;
        wl->absolute_fallback_reported = false;
    }
    wl->pointer_position_valid = false;
    update_relative_pointer(wl);
    if (enabled &&
        (!wl->pointer || !wl->relative_pointer_manager ||
         !wl->pointer_constraints)) {
        errno = ENOTSUP;
        return -1;
    }
    wl_display_flush(wl->display);
    return 0;
}

bool mygpu_window_running(const struct mygpu_window *window)
{
    return window && window->wl.running;
}

void mygpu_window_request_close(struct mygpu_window *window)
{
    if (window) {
        window->wl.running = false;
    }
}

void mygpu_window_close(struct mygpu_window *window)
{
    if (!window) {
        return;
    }

    for (unsigned i = 0; i < WINDOW_BUFFER_COUNT; ++i) {
        cleanup_buffer(&window->buffers[i]);
    }
    cleanup_wayland(&window->wl);
    free(window);
}
