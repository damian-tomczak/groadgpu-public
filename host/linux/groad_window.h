#ifndef GROAD_WINDOW_H
#define GROAD_WINDOW_H

#include <stdbool.h>
#include <stdint.h>

struct groad_framebuffer {
    void *pixels;
    uint32_t stride;
    int width;
    int height;
    void *handle;
};

struct groad_window_config {
    const char *title;
    const char *app_id;
    const char *drm_dev;
    int width;
    int height;
};

struct groad_window;

struct groad_window_surface_layout {
    uint32_t surface_width;
    uint32_t surface_height;
    uint32_t content_width;
    uint32_t content_height;
    uint32_t content_y;
};

struct groad_window_dmabuf {
    int fd;
    void *map;
    uint64_t size;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint64_t modifier;
    void *handle;
};

enum groad_window_event_type {
    GROAD_WINDOW_EVENT_NONE,
    GROAD_WINDOW_EVENT_KEY,
    GROAD_WINDOW_EVENT_POINTER_MOTION,
    GROAD_WINDOW_EVENT_POINTER_BUTTON,
    GROAD_WINDOW_EVENT_POINTER_AXIS,
    GROAD_WINDOW_EVENT_FOCUS,
};

struct groad_window_event {
    enum groad_window_event_type type;
    union {
        struct {
            uint32_t keycode;
            uint32_t keysym;
            uint32_t utf32;
            bool pressed;
            bool repeat;
        } key;
        struct {
            double dx;
            double dy;
            int x;
            int y;
            bool relative;
        } motion;
        struct {
            uint32_t button;
            bool pressed;
        } button;
        struct {
            double x;
            double y;
        } axis;
        struct {
            bool focused;
        } focus;
    } data;
};

int groad_window_create(struct groad_window **out,
                        const struct groad_window_config *cfg);
int groad_window_get_framebuffer_info(
    const struct groad_window *window, struct groad_framebuffer *fb);
int groad_window_get_surface_layout(
    const struct groad_window *window,
    struct groad_window_surface_layout *layout);
int groad_window_import_dmabufs(
    struct groad_window *window,
    const struct groad_window_dmabuf *buffers,
    unsigned buffer_count);
int groad_window_begin_frame(struct groad_window *window,
                             struct groad_framebuffer *fb);
int groad_window_begin_dma_frame(struct groad_window *window,
                                 struct groad_framebuffer *fb);
int groad_window_frame_cpu_access(struct groad_window *window,
                                  const struct groad_framebuffer *fb,
                                  bool begin);
void groad_window_swap_buffers(struct groad_window *window);
int groad_window_submit_frame(struct groad_window *window,
                              const struct groad_framebuffer *fb);
void groad_window_cancel_frame(struct groad_window *window,
                               const struct groad_framebuffer *fb);
int groad_window_poll_events(struct groad_window *window);
int groad_window_wait_events(struct groad_window *window);
int groad_window_next_event(struct groad_window *window,
                            struct groad_window_event *event);
int groad_window_set_relative_pointer(struct groad_window *window,
                                      bool enabled);
bool groad_window_should_close(const struct groad_window *window);
void groad_window_set_should_close(struct groad_window *window, bool value);
void groad_window_destroy(struct groad_window *window);

int groad_window_write_ppm(const char *path,
                           const struct groad_framebuffer *fb);

#endif
