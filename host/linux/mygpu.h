#ifndef MYGPU_H
#define MYGPU_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "mygpu_pixel_probe.h"

#define MYGPU_DEFAULT_WIDTH 1024
#define MYGPU_DEFAULT_HEIGHT 512
#define MYGPU_DEFAULT_FPS 30
/* Reference revision, independent of the trace/command/hardware ABI. */
#define MYGPU_SOFTWARE_REFERENCE_ID "rgba-affine-v2"
#define MYGPU_DEFAULT_SCENE_CONTROL_ADDR 0x40ff0000ull
#define MYGPU_DEFAULT_FRAME_ADDR 0x8f000000ull
#define MYGPU_DEFAULT_FRAME_ADDR_1 0x8f400000ull
#define MYGPU_FRAMEBUFFER_COUNT 2u
#define MYGPU_FRAMEBUFFER_SLOT_BYTES 0x00400000ull
#define MYGPU_DEFAULT_COMMAND_BUFFER_ADDR 0x90400000ull
#define MYGPU_DEFAULT_VERTEX_BUFFER_ADDR 0x90410000ull
#define MYGPU_DEFAULT_PRIMITIVE_BUFFER_ADDR 0x90500000ull
#define MYGPU_DEFAULT_TEXTURE_DESCRIPTOR_ADDR 0x90580000ull
#define MYGPU_DEFAULT_TEXTURE_BUFFER_ADDR 0x90600000ull
#define MYGPU_TEXTURE_BUFFER_LIMIT_ADDR 0x91000000ull
#define MYGPU_COMMAND_BUFFER_ADDR_1 0xff400000ull
#define MYGPU_VERTEX_BUFFER_ADDR_1 0xff410000ull
#define MYGPU_PRIMITIVE_BUFFER_ADDR_1 0xff500000ull
#define MYGPU_TEXTURE_DESCRIPTOR_ADDR_1 0xff580000ull
#define MYGPU_TEXTURE_BUFFER_ADDR_1 0xff600000ull
#define MYGPU_TEXTURE_BUFFER_LIMIT_ADDR_1 0x100000000ull
#define MYGPU_SUBMISSION_SLOT_COUNT 2u
#define MYGPU_TEXTURE_BUFFER_CAPACITY \
    (MYGPU_TEXTURE_BUFFER_LIMIT_ADDR - MYGPU_DEFAULT_TEXTURE_BUFFER_ADDR)
#define MYGPU_TEXTURE_MAX_DIMENSION 65535u
#define MYGPU_TEXTURE_OBJECT_LIMIT 4096u
#ifndef MYGPU_TEXTURE_MAX_MIP_LEVELS
#define MYGPU_TEXTURE_MAX_MIP_LEVELS 16u
#endif
#define MYGPU_DEFAULT_RENDER_TIMEOUT_MS 5000u
#define MYGPU_RASTER_DEBUG_COUNTERS_VERSION 0x000e0012u
#define MYGPU_RASTER_DEBUG_LANE4_VERSION 0x000e0014u
#define MYGPU_RASTER_COMMAND_ONLY_VERSION 0x000e0018u
#define MYGPU_RASTER_PERF_COUNTERS_VERSION 0x000e001fu
#define MYGPU_RASTER_PHASE_COUNTERS_VERSION 0x000e0024u
#define MYGPU_RASTER_STREAM_DEBUG_VERSION 0x000e0026u
#define MYGPU_RASTER_STREAM_DEBUG_EXTRA_VERSION 0x000e0027u
#define MYGPU_RASTER_STREAM_DEBUG_WRITES_VERSION 0x000e0028u
#define MYGPU_RASTER_STREAM_DEBUG_TILE_STATS_VERSION 0x000e0034u
#define MYGPU_RASTER_STREAM_DEBUG_TILE_HIST_VERSION 0x000e0035u
#define MYGPU_RASTER_STREAM_TILE_BURST_VERSION 0x000e0036u
#define MYGPU_RASTER_STREAM_PIPELINED_WRITER_VERSION 0x000e0037u
#define MYGPU_RASTER_STREAM_TILE_BURST8_VERSION 0x000e0038u
#define MYGPU_RASTER_STREAM_SETUP_STORE_VERSION 0x000e0039u
#define MYGPU_RASTER_STREAM_TILE_WRITE_COMBINE_VERSION 0x000e003au
#define MYGPU_RASTER_STREAM_TILE_PAGE_LIST_VERSION 0x000e003bu
#define MYGPU_RASTER_STREAM_PIPELINED_TILE_WRITE_VERSION 0x000e003cu
#define MYGPU_RASTER_STREAM_TILE_PAGE2_VERSION 0x000e003du
#define MYGPU_RASTER_STREAM_PIXEL_PIPE_VERSION 0x000e003eu
#define MYGPU_RASTER_STREAM_LAZY_CLEAR_VERSION 0x000e003fu
#define MYGPU_RASTER_STREAM_TILE_LANES2_VERSION 0x000e0040u
#define MYGPU_RASTER_STREAM_LANE_STATS_VERSION 0x000e0041u
#define MYGPU_RASTER_STREAM_EMPTY_TILE_SKIP_VERSION 0x000e0042u
#define MYGPU_RASTER_STREAM_EMPTY_TILE_SCHED_SKIP_VERSION 0x000e0043u
#define MYGPU_RASTER_STREAM_FRONTEND_PREFETCH_VERSION 0x000e0044u
#define MYGPU_RASTER_STREAM_VERTEX_CACHE_VERSION 0x000e0045u
#define MYGPU_RASTER_STREAM_TILE_PAGE4_VERSION 0x000e0046u
#define MYGPU_RASTER_DEBUG_MONOTONIC_COUNTERS_VERSION 0x000e0047u
#define MYGPU_RASTER_STREAM_TILE_LANES4_VERSION 0x000e0048u
#define MYGPU_RASTER_STREAM_LANE4_STATS_VERSION 0x000e0049u
#define MYGPU_RASTER_STREAM_QUAD_RASTER_VERSION 0x000e004au
#define MYGPU_RASTER_STREAM_BANKED_QUAD_VERSION 0x000e004bu
#define MYGPU_RASTER_STREAM_NONEMPTY_TILE_QUEUE_VERSION 0x000e004cu
#define MYGPU_RASTER_STREAM_PREFETCH_SETUP_VERSION 0x000e004eu
#define MYGPU_RASTER_TEXTURE_CHECKER_VERSION 0x000e004fu
#define MYGPU_RASTER_TEXTURE_RESOURCE_VERSION 0x000e0050u
#define MYGPU_RASTER_TEXTURE_CACHE_VERSION 0x000e0051u
#define MYGPU_RASTER_TEXTURE_PERSISTENT_CACHE_VERSION 0x000e0052u
#define MYGPU_RASTER_TEXTURE_HIERARCHY_VERSION 0x000e0053u
#define MYGPU_RASTER_TEXTURE_NONBLOCKING_L2_VERSION 0x000e0054u
#define MYGPU_RASTER_TILE_METADATA_URAM_VERSION 0x000e0055u
#define MYGPU_RASTER_AXI_R_SKID_VERSION 0x000e0056u
#define MYGPU_RASTER_L2_CAPTURED_GRANT_VERSION 0x000e0057u
#define MYGPU_RASTER_TEXTURE_MIP_LOD_VERSION 0x000e0058u
#define MYGPU_RASTER_DSP_PIPELINE_VERSION 0x000e0059u
#define MYGPU_RASTER_NATIVE_TEXTURE_TABLE_VERSION 0x000e005au
#define MYGPU_RASTER_NATIVE_TEXTURE_FILTER_VERSION 0x000e005bu
#define MYGPU_RASTER_DDR_SETUP_SHARED_TMU_VERSION 0x000e005cu
#define MYGPU_RASTER_TMU_FILTER_PIPELINE_VERSION 0x000e005du
#define MYGPU_RASTER_TMU_QUEUED_PIPELINE_VERSION 0x000e005eu
#define MYGPU_RASTER_FOUR_TMU_VERSION 0x000e005fu
#define MYGPU_RASTER_FRAGMENT_QUEUE_L2_MSHR_VERSION 0x000e0060u
#define MYGPU_RASTER_DIRECT_HOST_TARGET_VERSION 0x000e0061u
#define MYGPU_RASTER_DIRECT_HOST_RESOURCES_VERSION 0x000e0062u
#define MYGPU_RASTER_HW_GEOMETRY_FRONTEND_VERSION 0x000e0063u
#define MYGPU_RASTER_VRAM_PRESENT_VERSION 0x000e0064u
#define MYGPU_RASTER_DDR_READBACK_VERSION 0x000e0066u
#define MYGPU_RASTER_FRAGMENT_STATE_VERSION 0x000e0067u
#define MYGPU_RASTER_VARIABLE_TARGET_VERSION 0x000e0068u
#define MYGPU_RASTER_CLIP_VARYING_VERSION 0x000e0069u
#define MYGPU_RASTER_SIGNED_TEXCOORD_VERSION 0x000e006au
#define MYGPU_RASTER_GEOMETRY_DIAGNOSTICS_VERSION 0x000e006bu
#define MYGPU_RASTER_GEOMETRY_TRACE_VERSION 0x000e006cu
#define MYGPU_RASTER_FRAGMENT_PROBE_VERSION 0x000e006eu
#define MYGPU_RASTER_SUBPIXEL_VARYING_VERSION 0x000e006fu
#define MYGPU_RASTER_SUBPIXEL_COVERAGE_VERSION 0x000e0070u
#define MYGPU_RASTER_FRAGMENT_TEXTURE_PROBE_VERSION 0x000e0071u
#define MYGPU_RASTER_FRAGMENT_DEPTH_REJECT_PROBE_VERSION 0x000e0072u
#define MYGPU_RASTER_FRAGMENT_SETUP_PROBE_VERSION 0x000e0073u
#define MYGPU_RASTER_ORDERED_TILE_FIFO_VERSION 0x000e0074u
#define MYGPU_RASTER_720P_VERSION 0x000e0075u
#define MYGPU_RASTER_SHARED_SETUP_CACHE_VERSION 0x000e0076u
#define MYGPU_RASTER_PERSPECTIVE_PIPELINE_VERSION 0x000e0077u
#define MYGPU_RASTER_SHARED_PERSPECTIVE_VERSION 0x000e0078u
#define MYGPU_RASTER_DUAL_PERSPECTIVE_VERSION 0x000e0079u
#define MYGPU_RASTER_STALL_COUNTERS_VERSION 0x000e0079u
#define MYGPU_RASTER_TILE_LIST_PREFETCH_VERSION 0x000e007au
#define MYGPU_RASTER_TILE_PREFETCH_STATS_VERSION 0x000e007bu
#define MYGPU_RASTER_GEOMETRY_PERF_VERSION 0x000e007cu
#define MYGPU_RASTER_QUAD_SCOREBOARD_VERSION 0x000e007du
#define MYGPU_RASTER_GEOMETRY_SCRATCHPAD_VERSION 0x000e007eu
#define MYGPU_RASTER_TMU_NEAREST_PIPELINE_VERSION 0x000e007fu
#define MYGPU_RASTER_GEOMETRY_VERTEX_PIPELINE_VERSION 0x000e0080u
#define MYGPU_RASTER_CONTINUOUS_GEOMETRY_TMU_CLOCK_VERSION 0x000e0081u
#define MYGPU_RASTER_FOUR_CONTEXT_TMU_VERSION 0x000e0082u
#define MYGPU_RASTER_NONBLOCKING_L1_TMU_VERSION 0x000e0083u
#define MYGPU_RASTER_INORDER_QUAD_TMU_VERSION 0x000e0084u
#define MYGPU_RASTER_INDEX8_TEXTURE_VERSION 0x000e0085u
#define MYGPU_RASTER_FURY_TMU_PIPELINE_VERSION 0x000e0087u
#define MYGPU_RASTER_CONTROL_CDC_VERSION 0x000e0088u
#define MYGPU_RASTER_SHARED_PLANE_EVALUATOR_VERSION 0x000e0089u
#define MYGPU_RASTER_FURY_HALF_RES_REVISION 0x008au
#define MYGPU_RASTER_FURY_HALF_RES_VERSION 0x000e008au
#define MYGPU_RASTER_FURY_CLOCK_PROFILE_VERSION 0x000f008au
#define MYGPU_RASTER_FURY_CANONICAL_FRONTEND_REVISION 0x008bu
#define MYGPU_RASTER_FURY_CANONICAL_FRONTEND_VERSION 0x000e008bu
#define MYGPU_RASTER_FURY_CANONICAL_FRONTEND_CLOCK_VERSION 0x000f008bu
#define MYGPU_RASTER_FURY_PRIVATE_PIPELINES_REVISION 0x008cu
#define MYGPU_RASTER_FURY_PRIVATE_PIPELINES_VERSION 0x000e008cu
#define MYGPU_RASTER_FURY_PRIVATE_PIPELINES_CLOCK_VERSION 0x000f008cu
#define MYGPU_RASTER_FURY_TEXTURE_LAYOUT_REVISION 0x008du
#define MYGPU_RASTER_FURY_TEXTURE_LAYOUT_VERSION 0x000e008du
#define MYGPU_RASTER_FURY_TEXTURE_LAYOUT_CLOCK_VERSION 0x000f008du
#define MYGPU_RASTER_DIRECT_GEOMETRY_STREAM_REVISION 0x008eu
#define MYGPU_RASTER_DIRECT_GEOMETRY_STREAM_VERSION 0x000e008eu
#define MYGPU_RASTER_DIRECT_GEOMETRY_STREAM_CLOCK_VERSION 0x000f008eu
#define MYGPU_RASTER_FURY_GEOMETRY_ONLY_REVISION 0x008fu
#define MYGPU_RASTER_FURY_GEOMETRY_ONLY_CLOCK_VERSION 0x000f008fu
#define MYGPU_RASTER_FURY_FAULT_SYNDROME_REVISION 0x0091u
#define MYGPU_RASTER_FURY_FAULT_SYNDROME_CLOCK_VERSION 0x000f0091u
#define MYGPU_RASTER_SETUP_CACHE_WAITER_FIX_REVISION 0x0092u
#define MYGPU_RASTER_SETUP_CACHE_WAITER_FIX_CLOCK_VERSION 0x000f0092u
#define MYGPU_RASTER_GEOMETRY_TRACE_COUNTS_REVISION 0x0093u
#define MYGPU_RASTER_GEOMETRY_TRACE_COUNTS_CLOCK_VERSION 0x000f0093u
#define MYGPU_RASTER_GEOMETRY_TRACE_SINK_REVISION 0x0094u
#define MYGPU_RASTER_GEOMETRY_TRACE_SINK_VERSION 0x000e008fu
#define MYGPU_RASTER_GEOMETRY_TRACE_SINK_CLOCK_VERSION 0x000f0094u
#define MYGPU_RASTER_CLIPPED_UV_ROUND_VERSION 0x000e0090u
#define MYGPU_RASTER_CLIPPED_UV_ROUND_CLOCK_VERSION 0x000f0095u
#define MYGPU_RASTER_FRAGMENT_PROBE_CAPS_VERSION 0x000e0091u
#define MYGPU_RASTER_FRAGMENT_PROBE_CAPS_CLOCK_VERSION 0x000f0096u
#ifndef MYGPU_PRIMITIVE_FLAG_TEXTURE0
#define MYGPU_PRIMITIVE_FLAG_TEXTURE0 0x00000001u
#endif
#define MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT 4u
#define MYGPU_PRIMITIVE_TEXTURE_SLOT_MASK 0x0001fff0u
#define MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK 0x0000fff0u

struct mygpu_framebuffer {
    void *pixels;
    uint32_t stride;
    int width;
    int height;
    void *handle;
};

struct mygpu_window_config {
    const char *title;
    const char *app_id;
    const char *drm_dev;
    int width;
    int height;
};

struct mygpu_window;

struct mygpu_window_surface_layout {
    uint32_t surface_width;
    uint32_t surface_height;
    uint32_t content_width;
    uint32_t content_height;
    uint32_t content_y;
};

struct mygpu_window_dmabuf {
    int fd;
    void *map;
    uint64_t size;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint64_t modifier;
    void *handle;
};

enum mygpu_window_event_type {
    MYGPU_WINDOW_EVENT_NONE,
    MYGPU_WINDOW_EVENT_KEY,
    MYGPU_WINDOW_EVENT_POINTER_MOTION,
    MYGPU_WINDOW_EVENT_POINTER_BUTTON,
    MYGPU_WINDOW_EVENT_POINTER_AXIS,
    MYGPU_WINDOW_EVENT_FOCUS,
};

struct mygpu_window_event {
    enum mygpu_window_event_type type;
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

int mygpu_window_open(struct mygpu_window **out,
                      const struct mygpu_window_config *cfg);
int mygpu_window_get_framebuffer_info(
    const struct mygpu_window *window, struct mygpu_framebuffer *fb);
int mygpu_window_get_surface_layout(
    const struct mygpu_window *window,
    struct mygpu_window_surface_layout *layout);
int mygpu_window_import_dmabufs(
    struct mygpu_window *window,
    const struct mygpu_window_dmabuf *buffers,
    unsigned buffer_count);
int mygpu_window_begin_frame(struct mygpu_window *window,
                             struct mygpu_framebuffer *fb);
/* Acquire an imported, compositor-released buffer for a device DMA write.
 * CPU reads must be bracketed with frame_cpu_access after DMA completion. */
int mygpu_window_begin_dma_frame(struct mygpu_window *window,
                                 struct mygpu_framebuffer *fb);
int mygpu_window_frame_cpu_access(struct mygpu_window *window,
                                  const struct mygpu_framebuffer *fb,
                                  bool begin);
void mygpu_window_submit(struct mygpu_window *window);
int mygpu_window_submit_frame(struct mygpu_window *window,
                              const struct mygpu_framebuffer *fb);
void mygpu_window_cancel_frame(struct mygpu_window *window,
                               const struct mygpu_framebuffer *fb);
int mygpu_window_dispatch(struct mygpu_window *window, bool block);
int mygpu_window_next_event(struct mygpu_window *window,
                            struct mygpu_window_event *event);
int mygpu_window_set_relative_pointer(struct mygpu_window *window,
                                      bool enabled);
bool mygpu_window_running(const struct mygpu_window *window);
void mygpu_window_request_close(struct mygpu_window *window);
void mygpu_window_close(struct mygpu_window *window);
int mygpu_write_ppm_frame(const char *path,
                          const struct mygpu_framebuffer *fb);

struct mygpu_xdma {
    const char *base_dev;
    const char *c2h_dev;
    const char *h2c_dev;
    bool quiet;
};

struct mygpu_xdma_read_stats {
    uint64_t open_ns;
    uint64_t transfer_ns;
    uint64_t close_ns;
    uint64_t total_ns;
    size_t bytes;
};

struct mygpu_raster_phase_counters {
    uint32_t command_fetch_cycles;
    uint32_t vertex_fetch_cycles;
    uint32_t primitive_fetch_cycles;
    uint32_t input_fetch_cycles;
    uint32_t setup_cycles;
    uint32_t bin_cycles;
    uint32_t clear_cycles;
    uint32_t tile_fetch_cycles;
    uint32_t raster_cycles;
    uint32_t write_cycles;
    uint32_t axi_read_stall_cycles;
    uint32_t axi_write_stall_cycles;
    uint32_t renderer_mode;
};

struct mygpu_raster_stream_debug {
    uint32_t error_code;
    uint32_t error_state;
    uint32_t error_tri_index;
    uint32_t error_tile_index;
    uint32_t error_iter_tile_index;
    uint32_t error_list_pos;
    uint32_t error_tile_list_end;
    uint32_t error_tile_count;
    uint32_t error_tile_offset;
    uint32_t error_tile_cursor;
    uint32_t error_prefix_sum;
    uint32_t error_axi_resp;
    uint32_t error_list_word;
    uint32_t error_list_read_addr;
    uint32_t error_setup_read_addr;
    uint32_t error_triangle_count;
    uint32_t tile_list_write_count;
    uint32_t error_tile_list_write_count;
    uint32_t last_tile_list_write_addr;
    uint32_t last_tile_list_write_word;
    uint32_t small_tile_count;
    uint32_t small_tile_entries;
    uint32_t ddr_tile_flush_count;
    uint32_t ddr_tile_fetch_count;
    uint32_t tile_hist_le4;
    uint32_t tile_hist_5_8;
    uint32_t tile_hist_9_16;
    uint32_t tile_hist_17_32;
    uint32_t tile_hist_gt32;
    uint32_t nonempty_tile_count;
    uint32_t tile_entry_total;
    uint32_t page_write_count;
    uint32_t page_alloc_count;
    uint32_t page_full_count;
    uint32_t page_partial_count;
    uint32_t lane0_tiles;
    uint32_t lane1_tiles;
    uint32_t lane2_tiles;
    uint32_t lane3_tiles;
    uint32_t lane0_done;
    uint32_t lane1_done;
    uint32_t lane2_done;
    uint32_t lane3_done;
    uint32_t lane0_busy_cycles;
    uint32_t lane1_busy_cycles;
    uint32_t lane2_busy_cycles;
    uint32_t lane3_busy_cycles;
    uint32_t lane0_wait_tile_fetch_cycles;
    uint32_t lane1_wait_tile_fetch_cycles;
    uint32_t lane2_wait_tile_fetch_cycles;
    uint32_t lane3_wait_tile_fetch_cycles;
    uint32_t lane0_wait_writeback_cycles;
    uint32_t lane1_wait_writeback_cycles;
    uint32_t lane2_wait_writeback_cycles;
    uint32_t lane3_wait_writeback_cycles;
    uint32_t rd_arb_lane0_grants;
    uint32_t rd_arb_lane1_grants;
    uint32_t rd_arb_lane2_grants;
    uint32_t rd_arb_lane3_grants;
    uint32_t wr_arb_lane0_grants;
    uint32_t wr_arb_lane1_grants;
    uint32_t wr_arb_lane2_grants;
    uint32_t wr_arb_lane3_grants;
    uint32_t lane0_raster_cycles;
    uint32_t lane1_raster_cycles;
    uint32_t lane2_raster_cycles;
    uint32_t lane3_raster_cycles;
    uint32_t lane0_writer_cycles;
    uint32_t lane1_writer_cycles;
    uint32_t lane2_writer_cycles;
    uint32_t lane3_writer_cycles;
    uint32_t lane0_aw_stall_cycles;
    uint32_t lane1_aw_stall_cycles;
    uint32_t lane2_aw_stall_cycles;
    uint32_t lane3_aw_stall_cycles;
    uint32_t lane0_w_stall_cycles;
    uint32_t lane1_w_stall_cycles;
    uint32_t lane2_w_stall_cycles;
    uint32_t lane3_w_stall_cycles;
    uint32_t arb_wait_cycles;
    uint32_t scheduler_max_outstanding;
    uint32_t tiles_processed;
    uint32_t empty_tiles;
    uint32_t nonempty_tiles;
    uint32_t lane0_skipped_write_tiles;
    uint32_t lane1_skipped_write_tiles;
    uint32_t lane2_skipped_write_tiles;
    uint32_t lane3_skipped_write_tiles;
    uint32_t fb_clear_bursts;
    uint32_t fb_clear_beats;
    uint32_t frontend_prefetch_requests;
    uint32_t frontend_prefetch_hits;
    uint32_t frontend_prefetch_misses;
    uint32_t frontend_prefetch_completions;
    uint32_t frontend_prefetch_busy_cycles;
    uint32_t frontend_prefetch_wait_cycles;
    uint32_t frontend_prefetch_ar_stall_cycles;
    uint32_t frontend_prefetch_r_stall_cycles;
    uint32_t frontend_vertex_cache_hits;
    uint32_t frontend_vertex_cache_misses;
    uint32_t texture_cache_hits;
    uint32_t texture_cache_misses;
    uint32_t texture_cache_fills;
    uint32_t texture_cache_flushes;
    uint32_t texture_l2_hits;
    uint32_t texture_l2_misses;
    uint32_t texture_l2_fills;
    uint32_t texture_l2_flushes;
    uint32_t texture_l2_mem_reads;
    uint32_t texture_l2_bank_stalls;
    uint32_t texture_l2_max_outstanding;
    uint32_t texture_l2_parallel_cycles;
    uint32_t texture_context_sum_cycles;
    uint32_t texture_context_active_cycles;
    uint32_t texture_context_parallel_cycles;
    uint32_t texture_context_full_cycles;
    uint32_t texture_context_max_inflight;
    uint32_t texture_mshr_allocations;
    uint32_t texture_mshr_coalesces;
    uint32_t texture_hit_under_miss_cycles;
    uint32_t texture_mshr_max_occupancy;
    uint32_t setup_cache_hits;
    uint32_t setup_cache_misses;
    uint32_t setup_cache_fills;
    uint32_t setup_cache_coalesced;
    uint32_t perspective_requests;
    uint32_t perspective_req_stall_cycles;
    uint32_t perspective_rsp_wait_cycles;
    uint32_t texture_requests;
    uint32_t texture_req_stall_cycles;
    uint32_t texture_rsp_wait_cycles;
    uint32_t setup_req_stall_cycles;
    uint32_t setup_rsp_wait_cycles;
    uint32_t tile_prefetch_current_hits;
    uint32_t tile_prefetch_next_hits;
    uint32_t tile_prefetch_requests;
    uint32_t tile_prefetch_completions;
    uint32_t tile_prefetch_wait_cycles;
    uint32_t geometry_total_cycles;
    uint32_t geometry_vertex_read_cycles;
    uint32_t geometry_transform_cycles;
    uint32_t geometry_vertex_write_cycles;
    uint32_t geometry_primitive_read_cycles;
    uint32_t geometry_clip_cycles;
    uint32_t geometry_primitive_write_cycles;
    uint32_t geometry_axi_read_wait_cycles;
    uint32_t geometry_axi_write_wait_cycles;
    uint32_t geometry_vertex_cache_hits;
    uint32_t geometry_vertex_cache_misses;
    uint32_t geometry_axi_read_bursts;
    uint32_t geometry_axi_write_bursts;
};

struct mygpu_raster_geometry_diagnostics {
    uint32_t clip_coord_saturations;
    uint32_t uv_saturations;
    uint32_t clip_distance_overflows;
    uint32_t clip_attribute_overflows;
    uint32_t clip_intersections;
    uint32_t clipped_primitives;
    uint32_t varying_saturations;
};

struct mygpu_fragment_probe_request {
    bool enabled;
    uint16_t x;
    uint16_t y;
};

/* Diagnostic metadata, not a rendering pipeline-state bit. Fury 009f marks
 * raw plane coefficients with eight extra fractional bits when a triangle
 * passes the common-scale range check. Sampled UV/W probe values retain their
 * native Q17.15/Q16.16 units regardless of this flag. */
#define MYGPU_FRAGMENT_SETUP_EXTRA_PRECISION (1u << 31)

struct mygpu_fragment_probe_result {
    struct mygpu_pixel_probe writeback;
    struct mygpu_pixel_inputs inputs;
    uint32_t status;
    bool valid;
    bool output_enabled;
    bool textured;
    uint8_t lane;
    uint8_t pixel;
    uint16_t x;
    uint16_t y;
    uint32_t triangle;
    int32_t u_over_w_q17_15;
    int32_t v_over_w_q17_15;
    int32_t inv_w_q16_16;
    int32_t u_q17_15;
    int32_t v_q17_15;
    uint32_t texel;
    uint32_t primary;
    uint32_t destination;
    uint32_t final_color;
    int32_t depth;
    bool texture_debug_valid;
    bool texture_linear;
    bool texture_mip_blend;
    bool texture_magnification;
    uint8_t texture_mip0;
    uint8_t texture_mip1;
    uint8_t texture_lod_fraction;
    uint8_t texture_min_filter;
    uint32_t pipeline_state;
    uint32_t texture_index;
    int32_t u_dx;
    int32_t u_dy;
    int32_t u_c;
    int32_t v_dx;
    int32_t v_dy;
    int32_t v_c;
    uint32_t depth_reject_status;
    bool depth_reject_valid;
    uint8_t depth_reject_lane;
    uint8_t depth_reject_pixel;
    uint32_t depth_reject_triangle;
    uint32_t depth_reject_pipeline_state;
    int32_t depth_reject_incoming;
    int32_t depth_reject_stored;
};

struct mygpu_xdma_render_stats {
    uint64_t precheck_ns;
    uint64_t upload_ns;
    uint64_t start_ns;
    uint64_t wait_ns;
    uint64_t total_ns;
    uint64_t hw_cycles;
    uint64_t hw_ns;
    uint64_t kmd_queue_ns;
    uint64_t kmd_dependency_ns;
    uint64_t kmd_upload_ns;
    uint64_t kmd_hw_ns;
    uint64_t kmd_raster_ns;
    uint64_t kmd_present_ns;
    uint64_t kmd_c2h_ns;
    uint64_t kmd_total_ns;
    unsigned poll_count;
    uint32_t version;
    uint32_t status;
    uint32_t seq_before;
    uint32_t seq_after;
    uint32_t raster_clock_hz;
    uint32_t raster_lane_count;
    struct mygpu_raster_phase_counters phases;
    struct mygpu_raster_stream_debug stream_debug;
    struct mygpu_raster_geometry_diagnostics geometry_diagnostics;
    bool hw_timing_valid;
    bool kmd_timing_valid;
    bool kmd_hw_split_valid;
    bool phase_counters_valid;
    bool stream_debug_valid;
    bool geometry_diagnostics_valid;
};

struct mygpu_xdma_render_fence {
    uint64_t control_addr;
    uint64_t total_start_ns;
    uint64_t render_start_ns;
    unsigned timeout_ms;
    struct mygpu_xdma_render_stats stats;
    bool active;
    bool log_once;
};

struct mygpu_raster_debug_counters {
    uint32_t version;
    uint32_t lane0_jobs;
    uint32_t lane1_jobs;
    uint32_t lane2_jobs;
    uint32_t lane3_jobs;
    uint32_t lane0_done;
    uint32_t lane1_done;
    uint32_t lane2_done;
    uint32_t lane3_done;
    uint32_t arb_lane0_grants;
    uint32_t arb_lane1_grants;
    uint32_t arb_lane2_grants;
    uint32_t arb_lane3_grants;
    uint32_t tile_list_overflows;
    uint32_t scheduler_max_outstanding;
    uint32_t lane_count;
    uint32_t lane0_busy_cycles;
    uint32_t lane1_busy_cycles;
    uint32_t lane2_busy_cycles;
    uint32_t lane3_busy_cycles;
    uint32_t lane0_wait_tile_cycles;
    uint32_t lane1_wait_tile_cycles;
    uint32_t lane2_wait_tile_cycles;
    uint32_t lane3_wait_tile_cycles;
    uint32_t lane0_wait_writeback_cycles;
    uint32_t lane1_wait_writeback_cycles;
    uint32_t lane2_wait_writeback_cycles;
    uint32_t lane3_wait_writeback_cycles;
    uint32_t lane0_raster_cycles;
    uint32_t lane1_raster_cycles;
    uint32_t lane2_raster_cycles;
    uint32_t lane3_raster_cycles;
    uint32_t lane0_writer_cycles;
    uint32_t lane1_writer_cycles;
    uint32_t lane2_writer_cycles;
    uint32_t lane3_writer_cycles;
    uint32_t lane0_aw_stall_cycles;
    uint32_t lane1_aw_stall_cycles;
    uint32_t lane2_aw_stall_cycles;
    uint32_t lane3_aw_stall_cycles;
    uint32_t lane0_w_stall_cycles;
    uint32_t lane1_w_stall_cycles;
    uint32_t lane2_w_stall_cycles;
    uint32_t lane3_w_stall_cycles;
    uint32_t arb_wait_cycles;
    uint32_t tiles_processed;
    uint32_t empty_tiles;
    uint32_t nonempty_tiles;
    uint32_t texture_cache_hits;
    uint32_t texture_cache_misses;
    uint32_t texture_cache_fills;
    uint32_t texture_cache_flushes;
    uint32_t texture_l2_hits;
    uint32_t texture_l2_misses;
    uint32_t texture_l2_fills;
    uint32_t texture_l2_flushes;
    uint32_t texture_l2_mem_reads;
    uint32_t texture_l2_bank_stalls;
    uint32_t texture_l2_max_outstanding;
    uint32_t texture_l2_parallel_cycles;
    uint32_t setup_cache_hits;
    uint32_t setup_cache_misses;
    uint32_t setup_cache_fills;
    uint32_t setup_cache_coalesced;
    uint32_t perspective_requests;
    uint32_t perspective_req_stall_cycles;
    uint32_t perspective_rsp_wait_cycles;
    uint32_t texture_requests;
    uint32_t texture_req_stall_cycles;
    uint32_t texture_rsp_wait_cycles;
    uint32_t setup_req_stall_cycles;
    uint32_t setup_rsp_wait_cycles;
    uint32_t clip_coord_saturations;
    uint32_t uv_saturations;
    uint32_t clip_distance_overflows;
    uint32_t clip_attribute_overflows;
    uint32_t clip_intersections;
    uint32_t clipped_primitives;
    uint32_t varying_saturations;
};

int mygpu_xdma_read_frame(const struct mygpu_xdma *xdma, uint64_t axi_addr,
                          void *dst, size_t bytes, bool log_once);
int mygpu_xdma_read_frame_timed(const struct mygpu_xdma *xdma,
                                uint64_t axi_addr, void *dst, size_t bytes,
                                bool log_once,
                                struct mygpu_xdma_read_stats *stats);
int mygpu_xdma_write_u8(const struct mygpu_xdma *xdma, uint64_t axi_addr,
                        uint8_t value, bool log_once);
int mygpu_xdma_read_raster_debug_counters(
    const struct mygpu_xdma *xdma, uint64_t control_addr,
    struct mygpu_raster_debug_counters *out);

struct mygpu_hw_triangle {
    int16_t x0;
    int16_t y0;
    int32_t z0;
    int16_t x1;
    int16_t y1;
    int32_t z1;
    int16_t x2;
    int16_t y2;
    int32_t z2;
    uint32_t color;
};

struct mygpu_hw_vertex {
    int16_t x;
    int16_t y;
    int32_t z;
    uint16_t u;
    uint16_t v;
};

struct mygpu_hw_primitive {
    uint16_t i0;
    uint16_t i1;
    uint16_t i2;
    uint16_t pipeline_state_low;
    uint32_t color;
    uint32_t flags;
};

struct mygpu_hw_model_vertex {
    int32_t x_q16_16;
    int32_t y_q16_16;
    int32_t z_q16_16;
    int32_t u_q17_15;
    int32_t v_q17_15;
    uint32_t color;
    uint32_t flags;
};

struct mygpu_hw_draw {
    uint32_t first_vertex;
    uint32_t vertex_count;
    uint32_t topology;
    uint32_t pipeline_state;
    int32_t mvp_q16_16[16];
    int32_t viewport_x;
    int32_t viewport_y;
    int32_t viewport_width;
    int32_t viewport_height;
    int32_t depth_range_near_q16_16;
    int32_t depth_range_far_q16_16;
};

struct mygpu_hw_texture_resource {
    uint32_t object_name;
    uint32_t generation;
    uint32_t format;
    uint32_t palette_key;
    uint32_t width;
    uint32_t height;
    uint32_t mip_level_count;
    uint32_t min_filter;
    uint32_t mag_filter;
    uint32_t wrap_s;
    uint32_t wrap_t;
    const uint32_t *palette;
    const uint32_t *mip_pixels[MYGPU_TEXTURE_MAX_MIP_LEVELS];
    const uint8_t *mip_indices[MYGPU_TEXTURE_MAX_MIP_LEVELS];
};

struct mygpu_hw_scene {
    uint32_t clear_color;
    bool indexed_draw;
    bool model_space;
    bool texture_enabled;
    uint32_t vertex_count;
    uint32_t triangle_count;
    uint32_t vertex_capacity;
    uint32_t model_vertex_capacity;
    uint32_t primitive_capacity;
    uint32_t triangle_capacity;
    uint32_t texture_table_generation;
    uint32_t texture_resource_count;
    uint32_t texture_resource_capacity;
    uint32_t draw_count;
    uint32_t draw_capacity;
    struct mygpu_hw_texture_resource *texture_resources;
    struct mygpu_hw_vertex *vertices;
    struct mygpu_hw_primitive *primitives;
    struct mygpu_hw_triangle *triangles;
    struct mygpu_hw_model_vertex *model_vertices;
    struct mygpu_hw_draw *draws;
};

#define MYGPU_SUBMISSION_COMMAND_CAPACITY 512u

struct mygpu_submission_blob {
    uint8_t command[MYGPU_SUBMISSION_COMMAND_CAPACITY];
    size_t command_size;
    uint8_t *vertices;
    size_t vertex_size;
    uint8_t *indices;
    size_t index_size;
    uint8_t *texture_descriptors;
    size_t texture_descriptor_size;
    uint8_t *texture_data;
    size_t texture_size;
    uint64_t texture_signature;
    bool texture_cache_hit;
    bool texture_storage_borrowed;
};

struct mygpu_submission_texture_cache {
    uint8_t *descriptors;
    size_t descriptor_size;
    uint8_t *data;
    size_t data_size;
    uint64_t signature;
    bool fury_layout;
    bool valid;
};

int mygpu_build_relocatable_submission(
    const struct mygpu_hw_scene *scene,
    struct mygpu_submission_blob *submission);
int mygpu_build_relocatable_submission_scaled(
    const struct mygpu_hw_scene *scene, unsigned render_scale,
    struct mygpu_submission_blob *submission);
int mygpu_build_relocatable_submission_scaled_for_version(
    const struct mygpu_hw_scene *scene, unsigned render_scale,
    uint32_t raster_version, struct mygpu_submission_blob *submission);
int mygpu_build_relocatable_submission_scaled_for_version_cached(
    const struct mygpu_hw_scene *scene, unsigned render_scale,
    uint32_t raster_version,
    struct mygpu_submission_texture_cache *texture_cache,
    struct mygpu_submission_blob *submission);
void mygpu_submission_blob_destroy(struct mygpu_submission_blob *submission);
void mygpu_submission_texture_cache_destroy(
    struct mygpu_submission_texture_cache *cache);

void mygpu_hw_scene_init(struct mygpu_hw_scene *scene);
void mygpu_hw_scene_reset(struct mygpu_hw_scene *scene);
void mygpu_hw_scene_destroy(struct mygpu_hw_scene *scene);
int mygpu_hw_scene_reserve(struct mygpu_hw_scene *scene,
                           uint32_t vertex_capacity,
                           uint32_t triangle_capacity);
int mygpu_hw_scene_reserve_model(struct mygpu_hw_scene *scene,
                                 uint32_t vertex_capacity,
                                 uint32_t draw_capacity);

int mygpu_xdma_render_scene_to_ddr(const struct mygpu_xdma *xdma,
                                   uint64_t control_addr,
                                   uint64_t target_addr,
                                   const struct mygpu_hw_scene *scene,
                                   unsigned timeout_ms,
                                   bool log_once);
int mygpu_xdma_render_scene_to_ddr_timed(
    const struct mygpu_xdma *xdma, uint64_t control_addr,
    uint64_t target_addr, const struct mygpu_hw_scene *scene,
    unsigned timeout_ms, bool log_once,
    struct mygpu_xdma_render_stats *stats);
int mygpu_xdma_submit_scene_to_ddr(
    const struct mygpu_xdma *xdma, uint64_t control_addr,
    uint64_t target_addr, const struct mygpu_hw_scene *scene,
    unsigned timeout_ms, bool log_once, unsigned submission_slot,
    struct mygpu_xdma_render_fence *fence);
int mygpu_xdma_wait_render(const struct mygpu_xdma *xdma,
                           struct mygpu_xdma_render_fence *fence,
                           struct mygpu_xdma_render_stats *stats);

enum mygpu_matrix_mode {
    MYGPU_MODELVIEW,
    MYGPU_PROJECTION,
};

enum mygpu_matrix_name {
    MYGPU_MODELVIEW_MATRIX = 0x0ba6,
    MYGPU_PROJECTION_MATRIX = 0x0ba7,
};

enum mygpu_primitive {
    MYGPU_TRIANGLES,
    MYGPU_QUADS,
    MYGPU_TRIANGLE_STRIP,
    MYGPU_TRIANGLE_FAN,
    MYGPU_POLYGON,
};

enum mygpu_cap {
    MYGPU_ALPHA_TEST = 0x0bc0,
    MYGPU_BLEND = 0x0be2,
    MYGPU_DEPTH_TEST = 0x0b71,
    MYGPU_TEXTURE_2D = 0x0de1,
};

enum mygpu_compare_func {
    MYGPU_NEVER = 0x0200,
    MYGPU_LESS = 0x0201,
    MYGPU_EQUAL = 0x0202,
    MYGPU_LEQUAL = 0x0203,
    MYGPU_GREATER = 0x0204,
    MYGPU_NOTEQUAL = 0x0205,
    MYGPU_GEQUAL = 0x0206,
    MYGPU_ALWAYS = 0x0207,
};

enum mygpu_blend_factor {
    MYGPU_ZERO = 0,
    MYGPU_ONE = 1,
    MYGPU_SRC_ALPHA = 0x0302,
    MYGPU_ONE_MINUS_SRC_ALPHA = 0x0303,
    MYGPU_DST_COLOR = 0x0306,
    MYGPU_ONE_MINUS_SRC_COLOR = 0x0301,
};

enum mygpu_pixel_format {
    MYGPU_COLOR_INDEX = 0x1900,
    MYGPU_ALPHA = 0x1906,
    MYGPU_RGB = 0x1907,
    MYGPU_RGBA = 0x1908,
    MYGPU_LUMINANCE = 0x1909,
    MYGPU_INTENSITY = 0x8049,
};

enum mygpu_texture_env_target {
    MYGPU_TEXTURE_ENV = 0x2300,
};

enum mygpu_texture_env_parameter {
    MYGPU_TEXTURE_ENV_MODE = 0x2200,
};

enum mygpu_texture_env_mode {
    MYGPU_MODULATE = 0x2100,
    MYGPU_DECAL = 0x2101,
    MYGPU_TEXTURE_ENV_BLEND = 0x0be2,
    MYGPU_REPLACE = 0x1e01,
};

enum mygpu_pixel_type {
    MYGPU_UNSIGNED_BYTE = 0x1401,
};

enum mygpu_texture_parameter {
    MYGPU_TEXTURE_MAG_FILTER = 0x2800,
    MYGPU_TEXTURE_MIN_FILTER = 0x2801,
    MYGPU_TEXTURE_WRAP_S = 0x2802,
    MYGPU_TEXTURE_WRAP_T = 0x2803,
};

enum mygpu_texture_filter {
    MYGPU_NEAREST = 0x2600,
    MYGPU_LINEAR = 0x2601,
    MYGPU_NEAREST_MIPMAP_NEAREST = 0x2700,
    MYGPU_LINEAR_MIPMAP_NEAREST = 0x2701,
    MYGPU_NEAREST_MIPMAP_LINEAR = 0x2702,
    MYGPU_LINEAR_MIPMAP_LINEAR = 0x2703,
};

enum mygpu_texture_wrap {
    MYGPU_CLAMP = 0x2900,
    MYGPU_REPEAT = 0x2901,
    MYGPU_CLAMP_TO_EDGE = 0x812f,
};

enum mygpu_pixel_store_parameter {
    MYGPU_UNPACK_ROW_LENGTH = 0x0cf2,
};

struct mygpu_pipeline;

struct mygpu_pipeline *mygpu_pipeline_create(int width, int height);
void mygpu_pipeline_destroy(struct mygpu_pipeline *pipeline);
void mygpu_pipeline_bind_framebuffer(struct mygpu_pipeline *pipeline,
                                     const struct mygpu_framebuffer *fb);
void mygpu_viewport(struct mygpu_pipeline *pipeline, int x, int y,
                    int width, int height);
void mygpu_clear_color(struct mygpu_pipeline *pipeline,
                       uint8_t r, uint8_t g, uint8_t b);
void mygpu_clear_buffers(struct mygpu_pipeline *pipeline,
                         bool color, bool depth);
void mygpu_clear(struct mygpu_pipeline *pipeline);
void mygpu_matrix_mode(struct mygpu_pipeline *pipeline,
                       enum mygpu_matrix_mode mode);
void mygpu_load_identity(struct mygpu_pipeline *pipeline);
void mygpu_push_matrix(struct mygpu_pipeline *pipeline);
void mygpu_pop_matrix(struct mygpu_pipeline *pipeline);
void mygpu_load_matrixf(struct mygpu_pipeline *pipeline,
                        const float values[16]);
void mygpu_get_floatv(const struct mygpu_pipeline *pipeline,
                      enum mygpu_matrix_name name, float values[16]);
void mygpu_scalef(struct mygpu_pipeline *pipeline,
                  float x, float y, float z);
void mygpu_frustum(struct mygpu_pipeline *pipeline,
                   double left, double right, double bottom, double top,
                   double near_z, double far_z);
void mygpu_ortho(struct mygpu_pipeline *pipeline,
                 double left, double right, double bottom, double top,
                 double near_z, double far_z);
void mygpu_perspective(struct mygpu_pipeline *pipeline, float fovy_degrees,
                       float aspect, float near_z, float far_z);
void mygpu_look_at(struct mygpu_pipeline *pipeline,
                   float eye_x, float eye_y, float eye_z,
                   float center_x, float center_y, float center_z,
                   float up_x, float up_y, float up_z);
void mygpu_translatef(struct mygpu_pipeline *pipeline,
                      float x, float y, float z);
void mygpu_rotatef(struct mygpu_pipeline *pipeline, float degrees,
                   float x, float y, float z);
void mygpu_begin(struct mygpu_pipeline *pipeline, enum mygpu_primitive prim);
void mygpu_color4ub(struct mygpu_pipeline *pipeline,
                    uint8_t r, uint8_t g, uint8_t b, uint8_t a);
void mygpu_enable(struct mygpu_pipeline *pipeline, enum mygpu_cap cap);
void mygpu_disable(struct mygpu_pipeline *pipeline, enum mygpu_cap cap);
void mygpu_alpha_func(struct mygpu_pipeline *pipeline,
                      enum mygpu_compare_func func, float reference);
int mygpu_blend_func(struct mygpu_pipeline *pipeline,
                     enum mygpu_blend_factor src,
                     enum mygpu_blend_factor dst);
void mygpu_depth_func(struct mygpu_pipeline *pipeline,
                      enum mygpu_compare_func func);
void mygpu_depth_mask(struct mygpu_pipeline *pipeline, bool enable);
void mygpu_depth_range(struct mygpu_pipeline *pipeline,
                       double near_value, double far_value);
int mygpu_tex_envf(struct mygpu_pipeline *pipeline,
                   enum mygpu_texture_env_target target,
                   enum mygpu_texture_env_parameter pname,
                   enum mygpu_texture_env_mode mode);
void mygpu_tex_coord2f(struct mygpu_pipeline *pipeline, float u, float v);
int mygpu_gen_textures(struct mygpu_pipeline *pipeline, int count,
                       uint32_t *textures);
int mygpu_bind_texture(struct mygpu_pipeline *pipeline,
                       enum mygpu_cap target, uint32_t texture);
int mygpu_tex_parameterf(struct mygpu_pipeline *pipeline,
                         enum mygpu_cap target,
                         enum mygpu_texture_parameter pname, float value);
int mygpu_pixel_storei(struct mygpu_pipeline *pipeline,
                       enum mygpu_pixel_store_parameter pname, int value);
int mygpu_tex_image_2d(struct mygpu_pipeline *pipeline,
                       enum mygpu_cap target, int level,
                       int internal_format, int width, int height,
                       int border, enum mygpu_pixel_format format,
                       enum mygpu_pixel_type type, const void *pixels);
int mygpu_tex_image_2d_indexed8(
    struct mygpu_pipeline *pipeline, enum mygpu_cap target,
    int width, int height, int row_stride, const uint8_t *indices,
    const uint8_t *palette_rgba, int transparent_index);
int mygpu_tex_sub_image_2d(struct mygpu_pipeline *pipeline,
                           enum mygpu_cap target, int level,
                           int xoffset, int yoffset, int width, int height,
                           enum mygpu_pixel_format format,
                           enum mygpu_pixel_type type, const void *pixels);
int mygpu_generate_mipmap(struct mygpu_pipeline *pipeline,
                          enum mygpu_cap target);
void mygpu_vertex3f(struct mygpu_pipeline *pipeline,
                    float x, float y, float z);
void mygpu_end(struct mygpu_pipeline *pipeline);
int mygpu_pipeline_begin_scene_capture(struct mygpu_pipeline *pipeline,
                                       struct mygpu_hw_scene *scene);
/* Independent renderable copy of a live model-space capture. Texture data is
 * borrowed until the synchronous render returns. The caller destroys out. */
int mygpu_pipeline_snapshot_capture(struct mygpu_pipeline *pipeline,
                                    struct mygpu_hw_scene *out);
int mygpu_pipeline_end_scene_capture(struct mygpu_pipeline *pipeline);
int mygpu_pipeline_render_scene(struct mygpu_pipeline *pipeline,
                                const struct mygpu_hw_scene *scene);
int mygpu_pipeline_render_scene_scaled(struct mygpu_pipeline *pipeline,
                                       const struct mygpu_hw_scene *scene,
                                       unsigned render_scale);
/* Read-only snapshot of the existing software depth buffer, top-left first.
 * Output is signed window Z * 2^24, rounded as scene depth coordinates; clear
 * pixels become INT32_MAX. dst_count and dst_stride_pixels count int32_t words;
 * row padding is untouched. No allocation or rendering is performed.
 * Call after successful render_scene (or render_scene_scaled with scale 1).
 * Scale > 1 restores the old full-size depth buffer and cannot supply its new
 * frame's depth here. A freshly bound buffer must be cleared/rendered first.
 * Caller must serialize rendering and provide a separate writable dst buffer.
 * Returns 0, or -1 with errno; validation errors leave dst entirely untouched.
 */
int mygpu_pipeline_copy_depth_q24(const struct mygpu_pipeline *pipeline,
                                 int32_t *dst, size_t dst_count,
                                 size_t dst_stride_pixels);
void mygpu_pipeline_set_fragment_probe(
    struct mygpu_pipeline *pipeline,
    const struct mygpu_fragment_probe_request *request);
bool mygpu_pipeline_get_fragment_probe(
    const struct mygpu_pipeline *pipeline,
    struct mygpu_fragment_probe_result *result);
int mygpu_pipeline_begin_geometry_trace(struct mygpu_pipeline *pipeline,
                                        const char *path);
int mygpu_pipeline_begin_geometry_trace_scaled(struct mygpu_pipeline *pipeline,
                                               const char *path,
                                               unsigned render_scale);
int mygpu_pipeline_end_geometry_trace(struct mygpu_pipeline *pipeline);

void mygpu_draw_demo_triangle(struct mygpu_pipeline *pipeline);
void mygpu_draw_demo_cube(struct mygpu_pipeline *pipeline, float angle_degrees);
int mygpu_build_demo_triangle_scene(struct mygpu_hw_scene *scene,
                                    int width, int height);
int mygpu_build_demo_cube_scene(struct mygpu_hw_scene *scene,
                                int width, int height,
                                float angle_degrees);

#endif
