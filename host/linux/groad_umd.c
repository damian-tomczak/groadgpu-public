#define _POSIX_C_SOURCE 200809L

#include "groad_umd.h"
#include "mygpu_drm.h"

#include <drm/groad_drm.h>
#include <drm_fourcc.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

struct groad_context {
    struct mygpu_pipeline *impl;
    struct groad_device *device;
    struct groad_run *run;
    const char *frame_label;
    uint32_t width;
    uint32_t height;
    bool fpga_enabled;
    bool runtime_finished;
    bool async_pipeline_used;
    unsigned finished_frames;
    unsigned submitted_frames;
    groad_scene captured_scene;
    bool scene_capture_active;
};

struct groad_device {
    unsigned render_timeout_ms;
    struct mygpu_drm_device drm;
    struct mygpu_drm_target targets[MYGPU_FRAMEBUFFER_COUNT];
    struct mygpu_drm_target offscreen_target;
    bool offscreen_target_ready;
    struct groad_window *swapchain_window;
};

struct groad_fps_result {
    double elapsed_s;
    double fps;
};

struct groad_frame_timing {
    uint64_t begin_ns;
    uint64_t build_ns;
    uint64_t software_draw_ns;
    uint64_t render_precheck_ns;
    uint64_t render_upload_ns;
    uint64_t render_start_ns;
    uint64_t render_wait_ns;
    uint64_t render_ns;
    uint64_t render_hw_ns;
    uint64_t render_hw_cycles;
    uint64_t kmd_queue_ns;
    uint64_t kmd_dependency_ns;
    uint64_t kmd_upload_ns;
    uint64_t kmd_hw_ns;
    uint64_t kmd_raster_ns;
    uint64_t kmd_present_ns;
    uint64_t kmd_c2h_ns;
    uint64_t kmd_total_ns;
    uint64_t read_open_ns;
    uint64_t read_transfer_ns;
    uint64_t read_close_ns;
    uint64_t read_ns;
    uint64_t probe_ns;
    uint64_t dump_ns;
    uint64_t submit_ns;
    uint64_t dispatch_ns;
    uint64_t total_ns;
    size_t read_bytes;
    uint32_t vertex_count;
    uint32_t triangle_count;
    uint32_t version;
    unsigned poll_count;
    uint32_t status;
    uint32_t seq_before;
    uint32_t seq_after;
    uint32_t raster_clock_hz;
    uint32_t raster_lane_count;
    struct mygpu_raster_phase_counters phases;
    struct mygpu_raster_stream_debug stream_debug;
    struct mygpu_raster_geometry_diagnostics geometry_diagnostics;
    bool render_hw_valid;
    bool kmd_timing_valid;
    bool kmd_hw_split_valid;
    bool phase_counters_valid;
    bool stream_debug_valid;
    bool geometry_diagnostics_valid;
};

struct groad_phase_counter_totals {
    uint64_t command_fetch_cycles;
    uint64_t vertex_fetch_cycles;
    uint64_t primitive_fetch_cycles;
    uint64_t input_fetch_cycles;
    uint64_t setup_cycles;
    uint64_t bin_cycles;
    uint64_t clear_cycles;
    uint64_t tile_fetch_cycles;
    uint64_t raster_cycles;
    uint64_t write_cycles;
    uint64_t axi_read_stall_cycles;
    uint64_t axi_write_stall_cycles;
    uint64_t renderer_mode;
};

struct groad_geometry_diagnostic_totals {
    uint64_t clip_coord_saturations;
    uint64_t uv_saturations;
    uint64_t clip_distance_overflows;
    uint64_t clip_attribute_overflows;
    uint64_t clip_intersections;
    uint64_t clipped_primitives;
    uint64_t varying_saturations;
};

struct groad_stream_counter_totals {
    uint64_t tile_list_write_count;
    uint64_t small_tile_count;
    uint64_t small_tile_entries;
    uint64_t ddr_tile_flush_count;
    uint64_t ddr_tile_fetch_count;
    uint64_t tile_hist_le4;
    uint64_t tile_hist_5_8;
    uint64_t tile_hist_9_16;
    uint64_t tile_hist_17_32;
    uint64_t tile_hist_gt32;
    uint64_t nonempty_tile_count;
    uint64_t tile_entry_total;
    uint64_t page_write_count;
    uint64_t page_alloc_count;
    uint64_t page_full_count;
    uint64_t page_partial_count;
    uint64_t lane_tiles[4];
    uint64_t lane_done[4];
    uint64_t lane_busy_cycles[4];
    uint64_t lane_wait_tile_cycles[4];
    uint64_t lane_wait_writeback_cycles[4];
    uint64_t lane_read_grants[4];
    uint64_t lane_write_grants[4];
    uint64_t lane_raster_cycles[4];
    uint64_t lane_writer_cycles[4];
    uint64_t lane_aw_stall_cycles[4];
    uint64_t lane_w_stall_cycles[4];
    uint64_t lane_skipped_write_tiles[4];
    uint64_t arb_wait_cycles;
    uint64_t scheduler_max_outstanding;
    uint64_t tiles_processed;
    uint64_t empty_tiles;
    uint64_t nonempty_tiles;
    uint64_t fb_clear_bursts;
    uint64_t fb_clear_beats;
    uint64_t frontend_prefetch_requests;
    uint64_t frontend_prefetch_hits;
    uint64_t frontend_prefetch_misses;
    uint64_t frontend_prefetch_completions;
    uint64_t frontend_prefetch_busy_cycles;
    uint64_t frontend_prefetch_wait_cycles;
    uint64_t frontend_prefetch_ar_stall_cycles;
    uint64_t frontend_prefetch_r_stall_cycles;
    uint64_t frontend_vertex_cache_hits;
    uint64_t frontend_vertex_cache_misses;
    uint64_t texture_cache_hits;
    uint64_t texture_cache_misses;
    uint64_t texture_cache_fills;
    uint64_t texture_cache_flushes;
    uint64_t texture_l2_hits;
    uint64_t texture_l2_misses;
    uint64_t texture_l2_fills;
    uint64_t texture_l2_flushes;
    uint64_t texture_l2_mem_reads;
    uint64_t texture_l2_bank_stalls;
    uint64_t texture_l2_parallel_cycles;
    uint32_t texture_l2_max_outstanding_peak;
    uint64_t texture_context_sum_cycles;
    uint64_t texture_context_active_cycles;
    uint64_t texture_context_parallel_cycles;
    uint64_t texture_context_full_cycles;
    uint32_t texture_context_max_inflight_peak;
    uint64_t texture_mshr_allocations;
    uint64_t texture_mshr_coalesces;
    uint64_t texture_hit_under_miss_cycles;
    uint32_t texture_mshr_max_occupancy_peak;
    uint64_t setup_cache_hits;
    uint64_t setup_cache_misses;
    uint64_t setup_cache_fills;
    uint64_t setup_cache_coalesced;
    uint64_t perspective_requests;
    uint64_t perspective_req_stall_cycles;
    uint64_t perspective_rsp_wait_cycles;
    uint64_t texture_requests;
    uint64_t texture_req_stall_cycles;
    uint64_t texture_rsp_wait_cycles;
    uint64_t setup_req_stall_cycles;
    uint64_t setup_rsp_wait_cycles;
    uint64_t tile_prefetch_current_hits;
    uint64_t tile_prefetch_next_hits;
    uint64_t tile_prefetch_requests;
    uint64_t tile_prefetch_completions;
    uint64_t tile_prefetch_wait_cycles;
    uint64_t geometry_total_cycles;
    uint64_t geometry_vertex_read_cycles;
    uint64_t geometry_transform_cycles;
    uint64_t geometry_vertex_write_cycles;
    uint64_t geometry_primitive_read_cycles;
    uint64_t geometry_clip_cycles;
    uint64_t geometry_primitive_write_cycles;
    uint64_t geometry_axi_read_wait_cycles;
    uint64_t geometry_axi_write_wait_cycles;
    uint64_t geometry_vertex_cache_hits;
    uint64_t geometry_vertex_cache_misses;
    uint64_t geometry_axi_read_bursts;
    uint64_t geometry_axi_write_bursts;
};

struct groad_frame_timing_totals {
    struct groad_frame_timing sum;
    struct groad_phase_counter_totals phase_sum;
    struct groad_stream_counter_totals stream_sum;
    struct groad_geometry_diagnostic_totals geometry_sum;
    uint64_t min_total_ns;
    uint64_t max_total_ns;
    unsigned frames;
    unsigned hw_frames;
    unsigned kmd_frames;
    unsigned kmd_split_frames;
    unsigned phase_frames;
    unsigned stream_frames;
    unsigned geometry_frames;
    uint32_t raster_clock_hz;
    uint32_t raster_lane_count;
};

struct groad_run_profiler {
    const char *mode;
    bool collect;
    bool print_frames;
    struct groad_frame_timing_totals totals;
};

struct groad_frame_profile {
    struct groad_frame_timing timing;
    uint64_t frame_start_ns;
    uint64_t stage_start_ns;
};

struct groad_fps_counter {
    const char *mode;
    uint64_t run_start_ns;
    uint64_t interval_start_ns;
    unsigned interval_base_frame;
};

enum groad_log_level {
    GROAD_LOG_QUIET,
    GROAD_LOG_ERROR,
    GROAD_LOG_INFO,
    GROAD_LOG_DEBUG,
    GROAD_LOG_TRACE,
};

enum groad_profile_mode {
    GROAD_PROFILE_OFF,
    GROAD_PROFILE_SUMMARY,
    GROAD_PROFILE_FRAMES,
};

enum groad_dump_mode {
    GROAD_DUMP_OFF,
    GROAD_DUMP_FIRST,
    GROAD_DUMP_ALL,
};

enum groad_frame_stage {
    GROAD_FRAME_STAGE_BEGIN,
    GROAD_FRAME_STAGE_BUILD,
    GROAD_FRAME_STAGE_SOFTWARE_DRAW,
    GROAD_FRAME_STAGE_PROBE,
    GROAD_FRAME_STAGE_DUMP,
    GROAD_FRAME_STAGE_SUBMIT,
    GROAD_FRAME_STAGE_DISPATCH,
};

struct groad_debug_config {
    enum groad_log_level log_level;
    enum groad_profile_mode profile_mode;
    enum groad_dump_mode dump_mode;
    enum groad_dump_mode probe_mode;
    const char *dump_dir;
    const char *dump_prefix;
    const char *trace_capture_path;
    const char *geometry_trace_path;
    const char *descriptor_trace_path;
    unsigned dump_skip;
    unsigned dump_limit;
    unsigned stats_every;
    unsigned benchmark_skip_frames;
    unsigned benchmark_frames;
    unsigned trace_frame;
    struct mygpu_fragment_probe_request fragment_probe;
    bool dump_and_exit;
    bool trace_and_exit;
};

struct groad_run {
    struct groad_debug_config debug;
    struct groad_run_profiler *profiler;
    struct groad_frame_profile *frame_profile;
    struct groad_fps_counter *fps_counter;
    const char *mode;
    unsigned dump_seen_frames;
    unsigned dumped_frames;
    unsigned probed_frames;
    unsigned completed_frames;
    unsigned benchmark_measured_frames;
    bool benchmark_started;
    bool trace_written;
    bool geometry_trace_written;
    bool fragment_probe_printed;
};

static bool read_unsigned_env(const char *name, unsigned *value);
static void groad_fps_counter_reset(struct groad_fps_counter *counter);
static void groad_run_profiler_reset(struct groad_run_profiler *profiler);
static void groad_fps_counter_maybe_print_interval(
    struct groad_fps_counter *counter, unsigned frame_count,
    unsigned stats_every);
static struct groad_device *groad_device_open_default(void);
static void groad_device_close(struct groad_device *device);
static int groad_device_ensure_swapchain(struct groad_device *device,
                                         struct groad_window *window);
static int groad_device_render_scene_to_framebuffer(
    struct groad_device *device, const groad_scene *scene, bool log_once,
    const struct groad_framebuffer *fb, struct groad_run *run);
static struct groad_run *groad_run_create(const char *mode,
                                          bool force_profile);
static void groad_run_destroy(struct groad_run *run);
static bool groad_run_should_log_info(const struct groad_run *run);
static void groad_run_begin_frame(struct groad_run *run);
static void groad_run_begin_stage(struct groad_run *run);
static void groad_run_end_stage(struct groad_run *run,
                                enum groad_frame_stage stage);
static void groad_run_set_scene_counts(struct groad_run *run,
                                       uint32_t vertex_count,
                                       uint32_t triangle_count);
static int groad_run_frame_ready(struct groad_run *run, const char *label,
                                 const struct groad_framebuffer *fb);
static int groad_run_frame_ready_profile(
    struct groad_run *run, struct groad_frame_profile *profile,
    const char *label, const struct groad_framebuffer *fb);
static int groad_context_queue_scene_frame_internal(
    struct groad_context *ctx, struct groad_window *window,
    const groad_scene *scene, const struct groad_framebuffer *fb);
static bool groad_run_should_stop(const struct groad_run *run);
static void groad_run_finish_frame(struct groad_run *run,
                                   unsigned frame_index, bool collect_profile);
static void groad_run_finish(struct groad_run *run, unsigned frame_count);

static const char *env_or_default(const char *name, const char *fallback)
{
    const char *value = getenv(name);

    return value && value[0] != '\0' ? value : fallback;
}

static bool env_truthy(const char *name, bool fallback)
{
    const char *value = getenv(name);

    if (!value || value[0] == '\0') {
        return fallback;
    }
    if (strcmp(value, "1") == 0 || strcmp(value, "true") == 0 ||
        strcmp(value, "yes") == 0 || strcmp(value, "on") == 0) {
        return true;
    }
    if (strcmp(value, "0") == 0 || strcmp(value, "false") == 0 ||
        strcmp(value, "no") == 0 || strcmp(value, "off") == 0) {
        return false;
    }
    return fallback;
}

static enum groad_log_level read_log_level_env(void)
{
    const char *value = getenv("GROAD_LOG");

    if (!value || value[0] == '\0' || strcmp(value, "info") == 0) {
        return GROAD_LOG_INFO;
    }
    if (strcmp(value, "quiet") == 0 || strcmp(value, "off") == 0) {
        return GROAD_LOG_QUIET;
    }
    if (strcmp(value, "error") == 0) {
        return GROAD_LOG_ERROR;
    }
    if (strcmp(value, "debug") == 0) {
        return GROAD_LOG_DEBUG;
    }
    if (strcmp(value, "trace") == 0) {
        return GROAD_LOG_TRACE;
    }

    fprintf(stderr, "Invalid GROAD_LOG value: %s\n", value);
    return GROAD_LOG_INFO;
}

static enum groad_profile_mode read_profile_mode_env(bool force_profile)
{
    const char *value = getenv("GROAD_PROFILE");

    if (!value || value[0] == '\0') {
        return force_profile ? GROAD_PROFILE_SUMMARY : GROAD_PROFILE_OFF;
    }
    if (strcmp(value, "off") == 0 || strcmp(value, "0") == 0) {
        return GROAD_PROFILE_OFF;
    }
    if (strcmp(value, "summary") == 0 || strcmp(value, "1") == 0) {
        return GROAD_PROFILE_SUMMARY;
    }
    if (strcmp(value, "frames") == 0 || strcmp(value, "frame") == 0) {
        return GROAD_PROFILE_FRAMES;
    }

    fprintf(stderr, "Invalid GROAD_PROFILE value: %s\n", value);
    return force_profile ? GROAD_PROFILE_SUMMARY : GROAD_PROFILE_OFF;
}

static enum groad_dump_mode read_dump_mode_env(const char *name)
{
    const char *value = getenv(name);

    if (!value || value[0] == '\0' || strcmp(value, "off") == 0 ||
        strcmp(value, "0") == 0) {
        return GROAD_DUMP_OFF;
    }
    if (strcmp(value, "first") == 0 || strcmp(value, "1") == 0) {
        return GROAD_DUMP_FIRST;
    }
    if (strcmp(value, "all") == 0) {
        return GROAD_DUMP_ALL;
    }

    fprintf(stderr, "Invalid %s value: %s\n", name, value);
    return GROAD_DUMP_OFF;
}

static bool read_fragment_probe_env(
    struct mygpu_fragment_probe_request *request)
{
    const char *value = getenv("GROAD_FRAGMENT_PROBE");
    char *end = NULL;
    unsigned long x;
    unsigned long y;

    if (!request) {
        return false;
    }
    memset(request, 0, sizeof(*request));
    if (!value || value[0] == '\0') {
        return true;
    }
    errno = 0;
    x = strtoul(value, &end, 0);
    if (errno != 0 || !end || end == value ||
        (*end != ',' && *end != ':')) {
        goto invalid;
    }
    value = end + 1;
    errno = 0;
    y = strtoul(value, &end, 0);
    if (errno != 0 || !end || end == value || *end != '\0' ||
        x > UINT16_MAX || y > UINT16_MAX) {
        goto invalid;
    }
    request->enabled = true;
    request->x = (uint16_t)x;
    request->y = (uint16_t)y;
    return true;

invalid:
    fprintf(stderr, "Invalid GROAD_FRAGMENT_PROBE value: %s\n",
            getenv("GROAD_FRAGMENT_PROBE"));
    return false;
}

static void groad_print_fragment_probe(
    struct groad_run *run, const char *backend,
    const struct mygpu_fragment_probe_request *request,
    const struct mygpu_fragment_probe_result *result)
{
    if (!run || run->fragment_probe_printed || !request ||
        !request->enabled || !result) {
        return;
    }
    if (result->status & MYGPU_PIXEL_PROBE_PASSIVE) {
        const struct mygpu_pixel_probe *p = &result->writeback;
        printf("GROAD fragment probe: backend=%s x=%u y=%u status=0x%08x "
               "mode=passive-PXP1 format_valid=%u valid=%u complete=%u "
               "error=%u lane=%u bank=%u\n",
               backend, request->x, request->y, result->status,
               p->format_valid, result->valid, p->complete, p->error,
               result->lane, result->pixel);
        if (p->format_valid) {
            printf("GROAD pixel tags: sequence=%u render=(%u,%u) tile=%u "
                   "rop_triangle=%u store_triangle=%u store_bank=%u store_addr=%u\n",
                   p->sequence, p->render_x, p->render_y, p->tile,
                   p->rop_triangle, p->store_triangle, p->store_bank, p->store_address);
            printf("GROAD pixel stages: rop=%u store=%u store_valid_set=%u "
                   "flush=%u flush_valid=%u axi=%u\n",
                   p->rop_seen, p->store_seen, p->store_valid_set,
                   p->flush_seen, p->flush_valid, p->axi_seen);
            printf("GROAD pixel colors: rop=0x%08x store=0x%08x "
                   "flush=0x%08x axi=0x%08x rop_depth=%d store_depth_input=%d\n",
                   p->rop_color, p->store_color, p->flush_color, p->axi_color,
                   p->rop_depth, p->store_depth);
            printf("GROAD pixel AXI: row=0x%016llx beat=%u word=%u "
                   "strobes=0x%x pixel_address=0x%016llx\n",
                   (unsigned long long)p->row_address, p->beat, p->word, p->strobes,
                   (unsigned long long)(p->row_address + 16u * p->beat + 4u * p->word));
            const struct mygpu_pixel_inputs *d = &result->inputs;
            printf("GROAD pixel inputs: format=PIN1 available=%u valid=%u "
                   "fault=%u associated=%u triangle=%u render=(%u,%u)\n",
                   d->format_valid, d->valid, d->fault, d->associated,
                   d->triangle, d->x, d->y);
            if (d->associated) {
                printf("GROAD pixel UV: u_over_w_q17_15=%d v_over_w_q17_15=%d "
                       "inv_w_q16_16=%d u_q17_15=%d v_q17_15=%d\n",
                       d->u_over_w, d->v_over_w, d->inv_w, d->u, d->v);
                printf("GROAD pixel ROP inputs: textured=%u texture_index=%u "
                       "texel=0x%08x primary=0x%08x destination=0x%08x "
                       "pipeline=0x%08x depth=%d\n",
                       d->textured, d->texture_index, d->texel, d->primary,
                       d->destination, d->pipeline, d->depth);
                uint32_t t = d->texture_debug;
                if (d->fury_tmu) {
                    /* Fury's response is not the legacy GROAD_FRAGMENT_TEXTURE layout. */
                    printf("GROAD pixel TMU: format=fury raw=0x%08x valid=%u "
                           "mip=%u linear=%u indexed=%u "
                           "lod_fraction=unavailable magnification=unavailable "
                           "min_filter=unavailable\n", t, (t >> 31) & 1u,
                           (t >> 15) & 15u, (t >> 29) & 1u, (t >> 30) & 1u);
                } else {
                    printf("GROAD pixel TMU: raw=0x%08x valid=%u mip0=%u mip1=%u "
                           "lod_fraction=%u/256 linear=%u mip_blend=%u "
                           "magnification=%u min_filter=%u\n", t,
                           !!(t & GROAD_FRAGMENT_TEXTURE_VALID),
                           (t >> GROAD_FRAGMENT_TEXTURE_MIP0_SHIFT) & 255u,
                           (t >> GROAD_FRAGMENT_TEXTURE_MIP1_SHIFT) & 255u,
                           (t >> GROAD_FRAGMENT_TEXTURE_LOD_FRAC_SHIFT) & 255u,
                           !!(t & GROAD_FRAGMENT_TEXTURE_LINEAR),
                           !!(t & GROAD_FRAGMENT_TEXTURE_MIP_BLEND),
                           !!(t & GROAD_FRAGMENT_TEXTURE_MAGNIFICATION),
                           (t & GROAD_FRAGMENT_TEXTURE_MIN_FILTER_MASK) >>
                               GROAD_FRAGMENT_TEXTURE_MIN_FILTER_SHIFT);
                }
            }
        }
        fflush(stdout);
        run->fragment_probe_printed = true;
        return;
    }
    printf("GROAD fragment probe: backend=%s x=%u y=%u status=0x%08x "
           "valid=%u "
           "output=%u textured=%u lane=%u pixel=%u triangle=%u "
           "u_over_w_q17_15=%d v_over_w_q17_15=%d "
           "inv_w_q16_16=%d u_q17_15=%d v_q17_15=%d "
           "texel=0x%08x primary=0x%08x destination=0x%08x "
           "final=0x%08x depth=%d\n",
           backend, request->x, request->y, result->status,
           result->valid ? 1u : 0u,
           result->output_enabled ? 1u : 0u,
           result->textured ? 1u : 0u, result->lane, result->pixel,
           result->triangle, result->u_over_w_q17_15,
           result->v_over_w_q17_15, result->inv_w_q16_16,
           result->u_q17_15, result->v_q17_15, result->texel,
           result->primary, result->destination, result->final_color,
           result->depth);
    printf("GROAD fragment texture: valid=%u mip0=%u mip1=%u "
           "lod_fraction=%u/256 linear=%u mip_blend=%u "
           "magnification=%u min_filter=%u\n",
           result->texture_debug_valid ? 1u : 0u,
           result->texture_mip0, result->texture_mip1,
           result->texture_lod_fraction,
           result->texture_linear ? 1u : 0u,
           result->texture_mip_blend ? 1u : 0u,
           result->texture_magnification ? 1u : 0u,
           result->texture_min_filter);
    printf("GROAD fragment setup: backend=%s triangle=%u "
           "pipeline=0x%08x texture_index=%u "
           "u_plane=(%d,%d,%d) v_plane=(%d,%d,%d) "
           "varying_fraction_bits=%u\n",
           backend, result->triangle, result->pipeline_state,
           result->texture_index, result->u_dx, result->u_dy,
           result->u_c, result->v_dx, result->v_dy, result->v_c,
           (result->pipeline_state & MYGPU_FRAGMENT_SETUP_EXTRA_PRECISION) ?
               16u : 8u);
    printf("GROAD fragment stages: configured=%u tile=%u coordinate=%u "
           "bounds=%u inv_w=%u coverage=%u depth=%u perspective=%u "
           "texture=%u fragment=%u write=%u\n",
           !!(result->status & GROAD_FRAGMENT_STATUS_CONFIGURED),
           !!(result->status & GROAD_FRAGMENT_STATUS_TILE_DISPATCH),
           !!(result->status & GROAD_FRAGMENT_STATUS_COORDINATE),
           !!(result->status & GROAD_FRAGMENT_STATUS_BOUNDS_PASS),
           !!(result->status & GROAD_FRAGMENT_STATUS_INV_W_PASS),
           !!(result->status & GROAD_FRAGMENT_STATUS_COVERAGE_PASS),
           !!(result->status & GROAD_FRAGMENT_STATUS_DEPTH_PASS),
           !!(result->status & GROAD_FRAGMENT_STATUS_PERSPECTIVE),
           !!(result->status & GROAD_FRAGMENT_STATUS_TEXTURE_RSP),
           !!(result->status & GROAD_FRAGMENT_STATUS_FRAGMENT_OUT),
           !!(result->status & GROAD_FRAGMENT_STATUS_TILE_WRITE));
    printf("GROAD fragment depth reject: backend=%s x=%u y=%u "
           "status=0x%08x valid=%u lane=%u pixel=%u triangle=%u "
           "pipeline=0x%08x incoming=%d stored=%d delta=%lld\n",
           backend, request->x, request->y,
           result->depth_reject_status,
           result->depth_reject_valid ? 1u : 0u,
           result->depth_reject_lane, result->depth_reject_pixel,
           result->depth_reject_triangle,
           result->depth_reject_pipeline_state,
           result->depth_reject_incoming,
           result->depth_reject_stored,
           (long long)result->depth_reject_incoming -
               (long long)result->depth_reject_stored);
    fflush(stdout);
    run->fragment_probe_printed = true;
}

static struct groad_debug_config groad_debug_config_from_env(
    bool force_profile)
{
    struct groad_debug_config cfg = {0};

    cfg.log_level = read_log_level_env();
    cfg.profile_mode = read_profile_mode_env(force_profile);
    cfg.dump_mode = read_dump_mode_env("GROAD_DUMP");
    cfg.probe_mode = read_dump_mode_env("GROAD_FRAME_PROBE");
    cfg.dump_dir = env_or_default("GROAD_DUMP_DIR", "dumps");
    cfg.dump_prefix = getenv("GROAD_DUMP_PREFIX");
    cfg.trace_capture_path = getenv("GROAD_TRACE_CAPTURE");
    cfg.geometry_trace_path = getenv("GROAD_GEOMETRY_TRACE");
    cfg.descriptor_trace_path = getenv("GROAD_DESCRIPTOR_TRACE");
    cfg.dump_and_exit = env_truthy("GROAD_DUMP_AND_EXIT", false);
    cfg.trace_and_exit = env_truthy("GROAD_TRACE_AND_EXIT", false);
    read_unsigned_env("GROAD_DUMP_SKIP", &cfg.dump_skip);
    read_unsigned_env("GROAD_DUMP_LIMIT", &cfg.dump_limit);
    read_unsigned_env("GROAD_STATS_EVERY", &cfg.stats_every);
    read_unsigned_env("GROAD_BENCHMARK_SKIP_FRAMES",
                      &cfg.benchmark_skip_frames);
    read_unsigned_env("GROAD_BENCHMARK_FRAMES", &cfg.benchmark_frames);
    read_unsigned_env("GROAD_TRACE_FRAME", &cfg.trace_frame);
    (void)read_fragment_probe_env(&cfg.fragment_probe);
    if ((cfg.stats_every != 0 || cfg.benchmark_frames != 0) &&
        cfg.profile_mode == GROAD_PROFILE_OFF) {
        cfg.profile_mode = GROAD_PROFILE_SUMMARY;
    }
    return cfg;
}

static bool groad_log_allows(const struct groad_debug_config *cfg,
                             enum groad_log_level level)
{
    return cfg && cfg->log_level >= level;
}

static int groad_ensure_directory(const char *path)
{
    struct stat st;

    if (!path || path[0] == '\0') {
        errno = EINVAL;
        return -1;
    }
    if (stat(path, &st) == 0) {
        if (S_ISDIR(st.st_mode)) {
            return 0;
        }
        errno = ENOTDIR;
        return -1;
    }
    if (errno != ENOENT) {
        return -1;
    }
    return mkdir(path, 0775);
}

static int groad_make_dump_path(char *buf, size_t buf_size,
                                const struct groad_debug_config *cfg,
                                const char *default_prefix,
                                unsigned frame_index)
{
    const char *dir = cfg && cfg->dump_dir ? cfg->dump_dir : "dumps";
    const char *prefix = cfg && cfg->dump_prefix && cfg->dump_prefix[0] ?
        cfg->dump_prefix : default_prefix;
    int written;

    if (!buf || !buf_size || !prefix || prefix[0] == '\0') {
        errno = EINVAL;
        return -1;
    }
    written = snprintf(buf, buf_size, "%s/%s-frame-%06u.ppm",
                       dir, prefix, frame_index);
    if (written < 0 || (size_t)written >= buf_size) {
        errno = ENAMETOOLONG;
        return -1;
    }
    return 0;
}

static bool read_unsigned_env(const char *name, unsigned *value)
{
    const char *text = getenv(name);
    char *end = NULL;
    unsigned long parsed;

    if (!text || text[0] == '\0') {
        return true;
    }

    errno = 0;
    parsed = strtoul(text, &end, 0);
    if (errno || end == text || *end != '\0' || parsed > 1000000000ul) {
        fprintf(stderr, "Invalid %s value: %s\n", name, text);
        errno = EINVAL;
        return false;
    }
    *value = (unsigned)parsed;
    return true;
}

static int groad_build_rgba8_mip(const uint8_t *pixels,
                                 unsigned width, unsigned height,
                                 unsigned requested_level,
                                 uint8_t **mip_pixels,
                                 unsigned *mip_width,
                                 unsigned *mip_height,
                                 unsigned *applied_level)
{
    const uint8_t *src = pixels;
    uint8_t *owned = NULL;
    unsigned current_width = width;
    unsigned current_height = height;
    unsigned current_level = 0;

    if (!pixels || !mip_pixels || !mip_width || !mip_height ||
        !applied_level || width == 0 || height == 0) {
        errno = EINVAL;
        return -1;
    }

    while (current_level < requested_level &&
           (current_width > 1 || current_height > 1)) {
        unsigned next_width = current_width > 1 ? current_width / 2u : 1u;
        unsigned next_height = current_height > 1 ? current_height / 2u : 1u;
        size_t next_bytes = (size_t)next_width * next_height * 4u;
        uint8_t *next = malloc(next_bytes);

        if (!next) {
            free(owned);
            errno = ENOMEM;
            return -1;
        }

        for (unsigned y = 0; y < next_height; ++y) {
            unsigned src_y0 = y * 2u;
            unsigned src_y1 = src_y0 + 2u;

            if (src_y1 > current_height) {
                src_y1 = current_height;
            }
            for (unsigned x = 0; x < next_width; ++x) {
                unsigned src_x0 = x * 2u;
                unsigned src_x1 = src_x0 + 2u;
                unsigned sums[4] = {0};
                unsigned sample_count = 0;

                if (src_x1 > current_width) {
                    src_x1 = current_width;
                }
                for (unsigned src_y = src_y0; src_y < src_y1; ++src_y) {
                    for (unsigned src_x = src_x0; src_x < src_x1; ++src_x) {
                        const uint8_t *texel =
                            src + ((size_t)src_y * current_width + src_x) * 4u;

                        for (unsigned channel = 0; channel < 4; ++channel) {
                            sums[channel] += texel[channel];
                        }
                        sample_count++;
                    }
                }
                for (unsigned channel = 0; channel < 4; ++channel) {
                    next[((size_t)y * next_width + x) * 4u + channel] =
                        (uint8_t)((sums[channel] + sample_count / 2u) /
                                  sample_count);
                }
            }
        }

        free(owned);
        owned = next;
        src = owned;
        current_width = next_width;
        current_height = next_height;
        current_level++;
    }

    *mip_pixels = owned;
    *mip_width = current_width;
    *mip_height = current_height;
    *applied_level = current_level;
    return 0;
}

static struct groad_device *groad_device_open_default(void)
{
    struct groad_device *device = calloc(1, sizeof(*device));
    const char *render_node;
    unsigned require_native = 0;

    if (!device) {
        return NULL;
    }

    device->drm.fd = -1;
    for (unsigned i = 0; i < MYGPU_FRAMEBUFFER_COUNT; ++i) {
        device->targets[i].bo.prime_fd = -1;
    }
    device->offscreen_target.bo.prime_fd = -1;
    device->render_timeout_ms = MYGPU_DEFAULT_RENDER_TIMEOUT_MS;
    if (!read_unsigned_env("GROAD_RENDER_TIMEOUT_MS",
                           &device->render_timeout_ms) ||
        !read_unsigned_env("GROAD_REQUIRE_NATIVE_TARGET", &require_native) ||
        require_native > 1u) {
        free(device);
        errno = EINVAL;
        return NULL;
    }
    render_node = getenv("GROAD_DRM_RENDER_NODE");
    if (mygpu_drm_device_open(&device->drm, render_node,
                              read_log_level_env() < GROAD_LOG_INFO) != 0) {
        free(device);
        return NULL;
    }
    if (require_native &&
        !(device->drm.capabilities & GROAD_CAP_NATIVE_RENDER_TARGET)) {
        fprintf(stderr, "Requested native render modes need the 1600x900 "
                "bitstream and matching GROAD driver; the loaded image "
                "still uses the legacy half-resolution target.\n");
        mygpu_drm_device_close(&device->drm);
        free(device);
        errno = EPROTONOSUPPORT;
        return NULL;
    }
    return device;
}

static void groad_device_close(struct groad_device *device)
{
    if (!device) {
        return;
    }
    for (unsigned i = 0; i < MYGPU_FRAMEBUFFER_COUNT; ++i) {
        mygpu_drm_target_destroy(&device->drm, &device->targets[i]);
    }
    mygpu_drm_target_destroy(&device->drm, &device->offscreen_target);
    mygpu_drm_device_close(&device->drm);
    free(device);
}

static int groad_device_ensure_swapchain(struct groad_device *device,
                                         struct groad_window *window)
{
    struct groad_window_surface_layout layout;
    struct groad_window_dmabuf buffers[MYGPU_FRAMEBUFFER_COUNT];
    uint32_t stride;
    uint64_t content_offset;

    if (!device || !window) {
        errno = EINVAL;
        return -1;
    }
    if (device->swapchain_window == window) {
        return 0;
    }
    if (device->swapchain_window) {
        errno = EBUSY;
        return -1;
    }
    if (groad_window_get_surface_layout(window, &layout) != 0) {
        return -1;
    }
    if (!layout.content_width || !layout.content_height ||
        layout.content_width > device->drm.max_width ||
        layout.content_height > device->drm.max_height ||
        (layout.content_width & 15u) ||
        (!(device->drm.capabilities & GROAD_CAP_NATIVE_RENDER_TARGET) &&
         (layout.content_height & 15u)) ||
        (layout.surface_width & 15u) ||
        layout.surface_width < layout.content_width) {
        fprintf(stderr,
                "Unsupported GROAD FPGA render target: content=%ux%u "
                "surface=%ux%u max=%ux%u; content dimensions must be "
                "compatible with the loaded bitstream and surface width must preserve a "
                "64-byte stride alignment\n",
                layout.content_width, layout.content_height,
                layout.surface_width, layout.surface_height,
                device->drm.max_width, device->drm.max_height);
        errno = EINVAL;
        return -1;
    }
    stride = layout.surface_width * 4u;
    content_offset = (uint64_t)layout.content_y * stride;
    memset(buffers, 0, sizeof(buffers));
    for (unsigned i = 0; i < MYGPU_FRAMEBUFFER_COUNT; ++i) {
        if (mygpu_drm_target_create(
                &device->drm, &device->targets[i], layout.surface_width,
                layout.surface_height, layout.content_width,
                layout.content_height, stride, content_offset) != 0) {
            for (unsigned j = 0; j <= i; ++j) {
                mygpu_drm_target_destroy(&device->drm,
                                         &device->targets[j]);
            }
            return -1;
        }
        buffers[i].fd = device->targets[i].bo.prime_fd;
        buffers[i].map = device->targets[i].bo.map;
        buffers[i].size = device->targets[i].bo.size;
        buffers[i].width = layout.surface_width;
        buffers[i].height = layout.surface_height;
        buffers[i].stride = stride;
        buffers[i].modifier = DRM_FORMAT_MOD_LINEAR;
        buffers[i].handle = &device->targets[i];
    }
    if (groad_window_import_dmabufs(window, buffers,
                                    MYGPU_FRAMEBUFFER_COUNT) != 0) {
        for (unsigned i = 0; i < MYGPU_FRAMEBUFFER_COUNT; ++i) {
            mygpu_drm_target_destroy(&device->drm,
                                     &device->targets[i]);
        }
        return -1;
    }
    device->swapchain_window = window;
    return 0;
}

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


struct groad_context *groad_create_context(int width, int height)
{
    struct groad_context *ctx = calloc(1, sizeof(*ctx));

    if (!ctx) {
        return NULL;
    }

    ctx->impl = mygpu_pipeline_create(width, height);
    if (!ctx->impl) {
        free(ctx);
        return NULL;
    }
    ctx->width = (uint32_t)width;
    ctx->height = (uint32_t)height;
    mygpu_hw_scene_init(&ctx->captured_scene);

    return ctx;
}

static void groad_context_destroy_runtime(struct groad_context *ctx)
{
    if (!ctx) {
        return;
    }
    if (ctx->run) {
        if (!ctx->runtime_finished) {
            groad_run_finish(ctx->run, ctx->finished_frames);
        }
        groad_run_destroy(ctx->run);
        ctx->run = NULL;
    }
    groad_device_close(ctx->device);
    ctx->device = NULL;
    ctx->fpga_enabled = false;
    ctx->runtime_finished = false;
    ctx->finished_frames = 0;
    ctx->submitted_frames = 0;
    ctx->async_pipeline_used = false;
}

void groad_destroy_context(struct groad_context *ctx)
{
    if (!ctx) {
        return;
    }
    groad_context_destroy_runtime(ctx);
    mygpu_hw_scene_destroy(&ctx->captured_scene);
    mygpu_pipeline_destroy(ctx->impl);
    free(ctx);
}

int groad_context_use_software(struct groad_context *ctx,
                               const char *label,
                               bool force_profile)
{
    if (!ctx) {
        errno = EINVAL;
        return -1;
    }

    groad_context_destroy_runtime(ctx);
    ctx->run = groad_run_create("software", force_profile);
    if (!ctx->run) {
        return -1;
    }
    ctx->frame_label = label ? label : "software";
    ctx->fpga_enabled = false;
    return 0;
}

int groad_context_use_fpga(struct groad_context *ctx,
                           const char *label,
                           bool force_profile)
{
    if (!ctx) {
        errno = EINVAL;
        return -1;
    }

    groad_context_destroy_runtime(ctx);
    ctx->device = groad_device_open_default();
    if (!ctx->device) {
        return -1;
    }
    ctx->run = groad_run_create("fpga", force_profile);
    if (!ctx->run) {
        groad_device_close(ctx->device);
        ctx->device = NULL;
        return -1;
    }
    ctx->frame_label = label ? label : "fpga";
    ctx->fpga_enabled = true;
    if (groad_run_should_log_info(ctx->run)) {
        printf("GROAD GPU stack: render-node=%s GEM DMA-BUF swapchain=%u "
               "resources=managed-vram render-target=ddr4-vram "
               "present=hardware-blit\n",
               ctx->device->drm.node, MYGPU_FRAMEBUFFER_COUNT);
        fflush(stdout);
    }
    return 0;
}

int groad_context_light_vertex(struct groad_context *ctx,
                               const uint32_t words[GROAD_LIGHT_PACKET_WORDS],
                               uint32_t *argb)
{
    if (!ctx || !ctx->fpga_enabled || !ctx->device) {
        errno = ENODEV;
        return -1;
    }
    return mygpu_drm_light_vertex(&ctx->device->drm, words, argb);
}

bool groad_context_uses_fpga(const struct groad_context *ctx)
{
    return ctx && ctx->fpga_enabled;
}

bool groad_context_should_log_info(const struct groad_context *ctx)
{
    return ctx && groad_run_should_log_info(ctx->run);
}

void groad_context_begin_frame(struct groad_context *ctx)
{
    if (!ctx) {
        return;
    }
    groad_run_begin_frame(ctx->run);
}

int groad_context_begin_window_frame(struct groad_context *ctx,
                                     struct groad_window *window,
                                     struct groad_framebuffer *fb)
{
    int rc;

    if (!ctx || !window || !fb) {
        errno = EINVAL;
        return -1;
    }
    groad_context_begin_frame(ctx);
    groad_run_begin_stage(ctx->run);
    if (ctx->fpga_enabled) {
        if (groad_device_ensure_swapchain(ctx->device, window) != 0) {
            groad_run_end_stage(ctx->run, GROAD_FRAME_STAGE_BEGIN);
            return -1;
        }
        rc = groad_window_begin_frame(window, fb);
    } else {
        rc = groad_window_begin_frame(window, fb);
    }
    groad_run_end_stage(ctx->run, GROAD_FRAME_STAGE_BEGIN);
    return rc;
}

void groad_context_begin_build(struct groad_context *ctx)
{
    if (ctx) {
        groad_run_begin_stage(ctx->run);
    }
}

int groad_context_begin_offscreen_frame(struct groad_context *ctx,
                                        struct groad_framebuffer *fb)
{
    struct groad_device *device;
    struct mygpu_drm_target *target;

    if (!ctx || !fb) {
        errno = EINVAL;
        return -1;
    }
    if (!ctx->fpga_enabled || !ctx->device) {
        errno = ENODEV;
        return -1;
    }
    device = ctx->device;
    if (!(device->drm.capabilities & GROAD_CAP_NATIVE_RENDER_TARGET)) {
        errno = EPROTONOSUPPORT;
        return -1;
    }
    if (!ctx->width || !ctx->height || (ctx->width & 15u) ||
        ctx->width > device->drm.max_width ||
        ctx->height > device->drm.max_height || ctx->width > UINT32_MAX / 4u) {
        errno = EINVAL;
        return -1;
    }
    target = &device->offscreen_target;
    if (!device->offscreen_target_ready) {
        if (mygpu_drm_target_create(&device->drm, target,
                                    ctx->width, ctx->height,
                                    ctx->width, ctx->height,
                                    ctx->width * 4u, 0) != 0) {
            int saved_errno = errno;
            mygpu_drm_target_destroy(&device->drm, target);
            errno = saved_errno;
            return -1;
        }
        device->offscreen_target_ready = true;
    }
    *fb = (struct groad_framebuffer){
        .pixels = target->bo.map,
        .stride = target->stride,
        .width = (int)target->width,
        .height = (int)target->height,
        .handle = target,
    };
    return 0;
}

void groad_context_end_build(struct groad_context *ctx)
{
    if (ctx) {
        groad_run_end_stage(ctx->run, GROAD_FRAME_STAGE_BUILD);
    }
}

void groad_context_begin_software_draw(struct groad_context *ctx)
{
    if (ctx) {
        groad_run_begin_stage(ctx->run);
    }
}

void groad_context_end_software_draw(struct groad_context *ctx)
{
    if (ctx) {
        groad_run_end_stage(ctx->run, GROAD_FRAME_STAGE_SOFTWARE_DRAW);
    }
}

int groad_context_begin_scene(struct groad_context *ctx)
{
    if (!ctx || !ctx->impl || ctx->scene_capture_active) {
        errno = EINVAL;
        return -1;
    }
    mygpu_hw_scene_reset(&ctx->captured_scene);
    int rc = mygpu_pipeline_begin_scene_capture(ctx->impl,
                                               &ctx->captured_scene);
    ctx->scene_capture_active = rc == 0;
    return rc;
}

int groad_context_end_scene(struct groad_context *ctx)
{
    int rc;

    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    rc = mygpu_pipeline_end_scene_capture(ctx->impl);
    ctx->scene_capture_active = false;
    if (rc != 0 || !ctx->run || ctx->run->trace_written ||
        !ctx->run->debug.trace_capture_path ||
        ctx->run->debug.trace_capture_path[0] == '\0' ||
        ctx->submitted_frames != ctx->run->debug.trace_frame) {
        return rc;
    }
    if (groad_trace_save(ctx->run->debug.trace_capture_path,
                         ctx->width, ctx->height,
                         &ctx->captured_scene) != 0) {
        fprintf(stderr, "Failed to save GROAD UMD trace %s: %s\n",
                ctx->run->debug.trace_capture_path, strerror(errno));
        return -1;
    }
    ctx->run->trace_written = true;
    printf("GROAD UMD trace saved: %s frame=%u vertices=%u "
           "triangles=%u draws=%u textures=%u\n",
           ctx->run->debug.trace_capture_path,
           ctx->run->debug.trace_frame,
           ctx->captured_scene.vertex_count,
           ctx->captured_scene.triangle_count,
           ctx->captured_scene.draw_count,
           ctx->captured_scene.texture_resource_count);
    fflush(stdout);
    return 0;
}

int groad_context_captured_draw_count(const struct groad_context *ctx,
                                      uint32_t *draw_count)
{
    if (!ctx || !draw_count || !ctx->scene_capture_active) {
        errno = EINVAL;
        return -1;
    }
    *draw_count = ctx->captured_scene.draw_count;
    return 0;
}

int groad_context_save_captured_trace(struct groad_context *ctx,
                                      const char *path)
{
    if (!ctx || !path || ctx->scene_capture_active) {
        errno = EINVAL;
        return -1;
    }
    /* Reserve the name before the trace writer's atomic rename. */
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0)
        return -1;
    if (close(fd) != 0) {
        int saved_errno = errno;
        unlink(path);
        errno = saved_errno;
        return -1;
    }
    if (groad_trace_save(path, ctx->width, ctx->height,
                         &ctx->captured_scene) != 0) {
        int saved_errno = errno;
        unlink(path);
        errno = saved_errno;
        return -1;
    }
    return 0;
}

int groad_context_render_captured_reference(struct groad_context *ctx,
                                            const struct groad_framebuffer *fb)
{
    if (!ctx || !fb || ctx->scene_capture_active) {
        errno = EINVAL;
        return -1;
    }
    struct groad_context *reference = groad_create_context(fb->width, fb->height);
    if (!reference)
        return -1;
    int rc = groad_context_render_scene(reference, &ctx->captured_scene, fb);
    int saved_errno = errno;
    groad_destroy_context(reference);
    errno = saved_errno;
    return rc;
}

static int groad_context_render_scene_scaled(struct groad_context *ctx,
                                             const groad_scene *scene,
                                             const struct groad_framebuffer *fb,
                                             unsigned render_scale)
{
    if (!ctx || !scene || !fb) {
        errno = EINVAL;
        return -1;
    }
    groad_run_set_scene_counts(ctx->run, scene->vertex_count,
                               scene->triangle_count);
    if (!ctx->fpga_enabled) {
        struct mygpu_framebuffer mygpu_fb = to_mygpu_fb(fb);
        const char *trace_path = ctx->run ?
            ctx->run->debug.geometry_trace_path : NULL;
        bool capture_geometry = trace_path && trace_path[0] != '\0' &&
            !ctx->run->geometry_trace_written;
        int render_rc;
        int render_errno = 0;
        int trace_rc = 0;
        struct mygpu_fragment_probe_result fragment_probe = {0};

        mygpu_pipeline_bind_framebuffer(ctx->impl, &mygpu_fb);
        mygpu_pipeline_set_fragment_probe(
            ctx->impl, ctx->run ? &ctx->run->debug.fragment_probe : NULL);
        if (capture_geometry &&
            mygpu_pipeline_begin_geometry_trace_scaled(
                ctx->impl, trace_path, render_scale) != 0) {
            return -1;
        }
        render_rc = mygpu_pipeline_render_scene_scaled(ctx->impl, scene,
                                                       render_scale);
        if (render_rc != 0) {
            render_errno = errno;
        }
        if (capture_geometry) {
            trace_rc = mygpu_pipeline_end_geometry_trace(ctx->impl);
            if (trace_rc == 0) {
                ctx->run->geometry_trace_written = true;
                printf("GROAD geometry trace saved: %s backend=software\n",
                       trace_path);
                fflush(stdout);
            }
        }
        if (render_rc != 0) {
            errno = render_errno;
            return -1;
        }
        if (ctx->run && ctx->run->debug.fragment_probe.enabled) {
            (void)mygpu_pipeline_get_fragment_probe(ctx->impl,
                                                    &fragment_probe);
            groad_print_fragment_probe(
                ctx->run, "software", &ctx->run->debug.fragment_probe,
                &fragment_probe);
        }
        return trace_rc;
    }
    if (!ctx->device) {
        errno = ENODEV;
        return -1;
    }
    return groad_device_render_scene_to_framebuffer(
        ctx->device, scene, true, fb, ctx->run);
}

int groad_context_render_scene(struct groad_context *ctx,
                               const groad_scene *scene,
                               const struct groad_framebuffer *fb)
{
    return groad_context_render_scene_scaled(ctx, scene, fb, 1u);
}

int groad_context_readback_capture(struct groad_context *ctx,
                                   const struct groad_framebuffer *fb,
                                   bool *submitted)
{
    if (!ctx || !ctx->scene_capture_active || !fb || !fb->pixels ||
        fb->width <= 0 || fb->height <= 0 || !submitted) {
        errno = EINVAL;
        return -1;
    }
    *submitted = false;
    groad_scene snapshot;
    groad_scene_init(&snapshot);
    int rc = mygpu_pipeline_snapshot_capture(ctx->impl, &snapshot);
    if (rc == 0 && !snapshot.draw_count) {
        /* A clear has a known color without a draw. The EXEC ABI takes a
         * nonempty scene; the mapped host target is already owned by us. */
        for (int y = 0; y < fb->height; ++y) {
            uint32_t *row = (uint32_t *)((uint8_t *)fb->pixels + (size_t)y * fb->stride);
            for (int x = 0; x < fb->width; ++x)
                row[x] = snapshot.clear_color;
        }
    } else if (rc == 0 && ctx->fpga_enabled) {
        rc = groad_context_render_scene(ctx, &snapshot, fb);
        *submitted = rc == 0;
    } else if (rc == 0) {
        /* Optional capture on the software backend must not reset live state. */
        struct groad_context *reference = groad_create_context(fb->width, fb->height);
        rc = reference ? groad_context_render_scene(reference, &snapshot, fb) : -1;
        if (reference)
            groad_destroy_context(reference);
    }
    groad_scene_destroy(&snapshot);
    return rc;
}

int groad_context_render_captured_scene(struct groad_context *ctx,
                                        const struct groad_framebuffer *fb)
{
    if (!ctx) {
        errno = EINVAL;
        return -1;
    }
    return groad_context_render_scene(ctx, &ctx->captured_scene, fb);
}

int groad_context_present_scene(struct groad_context *ctx,
                                struct groad_window *window,
                                const groad_scene *scene,
                                const struct groad_framebuffer *fb)
{
    if (!ctx || !window || !scene || !fb || !ctx->fpga_enabled ||
        !ctx->device) {
        errno = EINVAL;
        return -1;
    }
    groad_run_set_scene_counts(ctx->run, scene->vertex_count,
                               scene->triangle_count);
    return groad_context_queue_scene_frame_internal(ctx, window, scene, fb);
}

int groad_context_present_captured_scene(
    struct groad_context *ctx, struct groad_window *window,
    const struct groad_framebuffer *fb)
{
    if (!ctx) {
        errno = EINVAL;
        return -1;
    }
    return groad_context_present_scene(ctx, window, &ctx->captured_scene, fb);
}

int groad_context_replay_trace(struct groad_context *ctx,
                               struct groad_window *window,
                               const struct groad_trace *trace,
                               const struct groad_framebuffer *fb)
{
    return groad_context_replay_trace_prefix(ctx, window, trace,
                                             UINT32_MAX, fb);
}

int groad_context_replay_trace_prefix(struct groad_context *ctx,
                                      struct groad_window *window,
                                      const struct groad_trace *trace,
                                      uint32_t draw_limit,
                                      const struct groad_framebuffer *fb)
{
    struct groad_trace_info info;
    groad_scene scene;
    unsigned render_scale = 1u;

    if (!ctx || !window || !trace || !fb ||
        groad_trace_get_info(trace, &info) != 0 ||
        fb->width != (int)info.width || fb->height != (int)info.height) {
        errno = EINVAL;
        return -1;
    }
    if (draw_limit == UINT32_MAX) {
        draw_limit = info.draw_count;
    }
    if (groad_trace_get_scene_prefix(trace, draw_limit, &scene) != 0) {
        return -1;
    }
    if (ctx->fpga_enabled) {
        return groad_context_present_scene(ctx, window, &scene, fb);
    }

    const char *scale_env = getenv("GROAD_REPLAY_RENDER_SCALE");
    if (scale_env && scale_env[0]) {
        if (strcmp(scale_env, "2") == 0) {
            render_scale = 2u;
        } else if (strcmp(scale_env, "1") != 0) {
            fprintf(stderr, "GROAD_REPLAY_RENDER_SCALE must be 1 or 2\n");
            errno = EINVAL;
            groad_window_cancel_frame(window, fb);
            return -1;
        }
    }
    printf("GROAD software replay grid: present=%dx%d render=%ux%u scale=%u\n",
           fb->width, fb->height, fb->width / render_scale,
           fb->height / render_scale, render_scale);
    groad_context_begin_software_draw(ctx);
    if (groad_context_render_scene_scaled(ctx, &scene, fb, render_scale) != 0) {
        groad_context_end_software_draw(ctx);
        groad_window_cancel_frame(window, fb);
        return -1;
    }
    groad_context_end_software_draw(ctx);
    if (groad_context_frame_ready(ctx, fb) != 0) {
        groad_window_cancel_frame(window, fb);
        return -1;
    }
    groad_context_submit_frame(ctx, window);
    return 0;
}

int groad_context_flush(struct groad_context *ctx)
{
    if (!ctx) {
        errno = EINVAL;
        return -1;
    }
    /* EXEC currently waits for completion before the frame is presented. */
    return 0;
}

int groad_context_frame_ready(struct groad_context *ctx,
                              const struct groad_framebuffer *fb)
{
    if (!ctx || !fb) {
        errno = EINVAL;
        return -1;
    }
    return groad_run_frame_ready(ctx->run, ctx->frame_label, fb);
}

void groad_context_submit_frame(struct groad_context *ctx,
                                struct groad_window *window)
{
    if (!ctx || !window) {
        return;
    }
    groad_run_begin_stage(ctx->run);
    groad_window_swap_buffers(window);
    groad_run_end_stage(ctx->run, GROAD_FRAME_STAGE_SUBMIT);
}

int groad_context_poll_events(struct groad_context *ctx,
                              struct groad_window *window,
                              unsigned frame_index)
{
    int rc;

    if (!ctx || !window) {
        errno = EINVAL;
        return -1;
    }
    if (ctx->async_pipeline_used) {
        return groad_window_poll_events(window);
    }
    groad_run_begin_stage(ctx->run);
    rc = groad_window_poll_events(window);
    groad_run_end_stage(ctx->run, GROAD_FRAME_STAGE_DISPATCH);
    if (rc < 0) {
        groad_context_finish_frame(ctx, frame_index);
    }
    return rc;
}

void groad_context_finish_frame(struct groad_context *ctx,
                                unsigned frame_index)
{
    if (!ctx) {
        return;
    }
    groad_run_finish_frame(ctx->run, frame_index, true);
    ctx->finished_frames = frame_index;
}

void groad_context_finish_presented_frame(struct groad_context *ctx,
                                         unsigned frame_index)
{
    if (!ctx || !ctx->run) {
        return;
    }
    struct groad_run *run = ctx->run;
    ctx->async_pipeline_used = true;
    ctx->finished_frames = frame_index;
    run->completed_frames = frame_index;
    if (!run->benchmark_started && run->debug.benchmark_frames != 0 &&
        frame_index >= run->debug.benchmark_skip_frames) {
        /* The next completed frame starts the measured interval. Producer
         * frames already queued beyond this boundary stay in the pipeline. */
        groad_run_profiler_reset(run->profiler);
        groad_fps_counter_reset(run->fps_counter);
        run->benchmark_measured_frames = 0;
        run->benchmark_started = true;
        return;
    }
    /* The producer may already be profiling another frame. Completion FPS
     * uses this submission, while per-job timings come from the presenter. */
    groad_run_finish_frame(run, frame_index, false);
}

uint64_t groad_context_submission_limit(const struct groad_context *ctx)
{
    if (!ctx || !ctx->run || ctx->run->debug.benchmark_frames == 0) {
        return 0;
    }
    return (uint64_t)ctx->run->debug.benchmark_skip_frames +
           ctx->run->debug.benchmark_frames;
}

bool groad_context_should_stop(const struct groad_context *ctx)
{
    return ctx && groad_run_should_stop(ctx->run);
}

void groad_context_finish(struct groad_context *ctx, unsigned frame_count)
{
    if (!ctx || ctx->runtime_finished) {
        return;
    }
    if (ctx->async_pipeline_used) {
        frame_count = ctx->finished_frames;
    }
    groad_run_finish(ctx->run, frame_count);
    ctx->runtime_finished = true;
    ctx->finished_frames = frame_count;
}

void groad_bind_framebuffer(struct groad_context *ctx,
                            const struct groad_framebuffer *fb)
{
    struct mygpu_framebuffer mygpu_fb = to_mygpu_fb(fb);

    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_pipeline_bind_framebuffer(ctx->impl, &mygpu_fb);
}

void groad_viewport(struct groad_context *ctx, int x, int y,
                    int width, int height)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_viewport(ctx->impl, x, y, width, height);
}

void groad_clear_color(struct groad_context *ctx,
                       uint8_t r, uint8_t g, uint8_t b)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_clear_color(ctx->impl, r, g, b);
}

void groad_clear_buffers(struct groad_context *ctx,
                         bool color, bool depth)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_clear_buffers(ctx->impl, color, depth);
}

void groad_clear(struct groad_context *ctx)
{
    groad_clear_buffers(ctx, true, true);
}

void groad_matrix_mode(struct groad_context *ctx,
                       enum groad_matrix_mode mode)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_matrix_mode(ctx->impl, (enum mygpu_matrix_mode)mode);
}

void groad_load_identity(struct groad_context *ctx)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_load_identity(ctx->impl);
}

void groad_push_matrix(struct groad_context *ctx)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_push_matrix(ctx->impl);
}

void groad_pop_matrix(struct groad_context *ctx)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_pop_matrix(ctx->impl);
}

void groad_load_matrixf(struct groad_context *ctx, const float values[16])
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_load_matrixf(ctx->impl, values);
}

void groad_get_floatv(const struct groad_context *ctx,
                      enum groad_matrix_name name, float values[16])
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_get_floatv(ctx->impl, (enum mygpu_matrix_name)name, values);
}

void groad_scalef(struct groad_context *ctx, float x, float y, float z)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_scalef(ctx->impl, x, y, z);
}

void groad_frustum(struct groad_context *ctx,
                   double left, double right, double bottom, double top,
                   double near_z, double far_z)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_frustum(ctx->impl, left, right, bottom, top, near_z, far_z);
}

void groad_ortho(struct groad_context *ctx,
                 double left, double right, double bottom, double top,
                 double near_z, double far_z)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_ortho(ctx->impl, left, right, bottom, top, near_z, far_z);
}

void groad_perspective(struct groad_context *ctx, float fovy_degrees,
                       float aspect, float near_z, float far_z)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_perspective(ctx->impl, fovy_degrees, aspect, near_z, far_z);
}

void groad_look_at(struct groad_context *ctx,
                   float eye_x, float eye_y, float eye_z,
                   float center_x, float center_y, float center_z,
                   float up_x, float up_y, float up_z)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_look_at(ctx->impl, eye_x, eye_y, eye_z, center_x, center_y,
                  center_z, up_x, up_y, up_z);
}

void groad_translatef(struct groad_context *ctx, float x, float y, float z)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_translatef(ctx->impl, x, y, z);
}

void groad_rotatef(struct groad_context *ctx, float degrees,
                   float x, float y, float z)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_rotatef(ctx->impl, degrees, x, y, z);
}

void groad_begin(struct groad_context *ctx, enum groad_primitive prim)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_begin(ctx->impl, (enum mygpu_primitive)prim);
}

void groad_color4ub(struct groad_context *ctx,
                    uint8_t r, uint8_t g, uint8_t b, uint8_t a)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_color4ub(ctx->impl, r, g, b, a);
}

void groad_enable(struct groad_context *ctx, enum groad_cap cap)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_enable(ctx->impl, (enum mygpu_cap)cap);
}

void groad_disable(struct groad_context *ctx, enum groad_cap cap)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_disable(ctx->impl, (enum mygpu_cap)cap);
}

void groad_alpha_func(struct groad_context *ctx,
                      enum groad_compare_func func, float reference)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_alpha_func(ctx->impl, (enum mygpu_compare_func)func, reference);
}

int groad_blend_func(struct groad_context *ctx,
                     enum groad_blend_factor src,
                     enum groad_blend_factor dst)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_blend_func(ctx->impl, (enum mygpu_blend_factor)src,
                            (enum mygpu_blend_factor)dst);
}

void groad_depth_func(struct groad_context *ctx,
                      enum groad_compare_func func)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_depth_func(ctx->impl, (enum mygpu_compare_func)func);
}

void groad_depth_mask(struct groad_context *ctx, bool enable)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_depth_mask(ctx->impl, enable);
}

void groad_depth_range(struct groad_context *ctx,
                       double near_value, double far_value)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_depth_range(ctx->impl, near_value, far_value);
}

int groad_tex_envf(struct groad_context *ctx,
                   enum groad_texture_env_target target,
                   enum groad_texture_env_parameter pname,
                   enum groad_texture_env_mode mode)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_tex_envf(
        ctx->impl, (enum mygpu_texture_env_target)target,
        (enum mygpu_texture_env_parameter)pname,
        (enum mygpu_texture_env_mode)mode);
}

void groad_tex_coord2f(struct groad_context *ctx, float u, float v)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_tex_coord2f(ctx->impl, u, v);
}

int groad_gen_textures(struct groad_context *ctx, int count,
                       uint32_t *textures)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_gen_textures(ctx->impl, count, textures);
}

int groad_bind_texture(struct groad_context *ctx, enum groad_cap target,
                       uint32_t texture)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_bind_texture(ctx->impl, (enum mygpu_cap)target, texture);
}

int groad_tex_parameterf(struct groad_context *ctx, enum groad_cap target,
                         enum groad_texture_parameter pname, float value)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_tex_parameterf(
        ctx->impl, (enum mygpu_cap)target,
        (enum mygpu_texture_parameter)pname, value);
}

int groad_pixel_storei(struct groad_context *ctx,
                       enum groad_pixel_store_parameter pname, int value)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_pixel_storei(
        ctx->impl, (enum mygpu_pixel_store_parameter)pname, value);
}

int groad_tex_image_2d(struct groad_context *ctx, enum groad_cap target,
                       int level, int internal_format, int width, int height,
                       int border, enum groad_pixel_format format,
                       enum groad_pixel_type type, const void *pixels)
{
    unsigned requested_mip = 0;
    unsigned mip_width;
    unsigned mip_height;
    unsigned applied_mip;
    uint8_t *mip_pixels = NULL;
    int rc;

    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    if (!read_unsigned_env("GROAD_TEXTURE_FORCE_MIP", &requested_mip)) {
        return -1;
    }
    if (requested_mip == 0 || !pixels || target != GROAD_TEXTURE_2D ||
        level != 0 || internal_format != GROAD_RGBA || format != GROAD_RGBA ||
        type != GROAD_UNSIGNED_BYTE || border != 0 || width <= 0 ||
        height <= 0 || (uint32_t)width > MYGPU_TEXTURE_MAX_DIMENSION ||
        (uint32_t)height > MYGPU_TEXTURE_MAX_DIMENSION) {
        return mygpu_tex_image_2d(ctx->impl, (enum mygpu_cap)target, level,
                                  internal_format, width, height, border,
                                  (enum mygpu_pixel_format)format,
                                  (enum mygpu_pixel_type)type, pixels);
    }

    if (groad_build_rgba8_mip(pixels, (unsigned)width, (unsigned)height,
                              requested_mip, &mip_pixels, &mip_width,
                              &mip_height, &applied_mip) != 0) {
        return -1;
    }
    rc = mygpu_tex_image_2d(ctx->impl, (enum mygpu_cap)target, level,
                            internal_format, (int)mip_width, (int)mip_height,
                            border, (enum mygpu_pixel_format)format,
                            (enum mygpu_pixel_type)type,
                            mip_pixels ? mip_pixels : pixels);
    free(mip_pixels);

    if (rc == 0 && applied_mip != 0 &&
        read_log_level_env() >= GROAD_LOG_INFO) {
        printf("GROAD texture mip override: requested=%u applied=%u "
               "%dx%d -> %ux%u\n",
               requested_mip, applied_mip, width, height,
               mip_width, mip_height);
    }
    return rc;
}

int groad_tex_image_2d_indexed8(
    struct groad_context *ctx, enum groad_cap target,
    int width, int height, int row_stride, const uint8_t *indices,
    const uint8_t *palette_rgba, int transparent_index)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_tex_image_2d_indexed8(
        ctx->impl, (enum mygpu_cap)target, width, height, row_stride,
        indices, palette_rgba, transparent_index);
}

int groad_tex_sub_image_2d(struct groad_context *ctx,
                           enum groad_cap target, int level,
                           int xoffset, int yoffset, int width, int height,
                           enum groad_pixel_format format,
                           enum groad_pixel_type type, const void *pixels)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_tex_sub_image_2d(
        ctx->impl, (enum mygpu_cap)target, level, xoffset, yoffset,
        width, height, (enum mygpu_pixel_format)format,
        (enum mygpu_pixel_type)type, pixels);
}

int groad_generate_mipmap(struct groad_context *ctx,
                          enum groad_cap target)
{
    if (!ctx || !ctx->impl) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_generate_mipmap(ctx->impl, (enum mygpu_cap)target);
}

void groad_vertex3f(struct groad_context *ctx, float x, float y, float z)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_vertex3f(ctx->impl, x, y, z);
}

void groad_end(struct groad_context *ctx)
{
    if (!ctx || !ctx->impl) {
        return;
    }
    mygpu_end(ctx->impl);
}

void groadViewport(struct groad_context *ctx, int x, int y,
                   int width, int height)
{
    groad_viewport(ctx, x, y, width, height);
}

void groadClearColor(struct groad_context *ctx,
                     uint8_t r, uint8_t g, uint8_t b)
{
    groad_clear_color(ctx, r, g, b);
}

void groadClear(struct groad_context *ctx)
{
    groad_clear(ctx);
}

void groadMatrixMode(struct groad_context *ctx,
                     enum groad_matrix_mode mode)
{
    groad_matrix_mode(ctx, mode);
}

void groadLoadIdentity(struct groad_context *ctx)
{
    groad_load_identity(ctx);
}

void groadPushMatrix(struct groad_context *ctx)
{
    groad_push_matrix(ctx);
}

void groadPopMatrix(struct groad_context *ctx)
{
    groad_pop_matrix(ctx);
}

void groadLoadMatrixf(struct groad_context *ctx, const float values[16])
{
    groad_load_matrixf(ctx, values);
}

void groadGetFloatv(const struct groad_context *ctx,
                    enum groad_matrix_name name, float values[16])
{
    groad_get_floatv(ctx, name, values);
}

void groadScalef(struct groad_context *ctx, float x, float y, float z)
{
    groad_scalef(ctx, x, y, z);
}

void groadFrustum(struct groad_context *ctx,
                  double left, double right, double bottom, double top,
                  double near_z, double far_z)
{
    groad_frustum(ctx, left, right, bottom, top, near_z, far_z);
}

void groadOrtho(struct groad_context *ctx,
                double left, double right, double bottom, double top,
                double near_z, double far_z)
{
    groad_ortho(ctx, left, right, bottom, top, near_z, far_z);
}

void groadPerspective(struct groad_context *ctx, float fovy_degrees,
                      float aspect, float near_z, float far_z)
{
    groad_perspective(ctx, fovy_degrees, aspect, near_z, far_z);
}

void groadLookAt(struct groad_context *ctx,
                 float eye_x, float eye_y, float eye_z,
                 float center_x, float center_y, float center_z,
                 float up_x, float up_y, float up_z)
{
    groad_look_at(ctx, eye_x, eye_y, eye_z, center_x, center_y, center_z,
                  up_x, up_y, up_z);
}

void groadTranslatef(struct groad_context *ctx, float x, float y, float z)
{
    groad_translatef(ctx, x, y, z);
}

void groadRotatef(struct groad_context *ctx, float degrees,
                  float x, float y, float z)
{
    groad_rotatef(ctx, degrees, x, y, z);
}

void groadBegin(struct groad_context *ctx, enum groad_primitive prim)
{
    groad_begin(ctx, prim);
}

void groadColor4ub(struct groad_context *ctx,
                   uint8_t r, uint8_t g, uint8_t b, uint8_t a)
{
    groad_color4ub(ctx, r, g, b, a);
}

void groadEnable(struct groad_context *ctx, enum groad_cap cap)
{
    groad_enable(ctx, cap);
}

void groadDisable(struct groad_context *ctx, enum groad_cap cap)
{
    groad_disable(ctx, cap);
}

void groadAlphaFunc(struct groad_context *ctx,
                    enum groad_compare_func func, float reference)
{
    groad_alpha_func(ctx, func, reference);
}

int groadBlendFunc(struct groad_context *ctx,
                   enum groad_blend_factor src,
                   enum groad_blend_factor dst)
{
    return groad_blend_func(ctx, src, dst);
}

void groadDepthFunc(struct groad_context *ctx,
                    enum groad_compare_func func)
{
    groad_depth_func(ctx, func);
}

void groadDepthMask(struct groad_context *ctx, bool enable)
{
    groad_depth_mask(ctx, enable);
}

void groadDepthRange(struct groad_context *ctx,
                     double near_value, double far_value)
{
    groad_depth_range(ctx, near_value, far_value);
}

int groadTexEnvf(struct groad_context *ctx,
                 enum groad_texture_env_target target,
                 enum groad_texture_env_parameter pname,
                 enum groad_texture_env_mode mode)
{
    return groad_tex_envf(ctx, target, pname, mode);
}

void groadTexCoord2f(struct groad_context *ctx, float u, float v)
{
    groad_tex_coord2f(ctx, u, v);
}

int groadGenTextures(struct groad_context *ctx, int count,
                     uint32_t *textures)
{
    return groad_gen_textures(ctx, count, textures);
}

int groadBindTexture(struct groad_context *ctx, enum groad_cap target,
                     uint32_t texture)
{
    return groad_bind_texture(ctx, target, texture);
}

int groadTexParameterf(struct groad_context *ctx, enum groad_cap target,
                       enum groad_texture_parameter pname, float value)
{
    return groad_tex_parameterf(ctx, target, pname, value);
}

int groadPixelStorei(struct groad_context *ctx,
                     enum groad_pixel_store_parameter pname, int value)
{
    return groad_pixel_storei(ctx, pname, value);
}

int groadTexImage2D(struct groad_context *ctx, enum groad_cap target,
                    int level, int internal_format, int width, int height,
                    int border, enum groad_pixel_format format,
                    enum groad_pixel_type type, const void *pixels)
{
    return groad_tex_image_2d(ctx, target, level, internal_format,
                              width, height, border, format, type, pixels);
}

int groadTexImage2DIndexed8(
    struct groad_context *ctx, enum groad_cap target,
    int width, int height, int row_stride, const uint8_t *indices,
    const uint8_t *palette_rgba, int transparent_index)
{
    return groad_tex_image_2d_indexed8(
        ctx, target, width, height, row_stride, indices, palette_rgba,
        transparent_index);
}

int groadTexSubImage2D(struct groad_context *ctx,
                       enum groad_cap target, int level,
                       int xoffset, int yoffset, int width, int height,
                       enum groad_pixel_format format,
                       enum groad_pixel_type type, const void *pixels)
{
    return groad_tex_sub_image_2d(ctx, target, level, xoffset, yoffset,
                                  width, height, format, type, pixels);
}

int groadGenerateMipmap(struct groad_context *ctx,
                        enum groad_cap target)
{
    return groad_generate_mipmap(ctx, target);
}

void groadVertex3f(struct groad_context *ctx, float x, float y, float z)
{
    groad_vertex3f(ctx, x, y, z);
}

void groadEnd(struct groad_context *ctx)
{
    groad_end(ctx);
}

void groad_scene_init(groad_scene *scene)
{
    mygpu_hw_scene_init(scene);
}

void groad_scene_reset(groad_scene *scene)
{
    mygpu_hw_scene_reset(scene);
}

void groad_scene_destroy(groad_scene *scene)
{
    mygpu_hw_scene_destroy(scene);
}

int groad_scene_reserve(groad_scene *scene, uint32_t vertex_capacity,
                        uint32_t triangle_capacity)
{
    return mygpu_hw_scene_reserve(scene, vertex_capacity, triangle_capacity);
}

int groad_begin_scene_capture(struct groad_context *ctx,
                              groad_scene *scene)
{
    if (!ctx || !ctx->impl) {
        return -1;
    }

    return mygpu_pipeline_begin_scene_capture(ctx->impl, scene);
}

int groad_end_scene_capture(struct groad_context *ctx)
{
    if (!ctx || !ctx->impl) {
        return -1;
    }

    return mygpu_pipeline_end_scene_capture(ctx->impl);
}


uint64_t groad_time_now_ns(void)
{
    struct timespec ts;

    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        perror("clock_gettime");
        exit(1);
    }

    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

double groad_time_ns_to_ms(uint64_t ns)
{
    return (double)ns / 1000000.0;
}

static double groad_raster_cycles_to_ms(double cycles, uint32_t clock_hz)
{
    return clock_hz ? cycles * 1000.0 / (double)clock_hz : 0.0;
}

static double groad_counter_hit_rate(uint64_t hits, uint64_t misses)
{
    uint64_t accesses = hits + misses;

    return accesses ? (double)hits * 100.0 / (double)accesses : 0.0;
}

uint64_t groad_time_avg_ns(uint64_t sum, unsigned frames)
{
    return frames ? sum / frames : 0;
}

uint64_t groad_time_sub_nonnegative(uint64_t a, uint64_t b)
{
    return a > b ? a - b : 0;
}

struct groad_fps_result groad_compute_fps(unsigned frames,
                                          uint64_t elapsed_ns)
{
    struct groad_fps_result result;

    result.elapsed_s = (double)elapsed_ns / 1000000000.0;
    result.fps =
        result.elapsed_s > 0.0 ? (double)frames / result.elapsed_s : 0.0;
    return result;
}

void groad_print_fps_line(const char *prefix, const char *mode,
                          unsigned frames, uint64_t elapsed_ns)
{
    struct groad_fps_result result = groad_compute_fps(frames, elapsed_ns);

    printf("%s: mode=%s frames=%u elapsed=%.3f s fps=%.2f\n",
           prefix, mode, frames, result.elapsed_s, result.fps);
    fflush(stdout);
}

void groad_sleep_for_frame(int fps, volatile sig_atomic_t *interrupted)
{
    struct timespec ts;

    if (fps < 1) {
        fps = MYGPU_DEFAULT_FPS;
    }

    ts.tv_sec = 0;
    ts.tv_nsec = 1000000000L / fps;
    while (nanosleep(&ts, &ts) != 0 && errno == EINTR &&
           (!interrupted || !*interrupted)) {
    }
}

static void groad_frame_timing_add_stage(struct groad_frame_timing *frame,
                                         enum groad_frame_stage stage,
                                         uint64_t elapsed_ns)
{
    if (!frame) {
        return;
    }

    switch (stage) {
    case GROAD_FRAME_STAGE_BEGIN:
        frame->begin_ns += elapsed_ns;
        break;
    case GROAD_FRAME_STAGE_BUILD:
        frame->build_ns += elapsed_ns;
        break;
    case GROAD_FRAME_STAGE_SOFTWARE_DRAW:
        frame->software_draw_ns += elapsed_ns;
        break;
    case GROAD_FRAME_STAGE_PROBE:
        frame->probe_ns += elapsed_ns;
        break;
    case GROAD_FRAME_STAGE_DUMP:
        frame->dump_ns += elapsed_ns;
        break;
    case GROAD_FRAME_STAGE_SUBMIT:
        frame->submit_ns += elapsed_ns;
        break;
    case GROAD_FRAME_STAGE_DISPATCH:
        frame->dispatch_ns += elapsed_ns;
        break;
    }
}

static void groad_frame_timing_set_render_read(
    struct groad_frame_timing *frame,
    const struct mygpu_xdma_render_stats *render,
    const struct mygpu_xdma_read_stats *read)
{
    if (!frame) {
        return;
    }

    if (render) {
        frame->render_precheck_ns = render->precheck_ns;
        frame->render_upload_ns = render->upload_ns;
        frame->render_start_ns = render->start_ns;
        frame->render_wait_ns = render->wait_ns;
        frame->render_ns = render->total_ns;
        frame->render_hw_ns = render->hw_ns;
        frame->render_hw_cycles = render->hw_cycles;
        frame->render_hw_valid = render->hw_timing_valid;
        frame->kmd_queue_ns = render->kmd_queue_ns;
        frame->kmd_dependency_ns = render->kmd_dependency_ns;
        frame->kmd_upload_ns = render->kmd_upload_ns;
        frame->kmd_hw_ns = render->kmd_hw_ns;
        frame->kmd_raster_ns = render->kmd_raster_ns;
        frame->kmd_present_ns = render->kmd_present_ns;
        frame->kmd_c2h_ns = render->kmd_c2h_ns;
        frame->kmd_total_ns = render->kmd_total_ns;
        frame->kmd_timing_valid = render->kmd_timing_valid;
        frame->kmd_hw_split_valid = render->kmd_hw_split_valid;
        frame->poll_count = render->poll_count;
        frame->version = render->version;
        frame->status = render->status;
        frame->seq_before = render->seq_before;
        frame->seq_after = render->seq_after;
        frame->raster_clock_hz = render->raster_clock_hz;
        frame->raster_lane_count = render->raster_lane_count;
        frame->phases = render->phases;
        frame->phase_counters_valid = render->phase_counters_valid;
        frame->stream_debug = render->stream_debug;
        frame->stream_debug_valid = render->stream_debug_valid;
        frame->geometry_diagnostics = render->geometry_diagnostics;
        frame->geometry_diagnostics_valid =
            render->geometry_diagnostics_valid;
    }

    if (read) {
        frame->read_open_ns = read->open_ns;
        frame->read_transfer_ns = read->transfer_ns;
        frame->read_close_ns = read->close_ns;
        frame->read_ns = read->total_ns;
        frame->read_bytes = read->bytes;
    }
}

static void groad_stream_counter_totals_add(
    struct groad_stream_counter_totals *sum,
    const struct mygpu_raster_stream_debug *stream)
{
    const uint32_t lane_tiles[4] = {
        stream->lane0_tiles, stream->lane1_tiles,
        stream->lane2_tiles, stream->lane3_tiles,
    };
    const uint32_t lane_done[4] = {
        stream->lane0_done, stream->lane1_done,
        stream->lane2_done, stream->lane3_done,
    };
    const uint32_t lane_busy[4] = {
        stream->lane0_busy_cycles, stream->lane1_busy_cycles,
        stream->lane2_busy_cycles, stream->lane3_busy_cycles,
    };
    const uint32_t lane_wait_tile[4] = {
        stream->lane0_wait_tile_fetch_cycles,
        stream->lane1_wait_tile_fetch_cycles,
        stream->lane2_wait_tile_fetch_cycles,
        stream->lane3_wait_tile_fetch_cycles,
    };
    const uint32_t lane_wait_writeback[4] = {
        stream->lane0_wait_writeback_cycles,
        stream->lane1_wait_writeback_cycles,
        stream->lane2_wait_writeback_cycles,
        stream->lane3_wait_writeback_cycles,
    };
    const uint32_t lane_read_grants[4] = {
        stream->rd_arb_lane0_grants, stream->rd_arb_lane1_grants,
        stream->rd_arb_lane2_grants, stream->rd_arb_lane3_grants,
    };
    const uint32_t lane_write_grants[4] = {
        stream->wr_arb_lane0_grants, stream->wr_arb_lane1_grants,
        stream->wr_arb_lane2_grants, stream->wr_arb_lane3_grants,
    };
    const uint32_t lane_raster[4] = {
        stream->lane0_raster_cycles, stream->lane1_raster_cycles,
        stream->lane2_raster_cycles, stream->lane3_raster_cycles,
    };
    const uint32_t lane_writer[4] = {
        stream->lane0_writer_cycles, stream->lane1_writer_cycles,
        stream->lane2_writer_cycles, stream->lane3_writer_cycles,
    };
    const uint32_t lane_aw_stall[4] = {
        stream->lane0_aw_stall_cycles, stream->lane1_aw_stall_cycles,
        stream->lane2_aw_stall_cycles, stream->lane3_aw_stall_cycles,
    };
    const uint32_t lane_w_stall[4] = {
        stream->lane0_w_stall_cycles, stream->lane1_w_stall_cycles,
        stream->lane2_w_stall_cycles, stream->lane3_w_stall_cycles,
    };
    const uint32_t lane_skipped[4] = {
        stream->lane0_skipped_write_tiles,
        stream->lane1_skipped_write_tiles,
        stream->lane2_skipped_write_tiles,
        stream->lane3_skipped_write_tiles,
    };

    sum->tile_list_write_count += stream->tile_list_write_count;
    sum->small_tile_count += stream->small_tile_count;
    sum->small_tile_entries += stream->small_tile_entries;
    sum->ddr_tile_flush_count += stream->ddr_tile_flush_count;
    sum->ddr_tile_fetch_count += stream->ddr_tile_fetch_count;
    sum->tile_hist_le4 += stream->tile_hist_le4;
    sum->tile_hist_5_8 += stream->tile_hist_5_8;
    sum->tile_hist_9_16 += stream->tile_hist_9_16;
    sum->tile_hist_17_32 += stream->tile_hist_17_32;
    sum->tile_hist_gt32 += stream->tile_hist_gt32;
    sum->nonempty_tile_count += stream->nonempty_tile_count;
    sum->tile_entry_total += stream->tile_entry_total;
    sum->page_write_count += stream->page_write_count;
    sum->page_alloc_count += stream->page_alloc_count;
    sum->page_full_count += stream->page_full_count;
    sum->page_partial_count += stream->page_partial_count;
    for (unsigned lane = 0; lane < 4; ++lane) {
        sum->lane_tiles[lane] += lane_tiles[lane];
        sum->lane_done[lane] += lane_done[lane];
        sum->lane_busy_cycles[lane] += lane_busy[lane];
        sum->lane_wait_tile_cycles[lane] += lane_wait_tile[lane];
        sum->lane_wait_writeback_cycles[lane] +=
            lane_wait_writeback[lane];
        sum->lane_read_grants[lane] += lane_read_grants[lane];
        sum->lane_write_grants[lane] += lane_write_grants[lane];
        sum->lane_raster_cycles[lane] += lane_raster[lane];
        sum->lane_writer_cycles[lane] += lane_writer[lane];
        sum->lane_aw_stall_cycles[lane] += lane_aw_stall[lane];
        sum->lane_w_stall_cycles[lane] += lane_w_stall[lane];
        sum->lane_skipped_write_tiles[lane] += lane_skipped[lane];
    }
    sum->arb_wait_cycles += stream->arb_wait_cycles;
    sum->scheduler_max_outstanding += stream->scheduler_max_outstanding;
    sum->tiles_processed += stream->tiles_processed;
    sum->empty_tiles += stream->empty_tiles;
    sum->nonempty_tiles += stream->nonempty_tiles;
    sum->fb_clear_bursts += stream->fb_clear_bursts;
    sum->fb_clear_beats += stream->fb_clear_beats;
    sum->frontend_prefetch_requests += stream->frontend_prefetch_requests;
    sum->frontend_prefetch_hits += stream->frontend_prefetch_hits;
    sum->frontend_prefetch_misses += stream->frontend_prefetch_misses;
    sum->frontend_prefetch_completions +=
        stream->frontend_prefetch_completions;
    sum->frontend_prefetch_busy_cycles +=
        stream->frontend_prefetch_busy_cycles;
    sum->frontend_prefetch_wait_cycles +=
        stream->frontend_prefetch_wait_cycles;
    sum->frontend_prefetch_ar_stall_cycles +=
        stream->frontend_prefetch_ar_stall_cycles;
    sum->frontend_prefetch_r_stall_cycles +=
        stream->frontend_prefetch_r_stall_cycles;
    sum->frontend_vertex_cache_hits +=
        stream->frontend_vertex_cache_hits;
    sum->frontend_vertex_cache_misses +=
        stream->frontend_vertex_cache_misses;
    sum->texture_cache_hits += stream->texture_cache_hits;
    sum->texture_cache_misses += stream->texture_cache_misses;
    sum->texture_cache_fills += stream->texture_cache_fills;
    sum->texture_cache_flushes += stream->texture_cache_flushes;
    sum->texture_l2_hits += stream->texture_l2_hits;
    sum->texture_l2_misses += stream->texture_l2_misses;
    sum->texture_l2_fills += stream->texture_l2_fills;
    sum->texture_l2_flushes += stream->texture_l2_flushes;
    sum->texture_l2_mem_reads += stream->texture_l2_mem_reads;
    sum->texture_l2_bank_stalls += stream->texture_l2_bank_stalls;
    sum->texture_l2_parallel_cycles +=
        stream->texture_l2_parallel_cycles;
    sum->texture_context_sum_cycles +=
        stream->texture_context_sum_cycles;
    sum->texture_context_active_cycles +=
        stream->texture_context_active_cycles;
    sum->texture_context_parallel_cycles +=
        stream->texture_context_parallel_cycles;
    sum->texture_context_full_cycles +=
        stream->texture_context_full_cycles;
    sum->texture_mshr_allocations += stream->texture_mshr_allocations;
    sum->texture_mshr_coalesces += stream->texture_mshr_coalesces;
    sum->texture_hit_under_miss_cycles +=
        stream->texture_hit_under_miss_cycles;
    sum->setup_cache_hits += stream->setup_cache_hits;
    sum->setup_cache_misses += stream->setup_cache_misses;
    sum->setup_cache_fills += stream->setup_cache_fills;
    sum->setup_cache_coalesced += stream->setup_cache_coalesced;
    sum->perspective_requests += stream->perspective_requests;
    sum->perspective_req_stall_cycles +=
        stream->perspective_req_stall_cycles;
    sum->perspective_rsp_wait_cycles +=
        stream->perspective_rsp_wait_cycles;
    sum->texture_requests += stream->texture_requests;
    sum->texture_req_stall_cycles += stream->texture_req_stall_cycles;
    sum->texture_rsp_wait_cycles += stream->texture_rsp_wait_cycles;
    sum->setup_req_stall_cycles += stream->setup_req_stall_cycles;
    sum->setup_rsp_wait_cycles += stream->setup_rsp_wait_cycles;
    sum->tile_prefetch_current_hits +=
        stream->tile_prefetch_current_hits;
    sum->tile_prefetch_next_hits += stream->tile_prefetch_next_hits;
    sum->tile_prefetch_requests += stream->tile_prefetch_requests;
    sum->tile_prefetch_completions +=
        stream->tile_prefetch_completions;
    sum->tile_prefetch_wait_cycles +=
        stream->tile_prefetch_wait_cycles;
    sum->geometry_total_cycles += stream->geometry_total_cycles;
    sum->geometry_vertex_read_cycles +=
        stream->geometry_vertex_read_cycles;
    sum->geometry_transform_cycles += stream->geometry_transform_cycles;
    sum->geometry_vertex_write_cycles +=
        stream->geometry_vertex_write_cycles;
    sum->geometry_primitive_read_cycles +=
        stream->geometry_primitive_read_cycles;
    sum->geometry_clip_cycles += stream->geometry_clip_cycles;
    sum->geometry_primitive_write_cycles +=
        stream->geometry_primitive_write_cycles;
    sum->geometry_axi_read_wait_cycles +=
        stream->geometry_axi_read_wait_cycles;
    sum->geometry_axi_write_wait_cycles +=
        stream->geometry_axi_write_wait_cycles;
    sum->geometry_vertex_cache_hits +=
        stream->geometry_vertex_cache_hits;
    sum->geometry_vertex_cache_misses +=
        stream->geometry_vertex_cache_misses;
    sum->geometry_axi_read_bursts +=
        stream->geometry_axi_read_bursts;
    sum->geometry_axi_write_bursts +=
        stream->geometry_axi_write_bursts;
    if (stream->texture_l2_max_outstanding >
        sum->texture_l2_max_outstanding_peak) {
        sum->texture_l2_max_outstanding_peak =
            stream->texture_l2_max_outstanding;
    }
    if (stream->texture_context_max_inflight >
        sum->texture_context_max_inflight_peak) {
        sum->texture_context_max_inflight_peak =
            stream->texture_context_max_inflight;
    }
    if (stream->texture_mshr_max_occupancy >
        sum->texture_mshr_max_occupancy_peak) {
        sum->texture_mshr_max_occupancy_peak =
            stream->texture_mshr_max_occupancy;
    }
}

void groad_frame_timing_accumulate(
    struct groad_frame_timing_totals *totals,
    const struct groad_frame_timing *frame)
{
    struct groad_frame_timing *sum;

    if (!totals || !frame) {
        return;
    }
    sum = &totals->sum;

    sum->begin_ns += frame->begin_ns;
    sum->build_ns += frame->build_ns;
    sum->software_draw_ns += frame->software_draw_ns;
    sum->render_precheck_ns += frame->render_precheck_ns;
    sum->render_upload_ns += frame->render_upload_ns;
    sum->render_start_ns += frame->render_start_ns;
    sum->render_wait_ns += frame->render_wait_ns;
    sum->render_ns += frame->render_ns;
    if (frame->render_hw_valid) {
        sum->render_hw_ns += frame->render_hw_ns;
        sum->render_hw_cycles += frame->render_hw_cycles;
        ++totals->hw_frames;
    }
    if (frame->kmd_timing_valid) {
        sum->kmd_queue_ns += frame->kmd_queue_ns;
        sum->kmd_dependency_ns += frame->kmd_dependency_ns;
        sum->kmd_upload_ns += frame->kmd_upload_ns;
        sum->kmd_hw_ns += frame->kmd_hw_ns;
        sum->kmd_c2h_ns += frame->kmd_c2h_ns;
        sum->kmd_total_ns += frame->kmd_total_ns;
        ++totals->kmd_frames;
    }
    if (frame->kmd_hw_split_valid) {
        sum->kmd_raster_ns += frame->kmd_raster_ns;
        sum->kmd_present_ns += frame->kmd_present_ns;
        ++totals->kmd_split_frames;
    }
    sum->read_open_ns += frame->read_open_ns;
    sum->read_transfer_ns += frame->read_transfer_ns;
    sum->read_close_ns += frame->read_close_ns;
    sum->read_ns += frame->read_ns;
    sum->probe_ns += frame->probe_ns;
    sum->dump_ns += frame->dump_ns;
    sum->submit_ns += frame->submit_ns;
    sum->dispatch_ns += frame->dispatch_ns;
    sum->total_ns += frame->total_ns;
    sum->read_bytes += frame->read_bytes;
    sum->vertex_count += frame->vertex_count;
    sum->triangle_count += frame->triangle_count;
    sum->poll_count += frame->poll_count;
    if (frame->raster_clock_hz)
        totals->raster_clock_hz = frame->raster_clock_hz;
    if (frame->raster_lane_count)
        totals->raster_lane_count = frame->raster_lane_count;

    if (frame->phase_counters_valid) {
        totals->phase_sum.command_fetch_cycles +=
            frame->phases.command_fetch_cycles;
        totals->phase_sum.vertex_fetch_cycles +=
            frame->phases.vertex_fetch_cycles;
        totals->phase_sum.primitive_fetch_cycles +=
            frame->phases.primitive_fetch_cycles;
        totals->phase_sum.input_fetch_cycles +=
            frame->phases.input_fetch_cycles;
        totals->phase_sum.setup_cycles += frame->phases.setup_cycles;
        totals->phase_sum.bin_cycles += frame->phases.bin_cycles;
        totals->phase_sum.clear_cycles += frame->phases.clear_cycles;
        totals->phase_sum.tile_fetch_cycles +=
            frame->phases.tile_fetch_cycles;
        totals->phase_sum.raster_cycles += frame->phases.raster_cycles;
        totals->phase_sum.write_cycles += frame->phases.write_cycles;
        totals->phase_sum.axi_read_stall_cycles +=
            frame->phases.axi_read_stall_cycles;
        totals->phase_sum.axi_write_stall_cycles +=
            frame->phases.axi_write_stall_cycles;
        totals->phase_sum.renderer_mode += frame->phases.renderer_mode;
        ++totals->phase_frames;
    }

    if (frame->stream_debug_valid) {
        groad_stream_counter_totals_add(&totals->stream_sum,
                                        &frame->stream_debug);
        ++totals->stream_frames;
    }

    if (frame->geometry_diagnostics_valid) {
        const struct mygpu_raster_geometry_diagnostics *geometry =
            &frame->geometry_diagnostics;

        totals->geometry_sum.clip_coord_saturations +=
            geometry->clip_coord_saturations;
        totals->geometry_sum.uv_saturations += geometry->uv_saturations;
        totals->geometry_sum.clip_distance_overflows +=
            geometry->clip_distance_overflows;
        totals->geometry_sum.clip_attribute_overflows +=
            geometry->clip_attribute_overflows;
        totals->geometry_sum.clip_intersections +=
            geometry->clip_intersections;
        totals->geometry_sum.clipped_primitives +=
            geometry->clipped_primitives;
        totals->geometry_sum.varying_saturations +=
            geometry->varying_saturations;
        ++totals->geometry_frames;
    }

    if (totals->frames == 0 || frame->total_ns < totals->min_total_ns) {
        totals->min_total_ns = frame->total_ns;
    }
    if (frame->total_ns > totals->max_total_ns) {
        totals->max_total_ns = frame->total_ns;
    }
    ++totals->frames;
}

void groad_frame_timing_print(unsigned frame_index, const char *mode,
                              const struct groad_frame_timing *frame)
{
    uint64_t host_gap_ns;

    if (!frame) {
        return;
    }

    host_gap_ns = frame->render_hw_valid ?
        groad_time_sub_nonnegative(frame->render_wait_ns,
                                   frame->render_hw_ns) : 0;

    printf("FRAME %06u mode=%s total=%.3f ms begin=%.3f build=%.3f sw_draw=%.3f render=%.3f{pre=%.3f upload=%.3f start=%.3f wait=%.3f hw=%.3f host_gap=%.3f polls=%u} read=%.3f{open=%.3f xfer=%.3f close=%.3f bytes=%zu} probe=%.3f dump=%.3f submit=%.3f dispatch=%.3f tris=%u version=0x%08x seq=%u->%u status=0x%08x hw_cycles=%llu hw_valid=%u kmd=%.3f{queue=%.3f dependency=%.3f upload=%.3f hw=%.3f raster=%.3f present=%.3f c2h=%.3f valid=%u split=%u}\n",
           frame_index, mode ? mode : "unknown",
           groad_time_ns_to_ms(frame->total_ns),
           groad_time_ns_to_ms(frame->begin_ns),
           groad_time_ns_to_ms(frame->build_ns),
           groad_time_ns_to_ms(frame->software_draw_ns),
           groad_time_ns_to_ms(frame->render_ns),
           groad_time_ns_to_ms(frame->render_precheck_ns),
           groad_time_ns_to_ms(frame->render_upload_ns),
           groad_time_ns_to_ms(frame->render_start_ns),
           groad_time_ns_to_ms(frame->render_wait_ns),
           groad_time_ns_to_ms(frame->render_hw_ns),
           groad_time_ns_to_ms(host_gap_ns),
           frame->poll_count,
           groad_time_ns_to_ms(frame->read_ns),
           groad_time_ns_to_ms(frame->read_open_ns),
           groad_time_ns_to_ms(frame->read_transfer_ns),
           groad_time_ns_to_ms(frame->read_close_ns),
           frame->read_bytes,
           groad_time_ns_to_ms(frame->probe_ns),
           groad_time_ns_to_ms(frame->dump_ns),
           groad_time_ns_to_ms(frame->submit_ns),
           groad_time_ns_to_ms(frame->dispatch_ns),
           frame->triangle_count,
           frame->version,
           frame->seq_before,
           frame->seq_after,
           frame->status,
           (unsigned long long)frame->render_hw_cycles,
           frame->render_hw_valid ? 1u : 0u,
           groad_time_ns_to_ms(frame->kmd_total_ns),
           groad_time_ns_to_ms(frame->kmd_queue_ns),
           groad_time_ns_to_ms(frame->kmd_dependency_ns),
           groad_time_ns_to_ms(frame->kmd_upload_ns),
           groad_time_ns_to_ms(frame->kmd_hw_ns),
           groad_time_ns_to_ms(frame->kmd_raster_ns),
           groad_time_ns_to_ms(frame->kmd_present_ns),
           groad_time_ns_to_ms(frame->kmd_c2h_ns),
           frame->kmd_timing_valid ? 1u : 0u,
           frame->kmd_hw_split_valid ? 1u : 0u);
    if (frame->geometry_diagnostics_valid) {
        const struct mygpu_raster_geometry_diagnostics *geometry =
            &frame->geometry_diagnostics;

        printf("GEOMETRY frame=%06u clip_coord_sat=%u uv_sat=%u clip_distance_overflow=%u clip_attribute_overflow=%u clip_intersections=%u clipped_primitives=%u varying_sat=%u\n",
               frame_index,
               geometry->clip_coord_saturations,
               geometry->uv_saturations,
               geometry->clip_distance_overflows,
               geometry->clip_attribute_overflows,
               geometry->clip_intersections,
               geometry->clipped_primitives,
               geometry->varying_saturations);
    }
    fflush(stdout);
}

void groad_frame_timing_print_brief(const char *prefix, unsigned frame_index,
                                    const struct groad_frame_timing *frame)
{
    if (!frame) {
        return;
    }

    printf("%s frame %u: total=%.3f ms build=%.3f ms render=%.3f ms hw=%.3f ms read=%.3f ms vertices=%u triangles=%u\n",
           prefix ? prefix : "FRAME", frame_index,
           groad_time_ns_to_ms(frame->total_ns),
           groad_time_ns_to_ms(frame->build_ns),
           groad_time_ns_to_ms(frame->render_ns),
           groad_time_ns_to_ms(frame->render_hw_valid ?
                               frame->render_hw_ns : 0),
           groad_time_ns_to_ms(frame->read_ns),
           frame->vertex_count,
           frame->triangle_count);
    fflush(stdout);
}

void groad_frame_timing_print_summary(
    const char *mode,
    const struct groad_frame_timing_totals *totals)
{
    const struct groad_frame_timing *sum;
    unsigned frames;
    uint64_t avg_wait_ns;
    uint64_t avg_hw_ns;
    uint64_t avg_host_gap_ns;
    double avg_hw_cycles;
    uint32_t raster_clock_hz;

    if (!totals || !totals->frames) {
        return;
    }

    sum = &totals->sum;
    frames = totals->frames;
    avg_wait_ns = groad_time_avg_ns(sum->render_wait_ns, frames);
    avg_hw_ns = totals->hw_frames ?
        groad_time_avg_ns(sum->render_hw_ns, totals->hw_frames) : 0;
    avg_host_gap_ns = totals->hw_frames ?
        groad_time_sub_nonnegative(avg_wait_ns, avg_hw_ns) : 0;
    avg_hw_cycles = totals->hw_frames ?
        (double)sum->render_hw_cycles / (double)totals->hw_frames : 0.0;
    raster_clock_hz = totals->raster_clock_hz ?
        totals->raster_clock_hz : 125000000u;

    printf("UMD timing average: mode=%s frames=%u total=%.3f ms min=%.3f max=%.3f begin=%.3f build=%.3f sw_draw=%.3f render=%.3f{pre=%.3f upload=%.3f start=%.3f wait=%.3f hw=%.3f host_gap=%.3f polls=%.2f hw_cycles=%.0f hw_frames=%u} read=%.3f{open=%.3f xfer=%.3f close=%.3f bytes=%.0f} probe=%.3f dump=%.3f submit=%.3f dispatch=%.3f vertices=%.2f tris=%.2f\n",
           mode ? mode : "unknown", frames,
           groad_time_ns_to_ms(groad_time_avg_ns(sum->total_ns, frames)),
           groad_time_ns_to_ms(totals->min_total_ns),
           groad_time_ns_to_ms(totals->max_total_ns),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->begin_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->build_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->software_draw_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->render_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->render_precheck_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->render_upload_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->render_start_ns, frames)),
           groad_time_ns_to_ms(avg_wait_ns),
           groad_time_ns_to_ms(avg_hw_ns),
           groad_time_ns_to_ms(avg_host_gap_ns),
           (double)sum->poll_count / (double)frames,
           avg_hw_cycles,
           totals->hw_frames,
           groad_time_ns_to_ms(groad_time_avg_ns(sum->read_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->read_open_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->read_transfer_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->read_close_ns, frames)),
           (double)sum->read_bytes / (double)frames,
           groad_time_ns_to_ms(groad_time_avg_ns(sum->probe_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->dump_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->submit_ns, frames)),
           groad_time_ns_to_ms(groad_time_avg_ns(sum->dispatch_ns, frames)),
           (double)sum->vertex_count / (double)frames,
           (double)sum->triangle_count / (double)frames);

    if (totals->kmd_frames) {
        unsigned kmd_frames = totals->kmd_frames;
        uint64_t accounted_ns = sum->kmd_queue_ns +
            sum->kmd_dependency_ns +
            sum->kmd_upload_ns + sum->kmd_hw_ns + sum->kmd_c2h_ns;
        uint64_t other_ns = groad_time_sub_nonnegative(
            sum->kmd_total_ns, accounted_ns);
        uint64_t avg_raster_ns = totals->kmd_split_frames ?
            groad_time_avg_ns(sum->kmd_raster_ns,
                              totals->kmd_split_frames) : 0;
        uint64_t avg_present_ns = totals->kmd_split_frames ?
            groad_time_avg_ns(sum->kmd_present_ns,
                              totals->kmd_split_frames) : 0;

        printf("KMD timing average: mode=%s frames=%u total=%.3f ms queue=%.3f ms dependency=%.3f ms upload=%.3f ms hw=%.3f ms raster=%.3f ms present=%.3f ms c2h=%.3f ms other=%.3f ms polls=%.2f split_frames=%u\n",
               mode ? mode : "unknown", kmd_frames,
               groad_time_ns_to_ms(groad_time_avg_ns(
                   sum->kmd_total_ns, kmd_frames)),
               groad_time_ns_to_ms(groad_time_avg_ns(
                   sum->kmd_queue_ns, kmd_frames)),
               groad_time_ns_to_ms(groad_time_avg_ns(
                   sum->kmd_dependency_ns, kmd_frames)),
               groad_time_ns_to_ms(groad_time_avg_ns(
                   sum->kmd_upload_ns, kmd_frames)),
               groad_time_ns_to_ms(groad_time_avg_ns(
                   sum->kmd_hw_ns, kmd_frames)),
               groad_time_ns_to_ms(avg_raster_ns),
               groad_time_ns_to_ms(avg_present_ns),
               groad_time_ns_to_ms(groad_time_avg_ns(
                   sum->kmd_c2h_ns, kmd_frames)),
               groad_time_ns_to_ms(groad_time_avg_ns(
                   other_ns, kmd_frames)),
               (double)sum->poll_count / (double)kmd_frames,
               totals->kmd_split_frames);
    }

    if (totals->kmd_frames && !totals->phase_frames) {
        printf("HW counters: mode=%s unavailable in this raster build; raster_clock_hz=%u and KMD wall-clock timings remain valid.\n",
               mode ? mode : "unknown", raster_clock_hz);
    }

    if (totals->phase_frames) {
        const struct groad_phase_counter_totals *phase =
            &totals->phase_sum;
        double phase_frames = (double)totals->phase_frames;
        double cmd = (double)phase->command_fetch_cycles / phase_frames;
        double vfetch = (double)phase->vertex_fetch_cycles / phase_frames;
        double pfetch =
            (double)phase->primitive_fetch_cycles / phase_frames;
        double input = (double)phase->input_fetch_cycles / phase_frames;
        double setup = (double)phase->setup_cycles / phase_frames;
        double bin = (double)phase->bin_cycles / phase_frames;
        double clear = (double)phase->clear_cycles / phase_frames;
        double tile_fetch =
            (double)phase->tile_fetch_cycles / phase_frames;
        double raster = (double)phase->raster_cycles / phase_frames;
        double write = (double)phase->write_cycles / phase_frames;
        double rd_stall =
            (double)phase->axi_read_stall_cycles / phase_frames;
        double wr_stall =
            (double)phase->axi_write_stall_cycles / phase_frames;
        double renderer =
            (double)phase->renderer_mode / phase_frames;

        printf("HW phase active average: mode=%s frames=%u clock_hz=%u renderer=%.2f cycles{cmd=%.0f vfetch=%.0f pfetch=%.0f input=%.0f setup=%.0f bin=%.0f clear=%.0f tile_fetch=%.0f raster=%.0f write=%.0f rd_stall=%.0f wr_stall=%.0f} ms{cmd=%.3f input=%.3f setup=%.3f bin=%.3f clear=%.3f tile_fetch=%.3f raster=%.3f write=%.3f rd_stall=%.3f wr_stall=%.3f}\n",
               mode ? mode : "unknown", totals->phase_frames,
               raster_clock_hz, renderer,
               cmd, vfetch, pfetch, input, setup, bin, clear,
               tile_fetch, raster, write, rd_stall, wr_stall,
               groad_raster_cycles_to_ms(cmd, raster_clock_hz),
               groad_raster_cycles_to_ms(input, raster_clock_hz),
               groad_raster_cycles_to_ms(setup, raster_clock_hz),
               groad_raster_cycles_to_ms(bin, raster_clock_hz),
               groad_raster_cycles_to_ms(clear, raster_clock_hz),
               groad_raster_cycles_to_ms(tile_fetch, raster_clock_hz),
               groad_raster_cycles_to_ms(raster, raster_clock_hz),
               groad_raster_cycles_to_ms(write, raster_clock_hz),
               groad_raster_cycles_to_ms(rd_stall, raster_clock_hz),
               groad_raster_cycles_to_ms(wr_stall, raster_clock_hz));
    }
    if (totals->stream_frames) {
        const struct groad_stream_counter_totals *stream =
            &totals->stream_sum;
        double stream_frames = (double)totals->stream_frames;
        double entries_per_nonempty = stream->nonempty_tile_count ?
            (double)stream->tile_entry_total /
                (double)stream->nonempty_tile_count : 0.0;
        unsigned lane_count = totals->raster_lane_count;

        if (lane_count > 4) {
            lane_count = 4;
        }
        printf("HW tile average: mode=%s frames=%u lanes=%u tiles{processed=%.2f nonempty=%.2f empty=%.2f listed=%.2f entries=%.2f entries_per_nonempty=%.2f hist_le4=%.2f hist_5_8=%.2f hist_9_16=%.2f hist_17_32=%.2f hist_gt32=%.2f} lists{writes=%.2f small_tiles=%.2f small_entries=%.2f ddr_flush=%.2f ddr_fetch=%.2f page_write=%.2f page_alloc=%.2f page_full=%.2f page_partial=%.2f} clear{bursts=%.2f beats=%.2f}\n",
               mode ? mode : "unknown", totals->stream_frames, lane_count,
               (double)stream->tiles_processed / stream_frames,
               (double)stream->nonempty_tiles / stream_frames,
               (double)stream->empty_tiles / stream_frames,
               (double)stream->nonempty_tile_count / stream_frames,
               (double)stream->tile_entry_total / stream_frames,
               entries_per_nonempty,
               (double)stream->tile_hist_le4 / stream_frames,
               (double)stream->tile_hist_5_8 / stream_frames,
               (double)stream->tile_hist_9_16 / stream_frames,
               (double)stream->tile_hist_17_32 / stream_frames,
               (double)stream->tile_hist_gt32 / stream_frames,
               (double)stream->tile_list_write_count / stream_frames,
               (double)stream->small_tile_count / stream_frames,
               (double)stream->small_tile_entries / stream_frames,
               (double)stream->ddr_tile_flush_count / stream_frames,
               (double)stream->ddr_tile_fetch_count / stream_frames,
               (double)stream->page_write_count / stream_frames,
               (double)stream->page_alloc_count / stream_frames,
               (double)stream->page_full_count / stream_frames,
               (double)stream->page_partial_count / stream_frames,
               (double)stream->fb_clear_bursts / stream_frames,
               (double)stream->fb_clear_beats / stream_frames);
        printf("HW scheduler average: mode=%s frames=%u arb_wait=%.0f cycles/%.3f ms max_outstanding=%.2f\n",
               mode ? mode : "unknown", totals->stream_frames,
               (double)stream->arb_wait_cycles / stream_frames,
               groad_raster_cycles_to_ms(
                   (double)stream->arb_wait_cycles / stream_frames,
                   raster_clock_hz),
               (double)stream->scheduler_max_outstanding / stream_frames);
        for (unsigned lane = 0; lane < lane_count; ++lane) {
            printf("HW lane%u average: tiles=%.2f done=%.2f busy=%.3f ms raster=%.3f ms writer=%.3f ms wait_tile=%.3f ms wait_writeback=%.3f ms aw_stall=%.3f ms w_stall=%.3f ms read_grants=%.2f write_grants=%.2f skipped_write_tiles=%.2f\n",
                   lane,
                   (double)stream->lane_tiles[lane] / stream_frames,
                   (double)stream->lane_done[lane] / stream_frames,
                   groad_raster_cycles_to_ms(
                       (double)stream->lane_busy_cycles[lane] /
                           stream_frames,
                       raster_clock_hz),
                   groad_raster_cycles_to_ms(
                       (double)stream->lane_raster_cycles[lane] /
                           stream_frames,
                       raster_clock_hz),
                   groad_raster_cycles_to_ms(
                       (double)stream->lane_writer_cycles[lane] /
                           stream_frames,
                       raster_clock_hz),
                   groad_raster_cycles_to_ms(
                       (double)stream->lane_wait_tile_cycles[lane] /
                           stream_frames,
                       raster_clock_hz),
                   groad_raster_cycles_to_ms(
                       (double)stream->lane_wait_writeback_cycles[lane] /
                           stream_frames,
                       raster_clock_hz),
                   groad_raster_cycles_to_ms(
                       (double)stream->lane_aw_stall_cycles[lane] /
                           stream_frames,
                       raster_clock_hz),
                   groad_raster_cycles_to_ms(
                       (double)stream->lane_w_stall_cycles[lane] /
                           stream_frames,
                       raster_clock_hz),
                   (double)stream->lane_read_grants[lane] / stream_frames,
                   (double)stream->lane_write_grants[lane] / stream_frames,
                   (double)stream->lane_skipped_write_tiles[lane] /
                       stream_frames);
        }
        printf("HW frontend average: mode=%s frames=%u prefetch{requests=%.2f hits=%.2f misses=%.2f hit_rate=%.2f%% completions=%.2f busy=%.3f ms wait=%.3f ms ar_stall=%.3f ms r_stall=%.3f ms} vertex_cache{hits=%.2f misses=%.2f hit_rate=%.2f%%}\n",
               mode ? mode : "unknown", totals->stream_frames,
               (double)stream->frontend_prefetch_requests / stream_frames,
               (double)stream->frontend_prefetch_hits / stream_frames,
               (double)stream->frontend_prefetch_misses / stream_frames,
               groad_counter_hit_rate(stream->frontend_prefetch_hits,
                                      stream->frontend_prefetch_misses),
               (double)stream->frontend_prefetch_completions /
                   stream_frames,
               groad_raster_cycles_to_ms(
                   (double)stream->frontend_prefetch_busy_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->frontend_prefetch_wait_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->frontend_prefetch_ar_stall_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->frontend_prefetch_r_stall_cycles /
                       stream_frames,
                   raster_clock_hz),
               (double)stream->frontend_vertex_cache_hits / stream_frames,
               (double)stream->frontend_vertex_cache_misses /
                   stream_frames,
               groad_counter_hit_rate(stream->frontend_vertex_cache_hits,
                                      stream->frontend_vertex_cache_misses));
        printf("HW geometry average: mode=%s frames=%u total=%.3f ms vertex{read=%.3f transform=%.3f write=%.3f} primitive{read=%.3f clip=%.3f write=%.3f} axi{read_wait=%.3f ms write_wait=%.3f ms read_bursts=%.2f write_bursts=%.2f} cache{hits=%.2f misses=%.2f hit_rate=%.2f%%}\n",
               mode ? mode : "unknown", totals->stream_frames,
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_total_cycles / stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_vertex_read_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_transform_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_vertex_write_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_primitive_read_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_clip_cycles / stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_primitive_write_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_axi_read_wait_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->geometry_axi_write_wait_cycles /
                       stream_frames,
                   raster_clock_hz),
               (double)stream->geometry_axi_read_bursts / stream_frames,
               (double)stream->geometry_axi_write_bursts / stream_frames,
               (double)stream->geometry_vertex_cache_hits / stream_frames,
               (double)stream->geometry_vertex_cache_misses /
                   stream_frames,
               groad_counter_hit_rate(stream->geometry_vertex_cache_hits,
                                      stream->geometry_vertex_cache_misses));
        printf("HW tile prefetch average: mode=%s frames=%u resident_entry_hits=%.2f next_page_hits=%.2f requests=%.2f completions=%.2f next_hits_per_request=%.2f%% wait_lane_cycles=%.0f wait_lane_ms=%.3f\n",
               mode ? mode : "unknown", totals->stream_frames,
               (double)stream->tile_prefetch_current_hits / stream_frames,
               (double)stream->tile_prefetch_next_hits / stream_frames,
               (double)stream->tile_prefetch_requests / stream_frames,
               (double)stream->tile_prefetch_completions / stream_frames,
               stream->tile_prefetch_requests ?
                   100.0 * (double)stream->tile_prefetch_next_hits /
                       (double)stream->tile_prefetch_requests : 0.0,
               (double)stream->tile_prefetch_wait_cycles / stream_frames,
               groad_raster_cycles_to_ms(
                   (double)stream->tile_prefetch_wait_cycles /
                       stream_frames,
                   raster_clock_hz));
        printf("HW texture average: mode=%s frames=%u l1{hits=%.2f misses=%.2f hit_rate=%.2f%% fills=%.2f flushes=%.2f} l2{hits=%.2f misses=%.2f hit_rate=%.2f%% fills=%.2f flushes=%.2f mem_reads=%.2f bank_stalls=%.2f lifetime_max_outstanding=%u parallel=%.3f ms}\n",
               mode ? mode : "unknown", totals->stream_frames,
               (double)stream->texture_cache_hits / stream_frames,
               (double)stream->texture_cache_misses / stream_frames,
               groad_counter_hit_rate(stream->texture_cache_hits,
                                      stream->texture_cache_misses),
               (double)stream->texture_cache_fills / stream_frames,
               (double)stream->texture_cache_flushes / stream_frames,
               (double)stream->texture_l2_hits / stream_frames,
               (double)stream->texture_l2_misses / stream_frames,
               groad_counter_hit_rate(stream->texture_l2_hits,
                                      stream->texture_l2_misses),
               (double)stream->texture_l2_fills / stream_frames,
               (double)stream->texture_l2_flushes / stream_frames,
               (double)stream->texture_l2_mem_reads / stream_frames,
               (double)stream->texture_l2_bank_stalls / stream_frames,
               stream->texture_l2_max_outstanding_peak,
               groad_raster_cycles_to_ms(
                   (double)stream->texture_l2_parallel_cycles /
                       stream_frames,
                   raster_clock_hz));
        printf("HW TMU context average: mode=%s frames=%u slots_per_lane=4 contexts_per_active_lane=%.2f active_lane=%.3f ms parallel=%.2f%% full=%.2f%% peak_per_lane=%u\n",
               mode ? mode : "unknown", totals->stream_frames,
               stream->texture_context_active_cycles ?
                   (double)stream->texture_context_sum_cycles /
                       (double)stream->texture_context_active_cycles : 0.0,
               groad_raster_cycles_to_ms(
                   (double)stream->texture_context_active_cycles /
                       stream_frames,
                   raster_clock_hz),
               stream->texture_context_active_cycles ?
                   100.0 *
                       (double)stream->texture_context_parallel_cycles /
                       (double)stream->texture_context_active_cycles : 0.0,
               stream->texture_context_active_cycles ?
                   100.0 * (double)stream->texture_context_full_cycles /
                       (double)stream->texture_context_active_cycles : 0.0,
               stream->texture_context_max_inflight_peak);
        printf("HW TMU MSHR average: mode=%s frames=%u allocations=%.2f coalesced=%.2f hit_under_miss=%.3f ms peak_per_lane=%u\n",
               mode ? mode : "unknown", totals->stream_frames,
               (double)stream->texture_mshr_allocations / stream_frames,
               (double)stream->texture_mshr_coalesces / stream_frames,
               groad_raster_cycles_to_ms(
                   (double)stream->texture_hit_under_miss_cycles /
                       stream_frames,
                   raster_clock_hz),
               stream->texture_mshr_max_occupancy_peak);
        printf("HW setup cache average: mode=%s frames=%u hits=%.2f misses=%.2f hit_rate=%.2f%% fills=%.2f coalesced=%.2f\n",
               mode ? mode : "unknown", totals->stream_frames,
               (double)stream->setup_cache_hits / stream_frames,
               (double)stream->setup_cache_misses / stream_frames,
               groad_counter_hit_rate(stream->setup_cache_hits,
                                      stream->setup_cache_misses),
               (double)stream->setup_cache_fills / stream_frames,
               (double)stream->setup_cache_coalesced / stream_frames);
        printf("HW pipeline stalls average: mode=%s frames=%u perspective{requests=%.2f req_stall=%.3f ms rsp_wait=%.3f ms} texture{requests=%.2f req_stall=%.3f ms rsp_wait=%.3f ms} setup{req_stall=%.3f ms rsp_wait=%.3f ms}\n",
               mode ? mode : "unknown", totals->stream_frames,
               (double)stream->perspective_requests / stream_frames,
               groad_raster_cycles_to_ms(
                   (double)stream->perspective_req_stall_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->perspective_rsp_wait_cycles /
                       stream_frames,
                   raster_clock_hz),
               (double)stream->texture_requests / stream_frames,
               groad_raster_cycles_to_ms(
                   (double)stream->texture_req_stall_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->texture_rsp_wait_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->setup_req_stall_cycles /
                       stream_frames,
                   raster_clock_hz),
               groad_raster_cycles_to_ms(
                   (double)stream->setup_rsp_wait_cycles /
                       stream_frames,
                   raster_clock_hz));
    }
    if (totals->geometry_frames) {
        const struct groad_geometry_diagnostic_totals *geometry =
            &totals->geometry_sum;
        double geometry_frames = (double)totals->geometry_frames;

        printf("HW geometry diagnostics: mode=%s frames=%u total{clip_coord_sat=%llu uv_sat=%llu clip_distance_overflow=%llu clip_attribute_overflow=%llu clip_intersections=%llu clipped_primitives=%llu varying_sat=%llu} average{clip_coord_sat=%.2f uv_sat=%.2f clip_distance_overflow=%.2f clip_attribute_overflow=%.2f clip_intersections=%.2f clipped_primitives=%.2f varying_sat=%.2f}\n",
               mode ? mode : "unknown", totals->geometry_frames,
               (unsigned long long)geometry->clip_coord_saturations,
               (unsigned long long)geometry->uv_saturations,
               (unsigned long long)geometry->clip_distance_overflows,
               (unsigned long long)geometry->clip_attribute_overflows,
               (unsigned long long)geometry->clip_intersections,
               (unsigned long long)geometry->clipped_primitives,
               (unsigned long long)geometry->varying_saturations,
               (double)geometry->clip_coord_saturations / geometry_frames,
               (double)geometry->uv_saturations / geometry_frames,
               (double)geometry->clip_distance_overflows / geometry_frames,
               (double)geometry->clip_attribute_overflows / geometry_frames,
               (double)geometry->clip_intersections / geometry_frames,
               (double)geometry->clipped_primitives / geometry_frames,
               (double)geometry->varying_saturations / geometry_frames);
    }
    fflush(stdout);
}

static struct groad_run_profiler *groad_run_profiler_create(
    const char *mode, bool collect, bool print_frames)
{
    struct groad_run_profiler *profiler = calloc(1, sizeof(*profiler));

    if (!profiler) {
        return NULL;
    }
    profiler->mode = mode ? mode : "unknown";
    profiler->collect = collect || print_frames;
    profiler->print_frames = print_frames;
    return profiler;
}

static void groad_run_profiler_destroy(struct groad_run_profiler *profiler)
{
    if (!profiler) {
        return;
    }
    free(profiler);
}

static void groad_run_profiler_reset(struct groad_run_profiler *profiler)
{
    if (!profiler) {
        return;
    }
    memset(&profiler->totals, 0, sizeof(profiler->totals));
}


static void groad_run_profiler_print_summary(
    const struct groad_run_profiler *profiler)
{
    if (!profiler || !profiler->collect) {
        return;
    }
    groad_frame_timing_print_summary(profiler->mode, &profiler->totals);
}

static struct groad_frame_profile *groad_frame_profile_create(void)
{
    return calloc(1, sizeof(struct groad_frame_profile));
}

static void groad_frame_profile_destroy(struct groad_frame_profile *profile)
{
    free(profile);
}

static void groad_frame_profile_begin(struct groad_frame_profile *profile)
{
    uint64_t now_ns;

    if (!profile) {
        return;
    }
    memset(profile, 0, sizeof(*profile));
    now_ns = groad_time_now_ns();
    profile->frame_start_ns = now_ns;
    profile->stage_start_ns = now_ns;
}

static void groad_frame_profile_begin_stage(struct groad_frame_profile *profile)
{
    if (!profile) {
        return;
    }
    profile->stage_start_ns = groad_time_now_ns();
}

static void groad_frame_profile_end_stage(
    struct groad_frame_profile *profile, enum groad_frame_stage stage)
{
    if (!profile) {
        return;
    }
    groad_frame_timing_add_stage(
        &profile->timing, stage,
        groad_time_sub_nonnegative(groad_time_now_ns(),
                                   profile->stage_start_ns));
}

static void groad_frame_profile_set_scene_counts(
    struct groad_frame_profile *profile, uint32_t vertex_count,
    uint32_t triangle_count)
{
    if (!profile) {
        return;
    }
    profile->timing.vertex_count = vertex_count;
    profile->timing.triangle_count = triangle_count;
}

static void groad_frame_profile_set_render_read(
    struct groad_frame_profile *profile,
    const struct mygpu_xdma_render_stats *render,
    const struct mygpu_xdma_read_stats *read)
{
    if (!profile) {
        return;
    }
    groad_frame_timing_set_render_read(&profile->timing, render, read);
}

static struct mygpu_drm_target *groad_device_target_from_framebuffer(
    struct groad_device *device, const struct groad_framebuffer *fb)
{
    if (!device || !fb || !fb->handle) {
        return NULL;
    }
    if (device->offscreen_target_ready &&
        fb->handle == &device->offscreen_target) {
        return &device->offscreen_target;
    }
    for (unsigned i = 0; i < MYGPU_FRAMEBUFFER_COUNT; ++i) {
        if (fb->handle == &device->targets[i]) {
            return &device->targets[i];
        }
    }
    return NULL;
}

static int groad_frame_profile_render_scene_to_framebuffer(
    struct groad_frame_profile *profile, struct groad_device *device,
    const groad_scene *scene, const struct groad_framebuffer *fb,
    struct groad_run *run)
{
    struct mygpu_drm_target *target;
    struct mygpu_drm_job_stats kmd = {0};
    struct mygpu_xdma_render_stats render = {0};
    struct mygpu_xdma_read_stats read = {0};
    uint64_t total_start_ns = profile ? groad_time_now_ns() : 0;
    uint64_t submit_ns = 0;
    uint64_t wait_ns = 0;
    const char *trace_path = run ? run->debug.geometry_trace_path : NULL;
    bool capture_geometry = trace_path && trace_path[0] != '\0' &&
        !run->geometry_trace_written;
    const char *descriptor_path = run ? run->debug.descriptor_trace_path : NULL;
    bool capture_descriptors = descriptor_path && descriptor_path[0] != '\0' &&
        !run->geometry_trace_written;
    const struct mygpu_fragment_probe_request *fragment_probe =
        run && run->debug.fragment_probe.enabled ?
            &run->debug.fragment_probe : NULL;
    bool collect_job_stats = profile != NULL || fragment_probe != NULL;

    target = groad_device_target_from_framebuffer(device, fb);
    if (!target || !fb->pixels || fb->width <= 0 || fb->height <= 0 ||
        (uint32_t)fb->width != target->width ||
        (uint32_t)fb->height != target->height ||
        fb->stride != target->stride) {
        errno = EINVAL;
        return -1;
    }
    if (mygpu_drm_submit_scene(&device->drm, target, scene,
                               collect_job_stats,
                               capture_geometry,
                               capture_descriptors,
                               fragment_probe,
                               device->render_timeout_ms,
                               profile ? &submit_ns : NULL) != 0) {
        return -1;
    }
    int wait_rc = mygpu_drm_wait_target(&device->drm, target,
                              device->render_timeout_ms,
                              profile ? &wait_ns : NULL,
                              collect_job_stats ? &kmd : NULL);
    int wait_errno = errno;
    if (capture_descriptors) {
        if (mygpu_drm_write_descriptor_trace(&device->drm, target,
                                             descriptor_path) != 0) {
            fprintf(stderr, "Failed to save descriptor capture %s: %s\n",
                    descriptor_path, strerror(errno));
            if (!wait_rc)
                return -1;
        } else {
            printf("GROAD descriptor capture saved: %s cookie=%llu\n",
                   descriptor_path, (unsigned long long)target->last_user_cookie);
        }
    }
    if (wait_rc != 0) {
        errno = wait_errno;
        return -1;
    }
    if (capture_geometry) {
        if (mygpu_drm_write_geometry_trace(&device->drm, target,
                                           trace_path) != 0) {
            fprintf(stderr, "Failed to save FPGA geometry trace %s: %s\n",
                    trace_path, strerror(errno));
            return -1;
        }
        run->geometry_trace_written = true;
        printf("GROAD geometry trace saved: %s backend=fpga\n", trace_path);
        fflush(stdout);
    }
    if (fragment_probe) {
        kmd.fragment_probe.x = fragment_probe->x;
        kmd.fragment_probe.y = fragment_probe->y;
        if (!kmd.fragment_probe_valid) {
            errno = EPROTO;
            return -1;
        }
        groad_print_fragment_probe(run, "fpga", fragment_probe,
                                   &kmd.fragment_probe);
    }
    if (profile) {
        render.upload_ns = submit_ns;
        render.wait_ns = wait_ns;
        render.total_ns = groad_time_sub_nonnegative(groad_time_now_ns(),
                                                      total_start_ns);
        render.version = device->drm.raster_version;
        render.poll_count = kmd.poll_count;
        render.kmd_queue_ns = kmd.queue_ns;
        render.kmd_dependency_ns = kmd.dependency_ns;
        render.kmd_upload_ns = kmd.upload_ns;
        render.kmd_hw_ns = kmd.hw_ns;
        render.kmd_raster_ns = kmd.raster_ns;
        render.kmd_present_ns = kmd.present_ns;
        render.kmd_c2h_ns = kmd.c2h_ns;
        render.kmd_total_ns = kmd.total_ns;
        render.kmd_timing_valid = kmd.timing_valid;
        render.kmd_hw_split_valid = kmd.hw_split_valid;
        render.hw_cycles = kmd.hw_cycles;
        render.hw_ns = kmd.hw_ns;
        render.hw_timing_valid = kmd.hw_valid;
        render.raster_clock_hz = kmd.raster_clock_hz;
        render.raster_lane_count = kmd.raster_lane_count;
        render.phases = kmd.phases;
        render.stream_debug = kmd.stream_debug;
        render.phase_counters_valid = kmd.hw_counters_valid;
        render.stream_debug_valid = kmd.hw_counters_valid;
        render.geometry_diagnostics = kmd.geometry_diagnostics;
        render.geometry_diagnostics_valid = kmd.geometry_diagnostics_valid;
        groad_frame_profile_set_render_read(profile, &render, &read);
    }
    return 0;
}

static int groad_device_render_scene_to_framebuffer(
    struct groad_device *device, const groad_scene *scene, bool log_once,
    const struct groad_framebuffer *fb, struct groad_run *run)
{
    struct groad_frame_profile *profile = run ? run->frame_profile : NULL;

    if (!device) {
        errno = EINVAL;
        return -1;
    }
    (void)log_once;
    return groad_frame_profile_render_scene_to_framebuffer(
        profile, device, scene, fb, run);
}

static void groad_frame_profile_finish(
    struct groad_run_profiler *profiler,
    struct groad_frame_profile *profile, unsigned frame_index)
{
    if (!profile) {
        return;
    }
    profile->timing.total_ns =
        groad_time_sub_nonnegative(groad_time_now_ns(),
                                   profile->frame_start_ns);
    if (!profiler || !profiler->collect) {
        return;
    }
    if (profiler->print_frames) {
        groad_frame_timing_print(frame_index, profiler->mode,
                                 &profile->timing);
    }
    groad_frame_timing_accumulate(&profiler->totals, &profile->timing);
}


static int groad_context_queue_scene_frame_internal(
    struct groad_context *ctx, struct groad_window *window,
    const groad_scene *scene, const struct groad_framebuffer *fb)
{
    if (!ctx || !ctx->device || !ctx->run || !window ||
        !scene || !fb || fb->width <= 0 || fb->height <= 0 ||
        fb->stride == 0 || !fb->handle) {
        errno = EINVAL;
        return -1;
    }
    if (groad_frame_profile_render_scene_to_framebuffer(
            ctx->run->frame_profile, ctx->device, scene, fb,
            ctx->run) != 0) {
        groad_window_cancel_frame(window, fb);
        return -1;
    }
    if (groad_run_frame_ready_profile(ctx->run, ctx->run->frame_profile,
                                      ctx->frame_label, fb) != 0) {
        groad_window_cancel_frame(window, fb);
        return -1;
    }
    groad_frame_profile_begin_stage(ctx->run->frame_profile);
    if (groad_window_submit_frame(window, fb) != 0) {
        groad_frame_profile_end_stage(ctx->run->frame_profile,
                                      GROAD_FRAME_STAGE_SUBMIT);
        groad_window_cancel_frame(window, fb);
        return -1;
    }
    groad_frame_profile_end_stage(ctx->run->frame_profile,
                                  GROAD_FRAME_STAGE_SUBMIT);
    ctx->submitted_frames++;
    ctx->finished_frames = ctx->submitted_frames;
    groad_run_finish_frame(ctx->run, ctx->submitted_frames, true);
    ctx->async_pipeline_used = true;
    return 0;
}

static struct groad_fps_counter *groad_fps_counter_create(const char *mode)
{
    struct groad_fps_counter *counter = calloc(1, sizeof(*counter));

    if (!counter) {
        return NULL;
    }
    counter->mode = mode ? mode : "unknown";
    groad_fps_counter_reset(counter);
    return counter;
}

static void groad_fps_counter_destroy(struct groad_fps_counter *counter)
{
    free(counter);
}

static void groad_fps_counter_reset(struct groad_fps_counter *counter)
{
    uint64_t now_ns;

    if (!counter) {
        return;
    }
    now_ns = groad_time_now_ns();
    counter->run_start_ns = now_ns;
    counter->interval_start_ns = now_ns;
    counter->interval_base_frame = 0;
}

static void groad_fps_counter_maybe_print_interval(
    struct groad_fps_counter *counter, unsigned frame_count,
    unsigned stats_every)
{
    uint64_t now_ns;

    if (!counter || stats_every == 0 ||
        frame_count - counter->interval_base_frame < stats_every) {
        return;
    }
    now_ns = groad_time_now_ns();
    groad_print_fps_line("FPS interval", counter->mode,
                         frame_count - counter->interval_base_frame,
                         now_ns - counter->interval_start_ns);
    groad_print_fps_line("FPS average", counter->mode, frame_count,
                         now_ns - counter->run_start_ns);
    counter->interval_start_ns = now_ns;
    counter->interval_base_frame = frame_count;
}

static void groad_fps_counter_print_summary(
    const struct groad_fps_counter *counter, unsigned frame_count)
{
    if (!counter || frame_count == 0) {
        return;
    }
    groad_print_fps_line("FPS summary", counter->mode, frame_count,
                         groad_time_now_ns() - counter->run_start_ns);
}

static struct groad_run *groad_run_create(const char *mode,
                                          bool force_profile)
{
    struct groad_run *run = calloc(1, sizeof(*run));
    bool collect_profile;
    bool print_frames;

    if (!run) {
        return NULL;
    }
    run->mode = mode ? mode : "unknown";
    run->debug = groad_debug_config_from_env(force_profile);
    run->benchmark_started = run->debug.benchmark_frames == 0;
    collect_profile = run->debug.profile_mode != GROAD_PROFILE_OFF;
    print_frames = run->debug.profile_mode == GROAD_PROFILE_FRAMES;

    if (collect_profile) {
        run->profiler =
            groad_run_profiler_create(run->mode, true, print_frames);
        run->frame_profile = groad_frame_profile_create();
        run->fps_counter = groad_fps_counter_create(run->mode);
        if (!run->profiler || !run->frame_profile || !run->fps_counter) {
            groad_run_destroy(run);
            return NULL;
        }
    }

    return run;
}

static void groad_run_destroy(struct groad_run *run)
{
    if (!run) {
        return;
    }
    groad_fps_counter_destroy(run->fps_counter);
    groad_frame_profile_destroy(run->frame_profile);
    groad_run_profiler_destroy(run->profiler);
    free(run);
}

static bool groad_run_should_log_info(const struct groad_run *run)
{
    return run && groad_log_allows(&run->debug, GROAD_LOG_INFO);
}

static void groad_run_begin_frame(struct groad_run *run)
{
    if (!run) {
        return;
    }
    if (!run->benchmark_started &&
        run->completed_frames >= run->debug.benchmark_skip_frames) {
        groad_run_profiler_reset(run->profiler);
        groad_fps_counter_reset(run->fps_counter);
        run->benchmark_measured_frames = 0;
        run->benchmark_started = true;
    }
    groad_frame_profile_begin(run->frame_profile);
}

static void groad_run_begin_stage(struct groad_run *run)
{
    if (!run) {
        return;
    }
    groad_frame_profile_begin_stage(run->frame_profile);
}

static void groad_run_end_stage(struct groad_run *run,
                                enum groad_frame_stage stage)
{
    if (!run) {
        return;
    }
    groad_frame_profile_end_stage(run->frame_profile, stage);
}

static void groad_run_set_scene_counts(struct groad_run *run,
                                       uint32_t vertex_count,
                                       uint32_t triangle_count)
{
    if (!run) {
        return;
    }
    groad_frame_profile_set_scene_counts(run->frame_profile, vertex_count,
                                         triangle_count);
}

static bool groad_dump_mode_wants_frame(enum groad_dump_mode mode,
                                        unsigned completed)
{
    if (mode == GROAD_DUMP_FIRST) {
        return completed == 0;
    }
    return mode == GROAD_DUMP_ALL;
}

static int groad_run_maybe_dump_frame(struct groad_run *run,
                                      struct groad_frame_profile *profile,
                                      const char *default_prefix,
                                      const struct groad_framebuffer *fb)
{
    char path[4096];

    if (!run || !fb || run->debug.dump_mode == GROAD_DUMP_OFF) {
        return 0;
    }
    if (run->dump_seen_frames++ < run->debug.dump_skip) {
        return 0;
    }
    if (!groad_dump_mode_wants_frame(run->debug.dump_mode,
                                     run->dumped_frames)) {
        return 0;
    }
    if (run->debug.dump_limit != 0 &&
        run->dumped_frames >= run->debug.dump_limit) {
        return 0;
    }
    if (groad_ensure_directory(run->debug.dump_dir) != 0 ||
        groad_make_dump_path(path, sizeof(path), &run->debug,
                             default_prefix, run->dumped_frames) != 0) {
        return -1;
    }

    groad_frame_profile_begin_stage(profile);
    if (groad_window_write_ppm(path, fb) != 0) {
        groad_frame_profile_end_stage(profile, GROAD_FRAME_STAGE_DUMP);
        return -1;
    }
    groad_frame_profile_end_stage(profile, GROAD_FRAME_STAGE_DUMP);
    ++run->dumped_frames;
    if (groad_run_should_log_info(run)) {
        printf("GROAD dump saved: %s\n", path);
        fflush(stdout);
    }
    return 0;
}

static void groad_run_maybe_probe_frame(struct groad_run *run,
                                        struct groad_frame_profile *profile,
                                        const char *label,
                                        const struct groad_framebuffer *fb)
{
    uint64_t checksum = 1469598103934665603ull;
    size_t nonblack = 0;
    size_t pixels;

    if (!run || !fb ||
        !groad_dump_mode_wants_frame(run->debug.probe_mode,
                                     run->probed_frames)) {
        return;
    }
    pixels = (size_t)fb->width * (size_t)fb->height;

    groad_frame_profile_begin_stage(profile);
    for (int y = 0; y < fb->height; ++y) {
        const uint32_t *row =
            (const uint32_t *)((const uint8_t *)fb->pixels +
                               (size_t)y * fb->stride);

        for (int x = 0; x < fb->width; ++x) {
            uint32_t pixel = row[x];

            checksum ^= pixel;
            checksum *= 1099511628211ull;
            if ((pixel & 0x00ffffffu) != 0) {
                ++nonblack;
            }
        }
    }
    groad_frame_profile_end_stage(profile, GROAD_FRAME_STAGE_PROBE);
    ++run->probed_frames;

    if (groad_run_should_log_info(run)) {
        printf("GROAD frame probe %s: nonblack=%zu/%zu checksum=0x%016llx\n",
               label ? label : "frame", nonblack, pixels,
               (unsigned long long)checksum);
        if (nonblack == 0) {
            printf("Warning: %s frame is all black.\n",
                   label ? label : "GROAD");
        }
        fflush(stdout);
    }
}

static int groad_run_frame_ready(struct groad_run *run, const char *label,
                                 const struct groad_framebuffer *fb)
{
    return groad_run_frame_ready_profile(
        run, run ? run->frame_profile : NULL, label, fb);
}

static int groad_run_frame_ready_profile(
    struct groad_run *run, struct groad_frame_profile *profile,
    const char *label, const struct groad_framebuffer *fb)
{
    groad_run_maybe_probe_frame(run, profile, label, fb);
    return groad_run_maybe_dump_frame(run, profile, label, fb);
}

static bool groad_run_should_stop(const struct groad_run *run)
{
    if (run && run->debug.benchmark_frames != 0 &&
        run->benchmark_measured_frames >= run->debug.benchmark_frames) {
        return true;
    }
    if (run && run->debug.trace_and_exit && run->trace_written) {
        return true;
    }
    if (!run || !run->debug.dump_and_exit ||
        run->debug.dump_mode == GROAD_DUMP_OFF) {
        return false;
    }
    if (run->debug.dump_mode == GROAD_DUMP_FIRST && run->dumped_frames > 0) {
        return true;
    }
    return run->debug.dump_limit != 0 &&
           run->dumped_frames >= run->debug.dump_limit;
}

static void groad_run_finish_frame(struct groad_run *run, unsigned frame_index,
                                    bool collect_profile)
{
    unsigned profile_frame_index;

    if (!run) {
        return;
    }
    run->completed_frames = frame_index;
    if (!run->benchmark_started) {
        return;
    }
    profile_frame_index = frame_index;
    if (run->debug.benchmark_frames != 0) {
        profile_frame_index = ++run->benchmark_measured_frames;
    }
    if (collect_profile) {
        groad_frame_profile_finish(run->profiler, run->frame_profile,
                                   profile_frame_index);
    }
    groad_fps_counter_maybe_print_interval(run->fps_counter,
                                           profile_frame_index,
                                           run->debug.stats_every);
}

static void groad_run_finish(struct groad_run *run, unsigned frame_count)
{
    bool print_summary;
    unsigned summary_frame_count;

    if (!run) {
        return;
    }
    summary_frame_count = run->debug.benchmark_frames != 0
                              ? run->benchmark_measured_frames
                              : frame_count;
    print_summary = summary_frame_count != 0 &&
                    run->debug.profile_mode != GROAD_PROFILE_OFF;
    if (print_summary) {
        groad_fps_counter_print_summary(run->fps_counter,
                                        summary_frame_count);
    }
    groad_run_profiler_print_summary(run->profiler);
}
