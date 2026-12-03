/* SPDX-License-Identifier: MIT */
#ifndef _UAPI_GROAD_DRM_H_
#define _UAPI_GROAD_DRM_H_

#include <drm/drm.h>

#if defined(__cplusplus)
extern "C" {
#endif

#define GROAD_DRM_UAPI_MAJOR 1u
#define GROAD_DRM_UAPI_MINOR 22u
#define GROAD_DRM_DRAW_MIN_MINOR 21u

#define GROAD_BO_SCANOUT        (1u << 0)
#define GROAD_BO_COMMAND        (1u << 1)
#define GROAD_BO_VERTEX         (1u << 2)
#define GROAD_BO_INDEX          (1u << 3)
#define GROAD_BO_TEXTURE_DESC   (1u << 4)
#define GROAD_BO_TEXTURE_DATA   (1u << 5)
#define GROAD_BO_GEOMETRY_TRACE (1u << 6)
#define GROAD_BO_VALID_FLAGS    ((1u << 7) - 1u)

#define GROAD_PARAM_UAPI_VERSION       0u
#define GROAD_PARAM_RASTER_VERSION     1u
#define GROAD_PARAM_CAPABILITIES       2u
#define GROAD_PARAM_MAX_WIDTH          3u
#define GROAD_PARAM_MAX_HEIGHT         4u
#define GROAD_PARAM_VRAM_TOTAL         5u
#define GROAD_PARAM_VRAM_AVAILABLE     6u

#define GROAD_CAP_GEM_DMA_BUF          (1ull << 0)
#define GROAD_CAP_SYNCOBJ               (1ull << 1)
#define GROAD_CAP_IMPLICIT_SYNC         (1ull << 2)
#define GROAD_CAP_DIRECT_HOST_TARGET    (1ull << 3)
#define GROAD_CAP_DIRECT_HOST_RESOURCES (1ull << 4)
#define GROAD_CAP_VRAM_RENDER_TARGET     (1ull << 5)
#define GROAD_CAP_VRAM_RESOURCES         (1ull << 6)
#define GROAD_CAP_JOB_PROFILING          (1ull << 7)
#define GROAD_CAP_VARIABLE_RENDER_TARGET (1ull << 8)
#define GROAD_CAP_GEOMETRY_TRACE          (1ull << 9)
#define GROAD_CAP_FRAGMENT_PROBE          (1ull << 10)
#define GROAD_CAP_HW_COUNTERS              (1ull << 11)
#define GROAD_CAP_DESCRIPTOR_TRACE         (1ull << 12)
/* Exact active heights, native raster size, larger private render slots. */
#define GROAD_CAP_NATIVE_RENDER_TARGET      (1ull << 13)
#define GROAD_CAP_VERTEX_LIGHTING            (1ull << 14)

#define GROAD_GEM_CPU_ACCESS_WRITE       (1u << 0)
#define GROAD_GEM_CPU_ACCESS_VALID_FLAGS GROAD_GEM_CPU_ACCESS_WRITE

/* Resource addresses in the command stream are offsets relocated by KMD. */
#define GROAD_EXEC_RELOCATABLE          (1u << 0)
#define GROAD_EXEC_CAPTURE_GEOMETRY     (1u << 1)
#define GROAD_EXEC_FRAGMENT_PROBE       (1u << 2)
#define GROAD_EXEC_COLLECT_STATS        (1u << 3)
#define GROAD_EXEC_CAPTURE_DESCRIPTORS  (1u << 4)
#define GROAD_EXEC_VALID_FLAGS          \
    (GROAD_EXEC_RELOCATABLE | GROAD_EXEC_CAPTURE_GEOMETRY | \
     GROAD_EXEC_FRAGMENT_PROBE | GROAD_EXEC_COLLECT_STATS | \
     GROAD_EXEC_CAPTURE_DESCRIPTORS)

#define GROAD_GEOMETRY_TRACE_MAGIC             0x52544747u /* "GGTR" */
#define GROAD_GEOMETRY_TRACE_VERSION           1u
#define GROAD_GEOMETRY_TRACE_MODEL_SPACE       (1u << 0)
#define GROAD_GEOMETRY_TRACE_VERTEX_STRIDE     32u
#define GROAD_GEOMETRY_TRACE_PRIMITIVE_STRIDE  16u
#define GROAD_GEOMETRY_TRACE_MAX_VERTICES      65536u
#define GROAD_GEOMETRY_TRACE_MAX_PRIMITIVES    262144u
#define GROAD_GEOMETRY_TRACE_HEADER_BYTES      0x00001000u
#define GROAD_GEOMETRY_TRACE_VERTEX_OFFSET     0x00001000u
#define GROAD_GEOMETRY_TRACE_PRIMITIVE_OFFSET  0x00201000u
#define GROAD_GEOMETRY_TRACE_BUFFER_BYTES      0x00601000u

/* Optional extension of the SAME geometry trace BO. Requires CAPTURE_GEOMETRY.
 * No EXEC layout change: geometry_trace_size selects the extended allocation.
 * Tables and setup are captured under hw_lock, before the output fence signals.
 * All offsets below are relative to the extension, not the geometry BO.
 */
#define GROAD_DESCRIPTOR_TRACE_MAGIC          0x53454447u /* "GDES" */
#define GROAD_DESCRIPTOR_TRACE_VERSION        1u
#define GROAD_DESCRIPTOR_TRACE_EXPECTED       (1u << 0)
#define GROAD_DESCRIPTOR_TRACE_BEFORE         (1u << 1)
#define GROAD_DESCRIPTOR_TRACE_AFTER          (1u << 2)
#define GROAD_DESCRIPTOR_TRACE_SETUP          (1u << 3)
#define GROAD_DESCRIPTOR_TRACE_ALL            15u
#define GROAD_DESCRIPTOR_TRACE_MAX_COUNT      4096u
#define GROAD_DESCRIPTOR_TRACE_STRIDE         16u
#define GROAD_DESCRIPTOR_TRACE_EXPECTED_OFFSET 0x00001000u
#define GROAD_DESCRIPTOR_TRACE_BEFORE_OFFSET  0x00011000u
#define GROAD_DESCRIPTOR_TRACE_AFTER_OFFSET   0x00021000u
#define GROAD_DESCRIPTOR_TRACE_SETUP_OFFSET   0x00031000u
#define GROAD_DESCRIPTOR_TRACE_SETUP_STRIDE   256u
#define GROAD_DESCRIPTOR_TRACE_BUFFER_BYTES   (GROAD_DESCRIPTOR_TRACE_SETUP_OFFSET + \
    GROAD_GEOMETRY_TRACE_MAX_PRIMITIVES * GROAD_DESCRIPTOR_TRACE_SETUP_STRIDE)
#define GROAD_GEOMETRY_DESCRIPTOR_BUFFER_BYTES (GROAD_GEOMETRY_TRACE_BUFFER_BYTES + \
    GROAD_DESCRIPTOR_TRACE_BUFFER_BYTES)

/* Finalized even on failure; flags identify fully captured regions only.
 * magic is published last. result is the job's negative errno or zero.
 * The on-disk .gdesc format is this header and its regions, little-endian.
 */
struct drm_groad_descriptor_trace {
    __u32 magic;
    __u16 version;
    __u16 header_size;
    __u32 flags;
    __s32 result;
    __u64 user_cookie;
    __u64 table_vram;
    __u64 texture_vram;
    __u32 descriptor_count;
    __u32 primitive_count;
    __u32 setup_bytes;
    __u32 raster_version;
    __u64 reserved;
};

/* Raw post-clipping geometry copied by KMD from the FPGA's DDR scratch. */
struct drm_groad_geometry_trace {
    __u32 magic;
    __u16 version;
    __u16 header_size;
    __u32 flags;
    __u32 vertex_count;
    __u32 primitive_count;
    __u32 vertex_stride;
    __u32 primitive_stride;
    __u32 reserved0;
    __u64 user_cookie;
    __u64 vertex_offset;
    __u64 primitive_offset;
    __u64 vertex_bytes;
    __u64 primitive_bytes;
    __u64 reserved[3];
};

struct drm_groad_get_param {
    __u32 param;
    __u32 pad;
    __u64 value;
};

struct drm_groad_gem_create {
    __u64 size;
    __u32 flags;
    __u32 handle;
};

struct drm_groad_gem_info {
    __u32 handle;
    __u32 flags;
    __u64 size;
    __u64 mmap_offset;
};

/*
 * CPU_PREP waits until the BO is no longer used by the GPU. CPU_FINI
 * publishes CPU writes and invalidates the BO's local-VRAM residency.
 */
struct drm_groad_gem_cpu_access {
    __u32 handle;
    __u32 flags;
    __u64 offset;
    __u64 size;
    __u32 timeout_ms;
    __u32 pad;
};

struct drm_groad_ctx_create {
    __u32 flags;
    __u32 id;
};

struct drm_groad_ctx_destroy {
    __u32 id;
    __u32 pad;
};

/*
 * One EXEC describes the fixed-pipeline command stream and the resource BOs
 * it references. All offsets are currently zero and sizes select the valid
 * prefix of each BO. The kernel validates and relocates the command stream;
 * userspace never supplies a host DMA address.
 */
struct drm_groad_exec {
    __u32 ctx_id;
    __u32 flags;

    __u32 command_handle;
    __u32 command_size;
    __u32 vertex_handle;
    __u32 vertex_size;
    __u32 index_handle;
    __u32 index_size;
    __u32 texture_desc_handle;
    __u32 texture_desc_size;
    __u32 texture_handle;
    __u32 texture_size;
    __u32 geometry_trace_handle;
    __u32 geometry_trace_size;

    __u32 target_handle;
    __u32 width;
    __u32 height;
    __u32 stride;
    __u64 target_offset;

    __u32 in_syncobj;
    __u32 out_syncobj;
    __u64 in_point;
    __u64 out_point;

    __u32 timeout_ms;
    __u32 pad;
    __u64 user_cookie;
    __u32 fragment_probe_x;
    __u32 fragment_probe_y;
};

#define GROAD_JOB_STATS_VALID_DEPENDENCY (1u << 0)
#define GROAD_JOB_STATS_VALID_UPLOAD     (1u << 1)
#define GROAD_JOB_STATS_VALID_HW         (1u << 2)
#define GROAD_JOB_STATS_VALID_HW_SPLIT   (1u << 3)
#define GROAD_JOB_STATS_VALID_C2H        (1u << 4)
#define GROAD_JOB_STATS_VALID_TOTAL      (1u << 5)
#define GROAD_JOB_STATS_VALID_QUEUE      (1u << 6)
#define GROAD_JOB_STATS_VALID_GEOMETRY   (1u << 7)
#define GROAD_JOB_STATS_VALID_FRAGMENT   (1u << 8)
#define GROAD_JOB_STATS_VALID_HW_COUNTERS (1u << 9)
#define GROAD_JOB_STATS_VALID_FLAGS      ((1u << 10) - 1u)

#define GROAD_HW_COUNTER_LANES 4u

/*
 * Per-job hardware counters. Most counters are reset by RTL for every frame.
 * KMD converts the remaining monotonic counters to wrapping per-job deltas
 * before exposing them here. Phase-active counters may overlap in time.
 */
struct drm_groad_hw_counters {
    __u32 raster_clock_hz;
    __u32 raster_lane_count;

    __u32 command_fetch_cycles;
    __u32 vertex_fetch_cycles;
    __u32 primitive_fetch_cycles;
    __u32 input_fetch_cycles;
    __u32 setup_cycles;
    __u32 bin_cycles;
    __u32 clear_cycles;
    __u32 tile_fetch_cycles;
    __u32 raster_cycles;
    __u32 write_cycles;
    __u32 axi_read_stall_cycles;
    __u32 axi_write_stall_cycles;
    __u32 renderer_mode;

    __u32 tile_list_write_count;
    __u32 small_tile_count;
    __u32 small_tile_entries;
    __u32 ddr_tile_flush_count;
    __u32 ddr_tile_fetch_count;
    __u32 tile_hist_le4;
    __u32 tile_hist_5_8;
    __u32 tile_hist_9_16;
    __u32 tile_hist_17_32;
    __u32 tile_hist_gt32;
    __u32 tile_nonempty_count;
    __u32 tile_entry_total;
    __u32 page_write_count;
    __u32 page_alloc_count;
    __u32 page_full_count;
    __u32 page_partial_count;

    __u32 lane_tiles[GROAD_HW_COUNTER_LANES];
    __u32 lane_done[GROAD_HW_COUNTER_LANES];
    __u32 lane_busy_cycles[GROAD_HW_COUNTER_LANES];
    __u32 lane_wait_tile_cycles[GROAD_HW_COUNTER_LANES];
    __u32 lane_wait_writeback_cycles[GROAD_HW_COUNTER_LANES];
    __u32 lane_read_grants[GROAD_HW_COUNTER_LANES];
    __u32 lane_write_grants[GROAD_HW_COUNTER_LANES];
    __u32 lane_raster_cycles[GROAD_HW_COUNTER_LANES];
    __u32 lane_writer_cycles[GROAD_HW_COUNTER_LANES];
    __u32 lane_aw_stall_cycles[GROAD_HW_COUNTER_LANES];
    __u32 lane_w_stall_cycles[GROAD_HW_COUNTER_LANES];
    __u32 lane_skipped_write_tiles[GROAD_HW_COUNTER_LANES];

    __u32 arb_wait_cycles;
    __u32 scheduler_max_outstanding;
    __u32 tiles_processed;
    __u32 empty_tiles;
    __u32 nonempty_tiles;
    __u32 fb_clear_bursts;
    __u32 fb_clear_beats;

    __u32 frontend_prefetch_requests;
    __u32 frontend_prefetch_hits;
    __u32 frontend_prefetch_misses;
    __u32 frontend_prefetch_completions;
    __u32 frontend_prefetch_busy_cycles;
    __u32 frontend_prefetch_wait_cycles;
    __u32 frontend_prefetch_ar_stall_cycles;
    __u32 frontend_prefetch_r_stall_cycles;
    __u32 frontend_vertex_cache_hits;
    __u32 frontend_vertex_cache_misses;

    __u32 texture_cache_hits;
    __u32 texture_cache_misses;
    __u32 texture_cache_fills;
    __u32 texture_cache_flushes;
    __u32 texture_l2_hits;
    __u32 texture_l2_misses;
    __u32 texture_l2_fills;
    __u32 texture_l2_flushes;
    __u32 texture_l2_mem_reads;
    __u32 texture_l2_bank_stalls;
    __u32 texture_l2_max_outstanding;
    __u32 texture_l2_parallel_cycles;

    __u32 setup_cache_hits;
    __u32 setup_cache_misses;
    __u32 setup_cache_fills;
    __u32 setup_cache_coalesced;

    __u32 perspective_requests;
    __u32 perspective_req_stall_cycles;
    __u32 perspective_rsp_wait_cycles;
    __u32 texture_requests;
    __u32 texture_req_stall_cycles;
    __u32 texture_rsp_wait_cycles;
    __u32 setup_req_stall_cycles;
    __u32 setup_rsp_wait_cycles;

    __u32 tile_prefetch_current_hits;
    __u32 tile_prefetch_next_hits;
    __u32 tile_prefetch_requests;
    __u32 tile_prefetch_completions;
    __u32 tile_prefetch_wait_cycles;

    __u32 geometry_total_cycles;
    __u32 geometry_vertex_read_cycles;
    __u32 geometry_transform_cycles;
    __u32 geometry_vertex_write_cycles;
    __u32 geometry_primitive_read_cycles;
    __u32 geometry_clip_cycles;
    __u32 geometry_primitive_write_cycles;
    __u32 geometry_axi_read_wait_cycles;
    __u32 geometry_axi_write_wait_cycles;
    __u32 geometry_vertex_cache_hits;
    __u32 geometry_vertex_cache_misses;
    __u32 geometry_axi_read_bursts;
    __u32 geometry_axi_write_bursts;

    __u32 texture_context_sum_cycles;
    __u32 texture_context_active_cycles;
    __u32 texture_context_parallel_cycles;
    __u32 texture_context_full_cycles;
    __u32 texture_context_max_inflight;

    __u32 texture_mshr_allocations;
    __u32 texture_mshr_coalesces;
    __u32 texture_hit_under_miss_cycles;
    __u32 texture_mshr_max_occupancy;
};

#define GROAD_FRAGMENT_STATUS_VALID          (1u << 0)
#define GROAD_FRAGMENT_STATUS_OUTPUT_ENABLED (1u << 1)
#define GROAD_FRAGMENT_STATUS_TEXTURED       (1u << 2)
#define GROAD_FRAGMENT_STATUS_PIXEL_SHIFT    8u
#define GROAD_FRAGMENT_STATUS_PIXEL_MASK     (3u << 8)
#define GROAD_FRAGMENT_STATUS_LANE_SHIFT     12u
#define GROAD_FRAGMENT_STATUS_LANE_MASK      (3u << 12)
#define GROAD_FRAGMENT_STATUS_CONFIGURED     (1u << 16)
#define GROAD_FRAGMENT_STATUS_TILE_DISPATCH  (1u << 17)
#define GROAD_FRAGMENT_STATUS_COORDINATE     (1u << 18)
#define GROAD_FRAGMENT_STATUS_BOUNDS_PASS    (1u << 19)
#define GROAD_FRAGMENT_STATUS_INV_W_PASS     (1u << 20)
#define GROAD_FRAGMENT_STATUS_COVERAGE_PASS  (1u << 21)
#define GROAD_FRAGMENT_STATUS_DEPTH_PASS     (1u << 22)
#define GROAD_FRAGMENT_STATUS_PERSPECTIVE    (1u << 23)
#define GROAD_FRAGMENT_STATUS_TEXTURE_RSP    (1u << 24)
#define GROAD_FRAGMENT_STATUS_FRAGMENT_OUT   (1u << 25)
#define GROAD_FRAGMENT_STATUS_TILE_WRITE     (1u << 26)
#define GROAD_FRAGMENT_STATUS_STAGE_MASK     (((1u << 11) - 1u) << 16)

#define GROAD_FRAGMENT_TEXTURE_MIP0_SHIFT       0u
#define GROAD_FRAGMENT_TEXTURE_MIP1_SHIFT       8u
#define GROAD_FRAGMENT_TEXTURE_LOD_FRAC_SHIFT  16u
#define GROAD_FRAGMENT_TEXTURE_BYTE_MASK       0xffu
#define GROAD_FRAGMENT_TEXTURE_LINEAR          (1u << 24)
#define GROAD_FRAGMENT_TEXTURE_MIP_BLEND       (1u << 25)
#define GROAD_FRAGMENT_TEXTURE_MAGNIFICATION   (1u << 26)
#define GROAD_FRAGMENT_TEXTURE_MIN_FILTER_SHIFT 27u
#define GROAD_FRAGMENT_TEXTURE_MIN_FILTER_MASK (7u << 27)
#define GROAD_FRAGMENT_TEXTURE_VALID           (1u << 31)

/*
 * Completed-job timings are looked up by the context and opaque cookie used
 * for EXEC. Times are KMD wall-clock nanoseconds. The HW split is valid only
 * when KMD observed the raster core enter its local-DDR present state.
 */
struct drm_groad_job_stats {
    __u32 ctx_id;
    __u32 flags;
    __u64 user_cookie;
    __s32 result;
    __u32 poll_count;
    __u64 queue_ns;
    __u64 dependency_ns;
    __u64 upload_ns;
    __u64 hw_ns;
    __u64 raster_ns;
    __u64 present_ns;
    __u64 c2h_ns;
    __u64 total_ns;
    __u32 clip_coord_saturations;
    __u32 uv_saturations;
    __u32 clip_distance_overflows;
    __u32 clip_attribute_overflows;
    __u32 clip_intersections;
    __u32 clipped_primitives;
    __u32 varying_saturations;
    __u32 pad2;
    __u32 fragment_status;
    __u32 fragment_triangle;
    __s32 fragment_u_over_w;
    __s32 fragment_v_over_w;
    __s32 fragment_inv_w;
    __s32 fragment_u;
    __s32 fragment_v;
    __u32 fragment_texel;
    __u32 fragment_primary;
    __u32 fragment_destination;
    __u32 fragment_final;
    __s32 fragment_depth;
    __u32 fragment_texture_debug;
    __u32 pad3;
    __u32 fragment_depth_reject_status;
    __u32 fragment_depth_reject_triangle;
    __u32 fragment_depth_reject_pipeline_state;
    __s32 fragment_depth_reject_incoming;
    __s32 fragment_depth_reject_stored;
    __u32 pad4;
    __u32 fragment_pipeline_state;
    __u32 fragment_texture_index;
    __s32 fragment_u_dx;
    __s32 fragment_u_dy;
    __s32 fragment_u_c;
    __s32 fragment_v_dx;
    __s32 fragment_v_dy;
    __s32 fragment_v_c;
    __u64 hw_cycles;
    struct drm_groad_hw_counters hw_counters;
    __u32 pad5; /* Preserve the tail padding of the 832-byte UAPI 1.20 struct. */
    /* Optional PIN1 passive ROP inputs, MMIO 0x5c0..0x5ff. Zero when absent.
     * Appended so older JOB_STATS ioctl sizes retain their original layout. */
    __u32 fragment_inputs[16];
};

/* RGBA vertex lighting, LIT1. Continuous operands are signed Q16.16.
 * Header offsets: flags 0 (bits 0..7 enable lights; bits 8..10 normalize,
 * local viewer, reverse normal), eye position 1, normal 4, scene ambient 7,
 * material diffuse RGBA 10, ambient 14, specular 17, emission 20, shininess 23.
 * Each enabled record: position 0, positional selector 3 (zero/directional,
 * nonzero/positional), ambient 4, diffuse 7, specular 10, spot direction 13,
 * cutoff cosine 16 (negative disables spot), spot exponent 17, attenuation
 * constant 18, linear 19, quadratic 20. Vectors are in xyz/rgb order.
 * The ioctl runs on the caller's context and returns ARGB8888 in rgba. */
#define GROAD_LIGHT_WORDS 224u
#define GROAD_LIGHT_HEADER_WORDS 24u
#define GROAD_LIGHT_RECORD_BASE 32u
#define GROAD_LIGHT_RECORD_STRIDE 24u
#define GROAD_LIGHT_RECORD_WORDS 21u
struct drm_groad_light_vertex {
    __u32 ctx_id;
    __u32 words[GROAD_LIGHT_WORDS];
    __u32 rgba;
};

#define DRM_GROAD_GET_PARAM     0x00
#define DRM_GROAD_GEM_CREATE    0x01
#define DRM_GROAD_GEM_INFO      0x02
#define DRM_GROAD_CTX_CREATE    0x03
#define DRM_GROAD_CTX_DESTROY   0x04
#define DRM_GROAD_EXEC          0x05
#define DRM_GROAD_GEM_CPU_PREP  0x06
#define DRM_GROAD_GEM_CPU_FINI  0x07
#define DRM_GROAD_JOB_STATS     0x08
#define DRM_GROAD_LIGHT_VERTEX  0x09

#define DRM_IOCTL_GROAD_GET_PARAM \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_GET_PARAM, \
             struct drm_groad_get_param)
#define DRM_IOCTL_GROAD_GEM_CREATE \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_GEM_CREATE, \
             struct drm_groad_gem_create)
#define DRM_IOCTL_GROAD_GEM_INFO \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_GEM_INFO, \
             struct drm_groad_gem_info)
#define DRM_IOCTL_GROAD_CTX_CREATE \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_CTX_CREATE, \
             struct drm_groad_ctx_create)
#define DRM_IOCTL_GROAD_CTX_DESTROY \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_CTX_DESTROY, \
             struct drm_groad_ctx_destroy)
#define DRM_IOCTL_GROAD_EXEC \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_EXEC, struct drm_groad_exec)
#define DRM_IOCTL_GROAD_GEM_CPU_PREP \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_GEM_CPU_PREP, \
             struct drm_groad_gem_cpu_access)
#define DRM_IOCTL_GROAD_GEM_CPU_FINI \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_GEM_CPU_FINI, \
             struct drm_groad_gem_cpu_access)
#define DRM_IOCTL_GROAD_JOB_STATS \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_JOB_STATS, \
             struct drm_groad_job_stats)

#define DRM_IOCTL_GROAD_LIGHT_VERTEX \
    DRM_IOWR(DRM_COMMAND_BASE + DRM_GROAD_LIGHT_VERTEX, \
             struct drm_groad_light_vertex)

#if defined(__cplusplus)
}
#endif

#endif
