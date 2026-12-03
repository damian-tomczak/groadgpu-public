#include "groad_window.h"

#include "mygpu.h"

#include <stdlib.h>

struct groad_window {
    struct mygpu_window *impl;
};

static struct mygpu_framebuffer to_mygpu_fb(const struct groad_framebuffer *fb)
{
    struct mygpu_framebuffer out = {0};

    if (!fb) {
        return out;
    }

    out.pixels = fb->pixels;
    out.stride = fb->stride;
    out.width = fb->width;
    out.height = fb->height;
    out.handle = fb->handle;
    return out;
}

int groad_window_create(struct groad_window **out,
                        const struct groad_window_config *cfg)
{
    struct groad_window *window;
    struct mygpu_window_config mygpu_cfg = {0};

    if (!out || !cfg) {
        return -1;
    }

    window = calloc(1, sizeof(*window));
    if (!window) {
        return -1;
    }

    mygpu_cfg.title = cfg->title;
    mygpu_cfg.app_id = cfg->app_id;
    mygpu_cfg.drm_dev = cfg->drm_dev;
    mygpu_cfg.width = cfg->width;
    mygpu_cfg.height = cfg->height;

    if (mygpu_window_open(&window->impl, &mygpu_cfg) != 0) {
        free(window);
        return -1;
    }

    *out = window;
    return 0;
}

int groad_window_begin_frame(struct groad_window *window,
                             struct groad_framebuffer *fb)
{
    struct mygpu_framebuffer mygpu_fb = {0};

    if (!window || !window->impl || !fb) {
        return -1;
    }

    if (mygpu_window_begin_frame(window->impl, &mygpu_fb) != 0) {
        return -1;
    }

    fb->pixels = mygpu_fb.pixels;
    fb->stride = mygpu_fb.stride;
    fb->width = mygpu_fb.width;
    fb->height = mygpu_fb.height;
    fb->handle = mygpu_fb.handle;
    return 0;
}

int groad_window_get_framebuffer_info(
    const struct groad_window *window, struct groad_framebuffer *fb)
{
    struct mygpu_framebuffer mygpu_fb = {0};

    if (!window || !window->impl || !fb) {
        return -1;
    }
    if (mygpu_window_get_framebuffer_info(window->impl, &mygpu_fb) != 0) {
        return -1;
    }

    fb->pixels = NULL;
    fb->stride = mygpu_fb.stride;
    fb->width = mygpu_fb.width;
    fb->height = mygpu_fb.height;
    fb->handle = NULL;
    return 0;
}

int groad_window_begin_dma_frame(struct groad_window *window,
                                 struct groad_framebuffer *fb)
{
    struct mygpu_framebuffer result = {0};

    if (!window || !window->impl || !fb ||
        mygpu_window_begin_dma_frame(window->impl, &result) != 0) {
        return -1;
    }
    fb->pixels = result.pixels;
    fb->stride = result.stride;
    fb->width = result.width;
    fb->height = result.height;
    fb->handle = result.handle;
    return 0;
}

int groad_window_frame_cpu_access(struct groad_window *window,
                                  const struct groad_framebuffer *fb,
                                  bool begin)
{
    struct mygpu_framebuffer mapped = to_mygpu_fb(fb);

    if (!window || !window->impl || !fb) {
        return -1;
    }
    return mygpu_window_frame_cpu_access(window->impl, &mapped, begin);
}

int groad_window_get_surface_layout(
    const struct groad_window *window,
    struct groad_window_surface_layout *layout)
{
    struct mygpu_window_surface_layout mygpu_layout;

    if (!window || !window->impl || !layout ||
        mygpu_window_get_surface_layout(window->impl, &mygpu_layout) != 0) {
        return -1;
    }
    layout->surface_width = mygpu_layout.surface_width;
    layout->surface_height = mygpu_layout.surface_height;
    layout->content_width = mygpu_layout.content_width;
    layout->content_height = mygpu_layout.content_height;
    layout->content_y = mygpu_layout.content_y;
    return 0;
}

int groad_window_import_dmabufs(
    struct groad_window *window,
    const struct groad_window_dmabuf *buffers,
    unsigned buffer_count)
{
    struct mygpu_window_dmabuf mygpu_buffers[MYGPU_FRAMEBUFFER_COUNT];

    if (!window || !window->impl || !buffers ||
        buffer_count != MYGPU_FRAMEBUFFER_COUNT) {
        return -1;
    }
    for (unsigned i = 0; i < buffer_count; ++i) {
        mygpu_buffers[i].fd = buffers[i].fd;
        mygpu_buffers[i].map = buffers[i].map;
        mygpu_buffers[i].size = buffers[i].size;
        mygpu_buffers[i].width = buffers[i].width;
        mygpu_buffers[i].height = buffers[i].height;
        mygpu_buffers[i].stride = buffers[i].stride;
        mygpu_buffers[i].modifier = buffers[i].modifier;
        mygpu_buffers[i].handle = buffers[i].handle;
    }
    return mygpu_window_import_dmabufs(window->impl, mygpu_buffers,
                                        buffer_count);
}

void groad_window_swap_buffers(struct groad_window *window)
{
    if (!window || !window->impl) {
        return;
    }
    mygpu_window_submit(window->impl);
}

int groad_window_submit_frame(struct groad_window *window,
                              const struct groad_framebuffer *fb)
{
    struct mygpu_framebuffer mygpu_fb = to_mygpu_fb(fb);

    if (!window || !window->impl || !fb) {
        return -1;
    }
    return mygpu_window_submit_frame(window->impl, &mygpu_fb);
}

void groad_window_cancel_frame(struct groad_window *window,
                               const struct groad_framebuffer *fb)
{
    struct mygpu_framebuffer mygpu_fb = to_mygpu_fb(fb);

    if (window && window->impl && fb) {
        mygpu_window_cancel_frame(window->impl, &mygpu_fb);
    }
}

int groad_window_poll_events(struct groad_window *window)
{
    if (!window || !window->impl) {
        return -1;
    }
    return mygpu_window_dispatch(window->impl, false);
}

int groad_window_wait_events(struct groad_window *window)
{
    if (!window || !window->impl) {
        return -1;
    }
    return mygpu_window_dispatch(window->impl, true);
}

int groad_window_next_event(struct groad_window *window,
                            struct groad_window_event *event)
{
    struct mygpu_window_event source = {0};
    int rc;

    if (!window || !window->impl || !event) {
        return -1;
    }
    rc = mygpu_window_next_event(window->impl, &source);
    if (rc <= 0) {
        if (rc == 0) {
            event->type = GROAD_WINDOW_EVENT_NONE;
        }
        return rc;
    }

    switch (source.type) {
    case MYGPU_WINDOW_EVENT_KEY:
        event->type = GROAD_WINDOW_EVENT_KEY;
        event->data.key.keycode = source.data.key.keycode;
        event->data.key.keysym = source.data.key.keysym;
        event->data.key.utf32 = source.data.key.utf32;
        event->data.key.pressed = source.data.key.pressed;
        event->data.key.repeat = source.data.key.repeat;
        break;
    case MYGPU_WINDOW_EVENT_POINTER_MOTION:
        event->type = GROAD_WINDOW_EVENT_POINTER_MOTION;
        event->data.motion.dx = source.data.motion.dx;
        event->data.motion.dy = source.data.motion.dy;
        event->data.motion.x = source.data.motion.x;
        event->data.motion.y = source.data.motion.y;
        event->data.motion.relative = source.data.motion.relative;
        break;
    case MYGPU_WINDOW_EVENT_POINTER_BUTTON:
        event->type = GROAD_WINDOW_EVENT_POINTER_BUTTON;
        event->data.button.button = source.data.button.button;
        event->data.button.pressed = source.data.button.pressed;
        break;
    case MYGPU_WINDOW_EVENT_POINTER_AXIS:
        event->type = GROAD_WINDOW_EVENT_POINTER_AXIS;
        event->data.axis.x = source.data.axis.x;
        event->data.axis.y = source.data.axis.y;
        break;
    case MYGPU_WINDOW_EVENT_FOCUS:
        event->type = GROAD_WINDOW_EVENT_FOCUS;
        event->data.focus.focused = source.data.focus.focused;
        break;
    case MYGPU_WINDOW_EVENT_NONE:
    default:
        event->type = GROAD_WINDOW_EVENT_NONE;
        break;
    }
    return 1;
}

int groad_window_set_relative_pointer(struct groad_window *window,
                                      bool enabled)
{
    if (!window || !window->impl) {
        return -1;
    }
    return mygpu_window_set_relative_pointer(window->impl, enabled);
}

bool groad_window_should_close(const struct groad_window *window)
{
    if (!window || !window->impl) {
        return true;
    }
    return !mygpu_window_running(window->impl);
}

void groad_window_set_should_close(struct groad_window *window, bool value)
{
    if (!window || !window->impl || !value) {
        return;
    }
    mygpu_window_request_close(window->impl);
}

void groad_window_destroy(struct groad_window *window)
{
    if (!window) {
        return;
    }
    mygpu_window_close(window->impl);
    free(window);
}

int groad_window_write_ppm(const char *path,
                           const struct groad_framebuffer *fb)
{
    struct mygpu_framebuffer mygpu_fb = to_mygpu_fb(fb);

    return mygpu_write_ppm_frame(path, &mygpu_fb);
}
