#ifndef MYGPU_DRM_H
#define MYGPU_DRM_H

#include "mygpu.h"
#include "groad_light_packet.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct mygpu_drm_bo {
    uint32_t handle;
    uint32_t flags;
    uint64_t size;
    uint64_t valid_size;
    uint64_t mmap_offset;
    void *map;
    int prime_fd;
};

struct mygpu_drm_target {
    struct mygpu_drm_bo bo;
    uint32_t syncobj;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint64_t content_offset;
    uint64_t last_user_cookie;
};

struct mygpu_drm_job_stats {
    uint32_t flags;
    int32_t result;
    uint32_t poll_count;
    uint64_t queue_ns;
    uint64_t dependency_ns;
    uint64_t upload_ns;
    uint64_t hw_ns;
    uint64_t raster_ns;
    uint64_t present_ns;
    uint64_t c2h_ns;
    uint64_t total_ns;
    uint64_t hw_cycles;
    uint32_t raster_clock_hz;
    uint32_t raster_lane_count;
    struct mygpu_raster_phase_counters phases;
    struct mygpu_raster_stream_debug stream_debug;
    struct mygpu_raster_geometry_diagnostics geometry_diagnostics;
    struct mygpu_fragment_probe_result fragment_probe;
    bool timing_valid;
    bool hw_valid;
    bool hw_split_valid;
    bool hw_counters_valid;
    bool geometry_diagnostics_valid;
    bool fragment_probe_valid;
};

struct mygpu_drm_device {
    int fd;
    uint32_t ctx_id;
    uint32_t raster_version;
    uint32_t max_width;
    uint32_t max_height;
    uint64_t capabilities;
    uint64_t vram_total;
    uint64_t vram_available;
    uint64_t next_user_cookie;
    bool quiet;
    char node[128];
    struct mygpu_drm_bo command;
    struct mygpu_drm_bo vertices;
    struct mygpu_drm_bo indices;
    struct mygpu_drm_bo texture_descriptors;
    struct mygpu_drm_bo texture_data;
    struct mygpu_drm_bo geometry_trace;
    struct mygpu_submission_texture_cache texture_pack_cache;
    uint64_t uploaded_texture_signature;
};

int mygpu_drm_device_open(struct mygpu_drm_device *device,
                          const char *preferred_node, bool quiet);
void mygpu_drm_device_close(struct mygpu_drm_device *device);

int mygpu_drm_light_vertex(struct mygpu_drm_device *device,
                           const uint32_t words[GROAD_LIGHT_PACKET_WORDS],
                           uint32_t *argb);

int mygpu_drm_target_create(struct mygpu_drm_device *device,
                            struct mygpu_drm_target *target,
                            uint32_t surface_width,
                            uint32_t surface_height,
                            uint32_t content_width,
                            uint32_t content_height,
                            uint32_t stride,
                            uint64_t content_offset);
void mygpu_drm_target_destroy(struct mygpu_drm_device *device,
                              struct mygpu_drm_target *target);

int mygpu_drm_submit_scene(struct mygpu_drm_device *device,
                           struct mygpu_drm_target *target,
                           const struct mygpu_hw_scene *scene,
                           bool collect_stats,
                           bool capture_geometry,
                           bool capture_descriptors,
                           const struct mygpu_fragment_probe_request *probe,
                           unsigned timeout_ms,
                           uint64_t *submit_ns);
int mygpu_drm_wait_target(struct mygpu_drm_device *device,
                          struct mygpu_drm_target *target,
                          unsigned timeout_ms,
                          uint64_t *wait_ns,
                          struct mygpu_drm_job_stats *stats);
int mygpu_drm_write_geometry_trace(struct mygpu_drm_device *device,
                                   const struct mygpu_drm_target *target,
                                   const char *path);
int mygpu_drm_write_descriptor_trace(struct mygpu_drm_device *device,
                                     const struct mygpu_drm_target *target,
                                     const char *path);

#endif
