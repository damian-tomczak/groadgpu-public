#ifndef GROAD_TRACE_H
#define GROAD_TRACE_H

#include "mygpu.h"

#include <stdint.h>

struct groad_trace;

struct groad_trace_info {
    uint32_t format_version;
    uint32_t command_abi_version;
    uint32_t width;
    uint32_t height;
    uint32_t vertex_count;
    uint32_t triangle_count;
    uint32_t draw_count;
    uint32_t texture_count;
    uint64_t body_bytes;
    uint64_t body_hash;
};

int groad_trace_save(const char *path, uint32_t width, uint32_t height,
                     const struct mygpu_hw_scene *scene);
int groad_trace_load(const char *path, struct groad_trace **out);
void groad_trace_destroy(struct groad_trace *trace);
int groad_trace_get_info(const struct groad_trace *trace,
                         struct groad_trace_info *info);
const struct mygpu_hw_scene *groad_trace_get_scene(
    const struct groad_trace *trace);
int groad_trace_get_scene_prefix(const struct groad_trace *trace,
                                 uint32_t draw_limit,
                                 struct mygpu_hw_scene *scene);

#endif
