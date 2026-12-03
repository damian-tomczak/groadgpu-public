// SPDX-License-Identifier: GPL-2.0

#include <linux/delay.h>
#include <linux/dma-fence-chain.h>
#include <linux/dma-mapping.h>
#include <linux/dma-resv.h>
#include <linux/idr.h>
#include <linux/io.h>
#include <linux/iosys-map.h>
#include <linux/jiffies.h>
#include <linux/ktime.h>
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/scatterlist.h>
#include <linux/unaligned.h>
#include <linux/workqueue.h>

#include <drm/drm_device.h>
#include <drm/drm_drv.h>
#include <drm/drm_file.h>
#include <drm/drm_gem.h>
#include <drm/drm_gem_dma_helper.h>
#include <drm/drm_gem_shmem_helper.h>
#include <drm/drm_ioctl.h>
#include <drm/drm_mm.h>
#include <drm/drm_prime.h>
#include <drm/drm_syncobj.h>
#include <drm/drm_vma_manager.h>
#include <drm/groad_drm.h>

#include "groad_drm.h"
#include "groad_raster_caps.h"
#include "groad_recovery.h"
#include "libxdma.h"
#include "xdma_mod.h"

#define GROAD_DRIVER_NAME "groad"
#define GROAD_DRIVER_DESC "GROADGPU render-only DRM driver"

#define GROAD_CONTROL_BAR_OFFSET 0x00010000u
#define GROAD_CONTROL_BAR_SIZE 0x00001000u
#define GROAD_DIAG_MAGIC_REG 0x000u
#define GROAD_DIAG_STATUS_REG 0x008u
#define GROAD_DIAG_MAGIC 0x47504435u
/* axi_lite_status_regs: link, DDR calibrated, XDMA resetn, clocks locked,
 * GPU resetn must be high; DDR UI reset (bit 5) must be low.
 */
#define GROAD_DIAG_READY_MASK 0x3fu
#define GROAD_DIAG_READY 0x1fu
#define GROAD_PM_TIMEOUT_MS 5000u
#define GROAD_REG_START 0x040u
#define GROAD_REG_LIGHT_BEGIN 0x180u
#define GROAD_REG_LIGHT_SUBMIT 0x190u
#define GROAD_REG_LIGHT_ID 0x1f0u
#define GROAD_REG_LIGHT_COMPLETE 0x1f4u
#define GROAD_REG_LIGHT_COLOR 0x1f8u
#define GROAD_REG_LIGHT_STATUS 0x1fcu
#define GROAD_REG_LIGHT_OPERANDS 0x800u
#define GROAD_LIGHT_MAGIC 0x4c495431u /* "LIT1" */
#define GROAD_LIGHT_TOKEN_MASK 0x7fffffffu
#define GROAD_LIGHT_TIMEOUT_NS (250ULL * NSEC_PER_MSEC)
#define GROAD_REG_MAGIC 0x050u
#define GROAD_REG_STATUS 0x060u
#define GROAD_REG_DONE_SEQ 0x064u
#define GROAD_REG_LAST_CYCLES_LO 0x068u
#define GROAD_REG_LAST_CYCLES_HI 0x06cu
#define GROAD_REG_VERSION 0x090u
#define GROAD_REG_DRAW_MODE 0x0a0u
#define GROAD_REG_COMMAND_LO 0x0c0u
#define GROAD_REG_COMMAND_HI 0x0d0u
#define GROAD_REG_COMMAND_SIZE 0x0e0u
#define GROAD_REG_DEBUG_STATE 0x0f0u
#define GROAD_REG_LANE_COUNT 0x1e0u
#define GROAD_REG_TILES_PROCESSED 0x2d0u
#define GROAD_REG_EMPTY_TILES 0x2e0u
#define GROAD_REG_NONEMPTY_TILES 0x2f0u
#define GROAD_REG_PHASE_BASE 0x300u
#define GROAD_REG_TILE_LIST_WRITES 0x380u
#define GROAD_REG_TILE_STATS_BASE 0x390u
#define GROAD_REG_TILE_HIST_BASE 0x3a0u
#define GROAD_REG_TILE_HIST_TAIL 0x3b0u
#define GROAD_REG_TILE_PAGE_BASE 0x3c0u
#define GROAD_REG_LANE01_BASE 0x3d0u
#define GROAD_REG_CLEAR_BASE 0x430u
#define GROAD_REG_FRONTEND_BASE 0x440u
#define GROAD_REG_VERTEX_CACHE_BASE 0x460u
#define GROAD_REG_LANE23_BASE 0x470u
#define GROAD_REG_TEXTURE_BASE 0x4d0u
#define GROAD_REG_SETUP_CACHE_BASE 0x5c0u
#define GROAD_REG_PIPELINE_STALL_BASE 0x5d0u
#define GROAD_REG_TILE_PREFETCH_BASE 0x5f0u
#define GROAD_REG_GEOMETRY_PERF_BASE 0x610u
#define GROAD_REG_TMU_CONTEXT_BASE 0x650u
#define GROAD_REG_TMU_MSHR_BASE 0x670u
#define GROAD_REG_CLIP_COORD_SATURATIONS 0x500u
#define GROAD_REG_UV_SATURATIONS 0x504u
#define GROAD_REG_CLIP_DISTANCE_OVERFLOWS 0x508u
#define GROAD_REG_CLIP_ATTRIBUTE_OVERFLOWS 0x50cu
#define GROAD_REG_CLIP_INTERSECTIONS 0x510u
#define GROAD_REG_CLIPPED_PRIMITIVES 0x514u
#define GROAD_REG_VARYING_SATURATIONS 0x518u
#define GROAD_REG_GEOMETRY_VERTEX_COUNT 0x51cu
#define GROAD_REG_GEOMETRY_PRIMITIVE_COUNT 0x520u
#define GROAD_REG_GEOMETRY_TRACE_CONFIG 0x524u
#define GROAD_REG_FRAGMENT_PROBE_CONFIG 0x530u
#define GROAD_REG_FRAGMENT_STATUS 0x540u
#define GROAD_REG_FRAGMENT_TRIANGLE 0x544u
#define GROAD_REG_FRAGMENT_U_OVER_W 0x548u
#define GROAD_REG_FRAGMENT_V_OVER_W 0x54cu
#define GROAD_REG_FRAGMENT_INV_W 0x550u
#define GROAD_REG_FRAGMENT_U 0x554u
#define GROAD_REG_FRAGMENT_V 0x558u
#define GROAD_REG_FRAGMENT_TEXEL 0x55cu
#define GROAD_REG_FRAGMENT_PRIMARY 0x560u
#define GROAD_REG_FRAGMENT_DESTINATION 0x564u
#define GROAD_REG_FRAGMENT_FINAL 0x568u
#define GROAD_REG_FRAGMENT_DEPTH 0x56cu
#define GROAD_REG_FRAGMENT_TEXTURE_DEBUG 0x570u
#define GROAD_REG_FRAGMENT_DEPTH_REJECT_STATUS 0x580u
#define GROAD_REG_FRAGMENT_DEPTH_REJECT_TRIANGLE 0x584u
#define GROAD_REG_FRAGMENT_DEPTH_REJECT_PIPELINE 0x588u
#define GROAD_REG_FRAGMENT_DEPTH_REJECT_INCOMING 0x58cu
#define GROAD_REG_FRAGMENT_DEPTH_REJECT_STORED 0x590u
#define GROAD_REG_FRAGMENT_PIPELINE_STATE 0x594u
#define GROAD_REG_FRAGMENT_TEXTURE_INDEX 0x598u
#define GROAD_REG_FRAGMENT_U_DX 0x59cu
#define GROAD_REG_FRAGMENT_U_DY 0x5a0u
#define GROAD_REG_FRAGMENT_U_C 0x5a4u
#define GROAD_REG_FRAGMENT_V_DX 0x5a8u
#define GROAD_REG_FRAGMENT_V_DY 0x5acu
#define GROAD_REG_FRAGMENT_V_C 0x5b0u
#define GROAD_RASTER_MAGIC 0x47505535u
#define GROAD_STABLE_RASTER_CLOCK_HZ 125000000u
#define GROAD_FURY_RASTER_CLOCK_HZ 400000000u
#define GROAD_DDR_READBACK_VERSION 0x000e0066u
#define GROAD_FRAGMENT_STATE_VERSION 0x000e0067u
#define GROAD_VARIABLE_TARGET_VERSION 0x000e0068u
#define GROAD_SIGNED_TEXCOORD_VERSION 0x000e006au
#define GROAD_GEOMETRY_DIAGNOSTICS_VERSION 0x000e006bu
#define GROAD_RASTER_GEOMETRY_TRACE_VERSION 0x000e006cu
#define GROAD_RASTER_GEOMETRY_TRACE_SINK_VERSION 0x000e008fu
#define GROAD_RASTER_GEOMETRY_TRACE_SINK_FURY_VERSION 0x000f0094u
#define GROAD_FRAGMENT_TEXTURE_PROBE_VERSION 0x000e0071u
#define GROAD_FRAGMENT_DEPTH_REJECT_PROBE_VERSION 0x000e0072u
#define GROAD_FRAGMENT_SETUP_PROBE_VERSION 0x000e0073u
#define GROAD_720P_VERSION 0x000e0075u
#define GROAD_SHARED_SETUP_CACHE_VERSION 0x000e0076u
#define GROAD_STALL_COUNTERS_VERSION 0x000e0079u
#define GROAD_TILE_PREFETCH_STATS_VERSION 0x000e007bu
#define GROAD_GEOMETRY_PERF_VERSION 0x000e007cu
#define GROAD_FOUR_CONTEXT_TMU_VERSION 0x000e0082u
#define GROAD_NONBLOCKING_L1_TMU_VERSION 0x000e0083u
#define GROAD_FURY_HALF_RES_REVISION 0x008au
#define GROAD_CMD_MAGIC 0x47504342u
#define GROAD_CMD_ABI_VERSION 0x00010009u

#define GROAD_CMD_END 0u
#define GROAD_CMD_SET_FRAMEBUFFER 1u
#define GROAD_CMD_CLEAR_COLOR 2u
#define GROAD_CMD_BIND_VERTEX_BUFFER 3u
#define GROAD_CMD_BIND_INDEX_BUFFER 4u
#define GROAD_CMD_DRAW_INDEXED 5u
#define GROAD_CMD_FENCE 6u
#define GROAD_CMD_BIND_TEXTURE_TABLE 7u
#define GROAD_CMD_SET_PRESENT_TARGET 8u

#define GROAD_VERTEX_SCREEN_XYZI32 1u
#define GROAD_VERTEX_MODEL_XYZ_Q16_16 2u
#define GROAD_INDEX_TRI16_COLOR32 4u
#define GROAD_INDEX_DRAW_ARRAYS_V1 5u
#define GROAD_DRAW_ARRAYS_BYTES 112u
#define GROAD_TEXTURE_DESCRIPTOR_V1 1u
#define GROAD_TEXTURE_DESCRIPTOR_BYTES 16u
#define GROAD_TEXTURE_TILE_WIDTH 4u
#define GROAD_TEXTURE_TILE_HEIGHT 4u
#define GROAD_TEXTURE_ARGB_TILE_BYTES 64u
#define GROAD_TEXTURE_INDEX_TILE_BYTES 16u
#define GROAD_TEXTURE_INDEX_PALETTE_BYTES 1024u
#define GROAD_TEXTURE_INDEX_FORMAT_BIT 0x8000u
#define GROAD_TEXTURE_IDENTITY_MASK 0x7fffu
#define GROAD_TEXTURE_MAX_LEVELS 16u
#define GROAD_PRIMITIVE_TEXTURE_ENABLE (1u << 0)
#define GROAD_PRIMITIVE_TEXTURE_INDEX_MASK 0x0000fff0u
#define GROAD_PRIMITIVE_TEXTURE_INDEX_SHIFT 4u
#define GROAD_PIPELINE_BLEND_MODE_SHIFT 12u
#define GROAD_PIPELINE_BLEND_MODE_MASK (7u << GROAD_PIPELINE_BLEND_MODE_SHIFT)
#define GROAD_PIPELINE_STATE_VALID_MASK 0x007fffffu
#define GROAD_PIPELINE_BLEND_MODE_MAX 3u

#define GROAD_LEGACY_FB_WIDTH 1024u
#define GROAD_LEGACY_FB_HEIGHT 512u
#define GROAD_720P_FB_WIDTH 1280u
#define GROAD_720P_FB_HEIGHT 720u
#define GROAD_FB_WIDTH GROAD_NATIVE_TARGET_WIDTH
#define GROAD_FB_HEIGHT GROAD_NATIVE_TARGET_HEIGHT
#define GROAD_FB_STRIDE (GROAD_FB_WIDTH * 4u)
#define GROAD_FB_BYTES (GROAD_FB_STRIDE * GROAD_FB_HEIGHT)
#define GROAD_FURY_RENDER_WIDTH 640u
#define GROAD_FURY_RENDER_ACTIVE_HEIGHT 360u
#define GROAD_FURY_RENDER_HEIGHT 368u
#define GROAD_FURY_RENDER_STRIDE (GROAD_FURY_RENDER_WIDTH * 4u)
#define GROAD_VRAM_FRAMEBUFFER0 0x000000008f000000ull
#define GROAD_VRAM_FRAMEBUFFER1 0x000000008f400000ull
/* Native 1600x912 backing stores need 8 MiB slots. Both end before the
 * command/geometry scratch area at 0x90400000 and 0x90a00000. */
#define GROAD_VRAM_NATIVE_FRAMEBUFFER1 0x000000008f800000ull
#define GROAD_GEOMETRY_VERTEX_BASE 0x0000000090a00000ull
#define GROAD_GEOMETRY_PRIMITIVE_BASE 0x0000000090c00000ull
/*
 * Geometry output and the worst supported 65536-vertex raster scratch stay
 * below 0xc0000000.  Keep the historical high upload aperture above
 * 0xff000000 out of the managed heap as well.
 */
#define GROAD_VRAM_HEAP_START 0x00000000c0000000ull
#define GROAD_VRAM_HEAP_END 0x00000000ff000000ull
#define GROAD_VRAM_HEAP_SIZE (GROAD_VRAM_HEAP_END - GROAD_VRAM_HEAP_START)
#define GROAD_VRAM_ALIGNMENT 4096u
#define GROAD_MAX_COMMAND_BYTES 4096u
#define GROAD_MAX_SCANOUT_BYTES (8u * 1024u * 1024u)
#define GROAD_MAX_VERTEX_BYTES 0x000f0000u
#define GROAD_MAX_INDEX_BYTES 0x00080000u
#define GROAD_MAX_TEXTURE_DESC_BYTES 0x00080000u
#define GROAD_MAX_TEXTURE_BYTES 0x00a00000u
#define GROAD_VRAM_UPLOAD_BOUNCE_BYTES (256u * 1024u)
#define GROAD_MAX_TIMEOUT_MS 120000u
#define GROAD_GEOMETRY_TRACE_BOUNCE_BYTES (256u * 1024u)
#define GROAD_JOB_STATS_HISTORY_SIZE 64u
#define GROAD_RENDER_STATE_MASK 0x3fu
#define GROAD_RENDER_STATE_PRESENT_START 49u
#define GROAD_RENDER_STATE_PRESENT_WAIT 50u

struct groad_job_stats_entry {
	struct drm_groad_job_stats stats;
	bool valid;
};

struct groad_context {
	struct kref refcount;
	spinlock_t stats_lock;
	struct groad_job_stats_entry stats[GROAD_JOB_STATS_HISTORY_SIZE];
	u32 stats_next;
	u32 stats_count;
	u32 id;
	u64 recovery_epoch;
	bool cancelled;
};

struct groad_gem_object {
	union {
		struct drm_gem_object base;
		struct drm_gem_dma_object dma;
		struct drm_gem_shmem_object shmem;
	};
	struct drm_mm_node vram_node;
	atomic64_t content_seq;
	atomic64_t resident_seq;
	u64 resident_epoch;
	u64 object_id;
	u32 flags;
	bool vram_allocated;
	bool shmem_backed;
};

struct groad_texture_cache_binding {
	u64 texture_object_id;
	u64 descriptor_object_id;
	u64 texture_content_seq;
	u64 descriptor_content_seq;
	u64 texture_vram;
	u64 descriptor_vram;
	u32 logical_generation;
	u32 hardware_epoch;
	bool valid;
};

struct groad_file {
	struct mutex lock;
	struct idr contexts;
};

struct groad_fence {
	struct dma_fence base;
	spinlock_t lock;
};

struct groad_dma_buffer {
	struct list_head entry;
	void *cpu;
	dma_addr_t dma;
	size_t size;
	bool in_flight;
};

struct groad_drm_device {
	struct drm_device drm;
	struct xdma_pci_dev *xpdev;
	struct workqueue_struct *wq;
	struct mutex submit_lock;
	struct mutex hw_lock;
	struct mutex vram_lock;
	struct mutex dma_buffers_lock;
	struct list_head dma_buffers;
	struct list_head quarantined_jobs;
	atomic64_t recovery_epoch;
	bool recovering;
	bool wedged;
	bool stopping;
	/* Reject new/queued work while allowing an active job to retire normally. */
	bool suspending;
	u32 pm_raster_version;
	u32 light_token; /* serialized with hw_lock */
	bool dma_uncertain;
	bool quarantine_module_pin;
	bool fault_snapshot_valid;
	u32 fault_status;
	u32 fault_seq;
	u64 fault_cookie;
	int fault_error;
	struct drm_mm vram_mm;
	atomic64_t vram_used;
	atomic64_t object_seq;
	u64 fence_context;
	atomic64_t fence_seqno;
	atomic_t vram_slot;
	struct groad_texture_cache_binding texture_cache_binding;
	u32 texture_cache_epoch;
	u8 __iomem *user_bar;
	resource_size_t user_bar_size;
	bool registered;
	bool vram_initialized;
};

struct groad_job {
	struct work_struct work;
	struct list_head quarantine_entry;
	struct groad_drm_device *gdev;
	struct groad_context *ctx;
	struct drm_gem_object *command;
	struct drm_gem_object *vertex;
	struct drm_gem_object *index;
	struct drm_gem_object *texture_desc;
	struct drm_gem_object *texture;
	struct drm_gem_object *geometry_trace;
	struct drm_gem_object *target;
	struct dma_fence *in_fence;
	struct dma_fence **implicit_fences;
	unsigned int implicit_fence_count;
	struct groad_fence *out_fence;
	void *command_cpu;
	dma_addr_t command_dma;
	void *texture_desc_cpu;
	dma_addr_t texture_desc_dma;
	u32 command_size;
	u32 vertex_size;
	u32 index_size;
	u32 texture_desc_size;
	u32 texture_size;
	u32 geometry_trace_size;
	bool capture_descriptors;
	u32 width;
	u32 height;
	u32 stride;
	u32 frame_bytes;
	u32 timeout_ms;
	u64 target_offset;
	u64 user_cookie;
	u64 queued_ns;
	bool texture_cache_bound;
	bool model_geometry_mode;
	bool collect_stats;
	bool quarantine;
	bool fragment_probe_enabled;
	bool fragment_probe_config_verified;
	u16 fragment_probe_x;
	u16 fragment_probe_y;
	struct drm_groad_job_stats stats;
};

static inline struct groad_drm_device *to_groad(struct drm_device *drm)
{
	return container_of(drm, struct groad_drm_device, drm);
}

static inline struct groad_gem_object *to_groad_gem(
	struct drm_gem_object *object)
{
	return container_of(object, struct groad_gem_object, base);
}

static int groad_context_status(struct groad_drm_device *gdev,
				struct groad_context *ctx)
{
	switch (groad_context_health(READ_ONCE(gdev->stopping) ||
		READ_ONCE(gdev->suspending),
		READ_ONCE(gdev->wedged), READ_ONCE(gdev->recovering),
		READ_ONCE(ctx->cancelled), atomic64_read(&gdev->recovery_epoch),
		ctx->recovery_epoch)) {
	case GROAD_CONTEXT_OFFLINE:
		return -ENODEV;
	case GROAD_CONTEXT_LOST:
		return -EIO;
	case GROAD_CONTEXT_CANCELLED:
		return -ECANCELED;
	default:
		return 0;
	}
}

/* Track coherent scratch allocations before DMA, so error cleanup never has
 * to allocate memory in order to keep an uncertain transfer's buffer alive.
 */
static void *groad_dma_alloc(struct groad_drm_device *gdev, size_t size,
			    dma_addr_t *dma, gfp_t flags)
{
	struct groad_dma_buffer *buffer = kzalloc(sizeof(*buffer), flags);

	if (!buffer)
		return NULL;
	buffer->cpu = dma_alloc_coherent(gdev->drm.dev, size, dma, flags);
	if (!buffer->cpu) {
		kfree(buffer);
		return NULL;
	}
	buffer->dma = *dma;
	buffer->size = size;
	mutex_lock(&gdev->dma_buffers_lock);
	list_add_tail(&buffer->entry, &gdev->dma_buffers);
	mutex_unlock(&gdev->dma_buffers_lock);
	return buffer->cpu;
}

static void groad_dma_free(struct groad_drm_device *gdev, size_t size,
			   void *cpu, dma_addr_t dma)
{
	struct groad_dma_buffer *buffer;

	mutex_lock(&gdev->dma_buffers_lock);
	list_for_each_entry(buffer, &gdev->dma_buffers, entry) {
		if (buffer->cpu != cpu)
			continue;
		if (!buffer->in_flight || !READ_ONCE(gdev->dma_uncertain)) {
			list_del(&buffer->entry);
			dma_free_coherent(gdev->drm.dev, buffer->size,
					  buffer->cpu, buffer->dma);
			kfree(buffer);
		}
		mutex_unlock(&gdev->dma_buffers_lock);
		return;
	}
	mutex_unlock(&gdev->dma_buffers_lock);
	WARN_ON_ONCE(1);
}

static void groad_dma_in_flight(struct groad_drm_device *gdev,
				dma_addr_t dma, bool in_flight)
{
	struct groad_dma_buffer *buffer;

	mutex_lock(&gdev->dma_buffers_lock);
	list_for_each_entry(buffer, &gdev->dma_buffers, entry) {
		if (dma >= buffer->dma && dma - buffer->dma < buffer->size) {
			buffer->in_flight = in_flight;
			break;
		}
	}
	mutex_unlock(&gdev->dma_buffers_lock);
}

/* Called under hw_lock. A renderer reset cannot recover XDMA transactions. */
static void groad_dma_failed(struct groad_drm_device *gdev)
{
	WRITE_ONCE(gdev->dma_uncertain, true);
	WRITE_ONCE(gdev->wedged, true);
	atomic64_inc(&gdev->recovery_epoch);
	gdev->texture_cache_binding.valid = false;
}

static struct drm_gem_object *groad_gem_create_object(
	struct drm_device *drm, size_t size)
{
	struct groad_drm_device *gdev = to_groad(drm);
	struct groad_gem_object *object;

	object = kzalloc(sizeof(*object), GFP_KERNEL);
	if (!object)
		return ERR_PTR(-ENOMEM);
	atomic64_set(&object->content_seq, 1);
	atomic64_set(&object->resident_seq, 0);
	object->object_id = atomic64_inc_return(&gdev->object_seq);
	return &object->base;
}

static bool groad_bo_uses_vram(u32 flags)
{
	return flags == GROAD_BO_SCANOUT || flags == GROAD_BO_COMMAND ||
	       flags == GROAD_BO_VERTEX ||
	       flags == GROAD_BO_INDEX || flags == GROAD_BO_TEXTURE_DESC ||
	       flags == GROAD_BO_TEXTURE_DATA;
}

static int groad_gem_alloc_vram(struct groad_drm_device *gdev,
				struct groad_gem_object *object, u64 size)
{
	u64 aligned_size = ALIGN(size, GROAD_VRAM_ALIGNMENT);
	int ret;

	if (!groad_bo_uses_vram(object->flags))
		return 0;
	if (!aligned_size || aligned_size > GROAD_VRAM_HEAP_SIZE)
		return -EINVAL;

	mutex_lock(&gdev->vram_lock);
	ret = drm_mm_insert_node_generic(&gdev->vram_mm, &object->vram_node,
					 aligned_size, GROAD_VRAM_ALIGNMENT, 0,
					 DRM_MM_INSERT_BEST);
	if (!ret) {
		object->vram_allocated = true;
		atomic64_add(aligned_size, &gdev->vram_used);
	}
	mutex_unlock(&gdev->vram_lock);
	return ret;
}

static void groad_gem_object_free(struct drm_gem_object *base)
{
	struct groad_gem_object *object = to_groad_gem(base);
	struct groad_drm_device *gdev = to_groad(base->dev);

	if (object->vram_allocated) {
		mutex_lock(&gdev->vram_lock);
		atomic64_sub(object->vram_node.size, &gdev->vram_used);
		drm_mm_remove_node(&object->vram_node);
		object->vram_allocated = false;
		mutex_unlock(&gdev->vram_lock);
	}
	if (object->shmem_backed) {
		drm_gem_shmem_free(&object->shmem);
		return;
	}
	drm_gem_dma_object_free(base);
}

static const struct drm_gem_object_funcs groad_gem_object_funcs = {
	.free = groad_gem_object_free,
	.print_info = drm_gem_dma_object_print_info,
	.get_sg_table = drm_gem_dma_object_get_sg_table,
	.vmap = drm_gem_dma_object_vmap,
	.mmap = drm_gem_dma_object_mmap,
	.vm_ops = &drm_gem_dma_vm_ops,
};

static const struct drm_gem_object_funcs groad_shmem_gem_object_funcs = {
	.free = groad_gem_object_free,
	.print_info = drm_gem_shmem_object_print_info,
	.pin = drm_gem_shmem_object_pin,
	.unpin = drm_gem_shmem_object_unpin,
	.get_sg_table = drm_gem_shmem_object_get_sg_table,
	.vmap = drm_gem_shmem_object_vmap,
	.vunmap = drm_gem_shmem_object_vunmap,
	.mmap = drm_gem_shmem_object_mmap,
	.vm_ops = &drm_gem_shmem_vm_ops,
};

static const char *groad_fence_get_driver_name(struct dma_fence *fence)
{
	return GROAD_DRIVER_NAME;
}

static const char *groad_fence_get_timeline_name(struct dma_fence *fence)
{
	return "groad-render";
}

static void groad_fence_release(struct dma_fence *fence)
{
	struct groad_fence *groad_fence =
		container_of(fence, struct groad_fence, base);

	kfree_rcu(groad_fence, base.rcu);
}

static const struct dma_fence_ops groad_fence_ops = {
	.get_driver_name = groad_fence_get_driver_name,
	.get_timeline_name = groad_fence_get_timeline_name,
	.release = groad_fence_release,
};

static struct groad_fence *groad_fence_create(struct groad_drm_device *gdev)
{
	struct groad_fence *fence;

	fence = kzalloc(sizeof(*fence), GFP_KERNEL);
	if (!fence)
		return NULL;

	spin_lock_init(&fence->lock);
	dma_fence_init(&fence->base, &groad_fence_ops, &fence->lock,
		       gdev->fence_context,
		       atomic64_inc_return(&gdev->fence_seqno));
	return fence;
}

static void groad_context_release(struct kref *ref)
{
	struct groad_context *ctx = container_of(ref, struct groad_context,
						 refcount);

	kfree(ctx);
}

static void groad_context_put(struct groad_context *ctx)
{
	if (ctx)
		kref_put(&ctx->refcount, groad_context_release);
}

static void groad_context_store_job_stats(
	struct groad_context *ctx, const struct drm_groad_job_stats *stats)
{
	struct groad_job_stats_entry *entry;
	unsigned long irq_flags;
	u32 slot;

	spin_lock_irqsave(&ctx->stats_lock, irq_flags);
	slot = ctx->stats_next % GROAD_JOB_STATS_HISTORY_SIZE;
	ctx->stats_next++;
	if (ctx->stats_count < GROAD_JOB_STATS_HISTORY_SIZE)
		ctx->stats_count++;
	entry = &ctx->stats[slot];
	entry->stats = *stats;
	entry->valid = true;
	spin_unlock_irqrestore(&ctx->stats_lock, irq_flags);
}

static int groad_context_lookup_job_stats(
	struct groad_context *ctx, u64 user_cookie,
	struct drm_groad_job_stats *stats)
{
	unsigned long irq_flags;
	u32 count;
	u32 i;
	int ret = -ENOENT;

	spin_lock_irqsave(&ctx->stats_lock, irq_flags);
	count = ctx->stats_count;
	for (i = 0; i < count; ++i) {
		u32 slot = (ctx->stats_next - 1u - i) %
			GROAD_JOB_STATS_HISTORY_SIZE;
		struct groad_job_stats_entry *entry = &ctx->stats[slot];

		if (entry->valid && entry->stats.user_cookie == user_cookie) {
			*stats = entry->stats;
			ret = 0;
			break;
		}
	}
	spin_unlock_irqrestore(&ctx->stats_lock, irq_flags);
	return ret;
}

static int groad_dma_object_address(struct drm_gem_object *object,
				    u64 offset, u64 size, u64 *address)
{
	struct drm_gem_dma_object *dma_obj;
	u64 base;

	if (!object || !address || object->import_attach ||
	    offset > object->size || size > object->size - offset)
		return -EINVAL;

	dma_obj = to_drm_gem_dma_obj(object);
	base = (u64)dma_obj->dma_addr;
	if (base > U64_MAX - offset)
		return -ERANGE;
	*address = base + offset;
	return 0;
}

static int groad_vram_object_address(struct drm_gem_object *base,
				      u64 offset, u64 size, u64 *address)
{
	struct groad_gem_object *object;

	if (!base || !address || offset > base->size || size > base->size - offset)
		return -EINVAL;
	object = to_groad_gem(base);
	if (!object->vram_allocated || offset > object->vram_node.size ||
	    size > object->vram_node.size - offset)
		return -ENOSPC;
	*address = object->vram_node.start + offset;
	return 0;
}

static void groad_init_exact_dma_sg(struct sg_table *table,
				    struct scatterlist *entry,
				    dma_addr_t dma_address, u32 size)
{
	memset(table, 0, sizeof(*table));
	sg_init_table(entry, 1);
	entry->length = size;
	sg_dma_address(entry) = dma_address;
	sg_dma_len(entry) = size;
	table->sgl = entry;
	table->nents = 1;
	table->orig_nents = 1;
}

static int groad_h2c_upload(struct groad_drm_device *gdev, void *source_cpu,
			    dma_addr_t source_dma, u64 destination_vram,
			    u32 size, u32 timeout_ms)
{
	struct scatterlist entry;
	struct sg_table table;
	ssize_t transferred;
	int ret;

	if (gdev && READ_ONCE(gdev->stopping))
		return -ENODEV;
	if (!gdev || !gdev->xpdev || !gdev->xpdev->xdev || !source_cpu || !size ||
	    destination_vram < GROAD_VRAM_HEAP_START ||
	    destination_vram > GROAD_VRAM_HEAP_END - size)
		return -EINVAL;

	groad_init_exact_dma_sg(&table, &entry, source_dma, size);
	dma_wmb();
	groad_dma_in_flight(gdev, source_dma, true);
	transferred = xdma_xfer_submit(gdev->xpdev->xdev, 0, true,
				       destination_vram, &table, true,
				       timeout_ms);
	if (transferred == size) {
		groad_dma_in_flight(gdev, source_dma, false);
		return 0;
	}
	groad_dma_failed(gdev);
	ret = transferred < 0 ? (int)transferred : -EIO;
	dev_err(gdev->drm.dev,
		"GROAD VRAM upload failed: src=%pad dst=0x%llx bytes=%u transferred=%zd ret=%d\n",
		&source_dma, destination_vram, size, transferred, ret);
	return ret;
}

static int groad_h2c_upload_bounced(struct groad_drm_device *gdev,
				     const void *source, u64 destination_vram,
				     u32 size, u32 timeout_ms)
{
	void *bounce_cpu = NULL;
	dma_addr_t bounce_dma = 0;
	u32 bounce_size;
	u32 offset = 0;
	int ret = 0;

	if (!gdev || !source || !size)
		return -EINVAL;

	for (bounce_size = GROAD_VRAM_UPLOAD_BOUNCE_BYTES;
	     bounce_size >= PAGE_SIZE; bounce_size >>= 1) {
		bounce_cpu = groad_dma_alloc(gdev, bounce_size,
						&bounce_dma,
						GFP_KERNEL | __GFP_NOWARN);
		if (bounce_cpu)
			break;
	}
	if (!bounce_cpu)
		return -ENOMEM;

	while (offset < size) {
		u32 chunk = min_t(u32, size - offset, bounce_size);

		memcpy(bounce_cpu, (const u8 *)source + offset, chunk);
		ret = groad_h2c_upload(gdev, bounce_cpu, bounce_dma,
				       destination_vram + offset, chunk,
				       timeout_ms);
		if (ret)
			break;
		offset += chunk;
	}

	groad_dma_free(gdev, bounce_size, bounce_cpu, bounce_dma);
	return ret;
}

static int groad_c2h_download_exact(struct groad_drm_device *gdev,
				    void *destination_cpu,
				    dma_addr_t destination_dma, u64 source,
				    u32 size, u32 timeout_ms)
{
	struct scatterlist entry;
	struct sg_table table;
	ssize_t transferred;
	int ret;

	if (gdev && READ_ONCE(gdev->stopping))
		return -ENODEV;
	if (!gdev || !gdev->xpdev || !gdev->xpdev->xdev ||
	    !destination_cpu || !size)
		return -EINVAL;

	groad_init_exact_dma_sg(&table, &entry, destination_dma, size);
	groad_dma_in_flight(gdev, destination_dma, true);
	transferred = xdma_xfer_submit(gdev->xpdev->xdev, 0, false,
				       source, &table, true, timeout_ms);
	if (transferred == size) {
		groad_dma_in_flight(gdev, destination_dma, false);
		dma_rmb();
		return 0;
	}
	groad_dma_failed(gdev);
	ret = transferred < 0 ? (int)transferred : -EIO;
	dev_err(gdev->drm.dev,
		"GROAD readback failed: src=0x%llx dst=%pad bytes=%u transferred=%zd ret=%d\n",
		source, &destination_dma, size, transferred, ret);
	return ret;
}

static int groad_c2h_download(struct groad_drm_device *gdev,
			      void *destination_cpu,
			      dma_addr_t destination_dma, u64 source_vram,
			      u32 size, u32 timeout_ms)
{
	if (!size || source_vram < GROAD_VRAM_HEAP_START ||
	    source_vram > GROAD_VRAM_HEAP_END - size)
		return -EINVAL;
	return groad_c2h_download_exact(gdev, destination_cpu, destination_dma,
					source_vram, size, timeout_ms);
}

static int groad_c2h_download_bounced(struct groad_drm_device *gdev,
				      void *destination, u64 source, u32 size,
				      void *bounce_cpu, dma_addr_t bounce_dma,
				      u32 bounce_size, u32 timeout_ms)
{
	u32 offset = 0;
	int ret;

	if (!destination || !bounce_cpu || !bounce_size)
		return -EINVAL;

	while (offset < size) {
		u32 chunk = min_t(u32, size - offset, bounce_size);

		ret = groad_c2h_download_exact(gdev, bounce_cpu, bounce_dma,
					       source + offset, chunk, timeout_ms);
		if (ret)
			return ret;
		memcpy((u8 *)destination + offset, bounce_cpu, chunk);
		offset += chunk;
	}
	return 0;
}

static int groad_upload_object_if_dirty(struct groad_job *job,
					struct drm_gem_object *base,
					u32 size)
{
	struct groad_gem_object *object = to_groad_gem(base);
	struct iosys_map map = IOSYS_MAP_INIT_VADDR(NULL);
	u64 content_seq = atomic64_read(&object->content_seq);
	int ret;

	if (!object->vram_allocated || size > object->vram_node.size)
		return -ENOSPC;
	if (object->resident_epoch == atomic64_read(&job->gdev->recovery_epoch) &&
	    atomic64_read(&object->resident_seq) == content_seq)
		return 0;
	if (object->shmem_backed) {
		ret = drm_gem_vmap(base, &map);
		if (ret)
			return ret;
		if (map.is_iomem) {
			ret = -EINVAL;
		} else {
			ret = groad_h2c_upload_bounced(job->gdev, map.vaddr,
					object->vram_node.start, size,
					job->timeout_ms);
		}
		drm_gem_vunmap(base, &map);
	} else {
		struct drm_gem_dma_object *dma_object =
			to_drm_gem_dma_obj(base);

		ret = groad_h2c_upload(job->gdev, dma_object->vaddr,
				       dma_object->dma_addr,
				       object->vram_node.start, size,
				       job->timeout_ms);
	}
	if (!ret) {
		atomic64_set(&object->resident_seq, content_seq);
		object->resident_epoch = atomic64_read(&job->gdev->recovery_epoch);
	}
	return ret;
}

static int groad_control_read_u32(struct groad_drm_device *gdev, u32 reg,
				  u32 *value)
{
	if (!gdev || !gdev->user_bar || !value ||
	    reg > GROAD_CONTROL_BAR_SIZE - sizeof(*value))
		return -EINVAL;
	if (READ_ONCE(gdev->stopping))
		return -ENODEV;
	*value = ioread32(gdev->user_bar + GROAD_CONTROL_BAR_OFFSET + reg);
	return 0;
}

static int groad_control_write_u32(struct groad_drm_device *gdev, u32 reg,
				   u32 value)
{
	if (!gdev || !gdev->user_bar ||
	    reg > GROAD_CONTROL_BAR_SIZE - sizeof(value))
		return -EINVAL;
	if (READ_ONCE(gdev->stopping))
		return -ENODEV;
	iowrite32(value, gdev->user_bar + GROAD_CONTROL_BAR_OFFSET + reg);
	return 0;
}

static unsigned int groad_recovery_read(void *opaque, unsigned int reg)
{
	struct groad_drm_device *gdev = opaque;

	if (READ_ONCE(gdev->stopping))
		return ~0u;
	return ioread32(gdev->user_bar + reg);
}

static void groad_recovery_write(void *opaque, unsigned int reg,
				 unsigned int value)
{
	struct groad_drm_device *gdev = opaque;

	if (!READ_ONCE(gdev->stopping))
		iowrite32(value, gdev->user_bar + reg);
}

static unsigned long long groad_recovery_milliseconds(void *opaque)
{
	return ktime_get_ns() / NSEC_PER_MSEC;
}

static void groad_recovery_wait(void *opaque)
{
	usleep_range(500, 1000);
}

/* hw_lock serializes the entire reset with rendering and DMA. Hardware owns
 * AXI draining/isolation; resetting a master while a response is outstanding
 * without that boundary would strand the shared DDR interconnect.
 */
static bool groad_recover_renderer(struct groad_job *job, int error,
				   u32 status, u32 seq)
{
	static const struct groad_recovery_io io = {
		.read = groad_recovery_read,
		.write = groad_recovery_write,
		.milliseconds = groad_recovery_milliseconds,
		.wait = groad_recovery_wait,
	};
	struct groad_drm_device *gdev = job->gdev;
	struct groad_recovery_result result;
	enum groad_recovery_outcome outcome;
	u32 renderer_status = ~0u;
	bool success;

	if (READ_ONCE(gdev->stopping)) {
		WRITE_ONCE(gdev->wedged, true);
		return false;
	}
	WRITE_ONCE(gdev->recovering, true);
	atomic64_inc(&gdev->recovery_epoch);
	if (!gdev->fault_snapshot_valid) {
		gdev->fault_snapshot_valid = true;
		gdev->fault_status = status;
		gdev->fault_seq = seq;
		gdev->fault_cookie = job->user_cookie;
		gdev->fault_error = error;
	}
	dev_err(gdev->drm.dev,
		"render recovery: error=%d status=%#x seq=%u cookie=%llu\n",
		error, status, seq, job->user_cookie);
	/* Four independently bounded hardware phases (one second each). */
	outcome = groad_recovery_attempt(&io, gdev, 5000u, &result);
	if (outcome == GROAD_RECOVERY_OK)
		groad_control_read_u32(gdev, GROAD_REG_STATUS, &renderer_status);
	success = outcome == GROAD_RECOVERY_OK && !(renderer_status & 5u);
	gdev->texture_cache_binding.valid = false;
	WRITE_ONCE(gdev->wedged, !success);
	WRITE_ONCE(gdev->recovering, false);
	dev_warn(gdev->drm.dev,
		"render recovery %s: outcome=%u status=%#x generation=%u->%u reason=%u renderer=%#x; old contexts lost\n",
		success ? "completed" : "failed (device quarantined)", outcome,
		result.status, result.before, result.after, result.reason,
		renderer_status);
	return success;
}

static int groad_control_read_u32_array(struct groad_drm_device *gdev,
					u32 first_reg, u32 *values,
					unsigned int count)
{
	unsigned int i;
	int ret;

	for (i = 0; i < count; ++i) {
		ret = groad_control_read_u32(gdev,
					     first_reg + i * sizeof(*values),
					     &values[i]);
		if (ret)
			return ret;
	}
	return 0;
}

static int groad_collect_monotonic_hw_counters(
	struct groad_drm_device *gdev, struct drm_groad_hw_counters *counters)
{
	u32 block[24];
	u32 raster_version;
	int ret;

	ret = groad_control_read_u32_array(gdev, GROAD_REG_LANE01_BASE,
					   block, ARRAY_SIZE(block));
	if (ret)
		return ret;
	counters->lane_tiles[0] = block[0];
	counters->lane_tiles[1] = block[1];
	counters->lane_done[0] = block[2];
	counters->lane_done[1] = block[3];
	counters->lane_busy_cycles[0] = block[4];
	counters->lane_busy_cycles[1] = block[5];
	counters->lane_wait_tile_cycles[0] = block[6];
	counters->lane_wait_tile_cycles[1] = block[7];
	counters->lane_wait_writeback_cycles[0] = block[8];
	counters->lane_wait_writeback_cycles[1] = block[9];
	counters->lane_read_grants[0] = block[10];
	counters->lane_read_grants[1] = block[11];
	counters->lane_write_grants[0] = block[12];
	counters->lane_write_grants[1] = block[13];
	counters->lane_raster_cycles[0] = block[14];
	counters->lane_raster_cycles[1] = block[15];
	counters->lane_writer_cycles[0] = block[16];
	counters->lane_writer_cycles[1] = block[17];
	counters->lane_aw_stall_cycles[0] = block[18];
	counters->lane_aw_stall_cycles[1] = block[19];
	counters->lane_w_stall_cycles[0] = block[20];
	counters->lane_w_stall_cycles[1] = block[21];
	counters->arb_wait_cycles = block[22];
	counters->scheduler_max_outstanding = block[23];

	ret = groad_control_read_u32_array(gdev, GROAD_REG_LANE23_BASE,
					   block, ARRAY_SIZE(block));
	if (ret)
		return ret;
	counters->lane_tiles[2] = block[0];
	counters->lane_tiles[3] = block[1];
	counters->lane_done[2] = block[2];
	counters->lane_done[3] = block[3];
	counters->lane_busy_cycles[2] = block[4];
	counters->lane_busy_cycles[3] = block[5];
	counters->lane_wait_tile_cycles[2] = block[6];
	counters->lane_wait_tile_cycles[3] = block[7];
	counters->lane_wait_writeback_cycles[2] = block[8];
	counters->lane_wait_writeback_cycles[3] = block[9];
	counters->lane_read_grants[2] = block[10];
	counters->lane_read_grants[3] = block[11];
	counters->lane_write_grants[2] = block[12];
	counters->lane_write_grants[3] = block[13];
	counters->lane_raster_cycles[2] = block[14];
	counters->lane_raster_cycles[3] = block[15];
	counters->lane_writer_cycles[2] = block[16];
	counters->lane_writer_cycles[3] = block[17];
	counters->lane_aw_stall_cycles[2] = block[18];
	counters->lane_aw_stall_cycles[3] = block[19];
	counters->lane_w_stall_cycles[2] = block[20];
	counters->lane_w_stall_cycles[3] = block[21];
	counters->lane_skipped_write_tiles[2] = block[22];
	counters->lane_skipped_write_tiles[3] = block[23];

	ret = groad_control_read_u32_array(gdev, GROAD_REG_CLEAR_BASE,
					   block, 4);
	if (ret)
		return ret;
	counters->lane_skipped_write_tiles[0] = block[0];
	counters->lane_skipped_write_tiles[1] = block[1];
	counters->fb_clear_bursts = block[2];
	counters->fb_clear_beats = block[3];

	ret = groad_control_read_u32(gdev, GROAD_REG_TILES_PROCESSED,
				     &counters->tiles_processed);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_EMPTY_TILES,
					    &counters->empty_tiles);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_NONEMPTY_TILES,
					    &counters->nonempty_tiles);
	if (ret)
		return ret;

	ret = groad_control_read_u32_array(gdev, GROAD_REG_TEXTURE_BASE,
					   &counters->texture_cache_hits, 12);
	if (ret)
		return ret;

	ret = groad_control_read_u32(gdev, GROAD_REG_VERSION,
				     &raster_version);
	if (ret)
		return ret;
	if (raster_version < GROAD_SHARED_SETUP_CACHE_VERSION) {
		counters->setup_cache_hits = 0;
		counters->setup_cache_misses = 0;
		counters->setup_cache_fills = 0;
		counters->setup_cache_coalesced = 0;
		counters->perspective_requests = 0;
		counters->perspective_req_stall_cycles = 0;
		counters->perspective_rsp_wait_cycles = 0;
		counters->texture_requests = 0;
		counters->texture_req_stall_cycles = 0;
		counters->texture_rsp_wait_cycles = 0;
		counters->setup_req_stall_cycles = 0;
		counters->setup_rsp_wait_cycles = 0;
		return 0;
	}

	ret = groad_control_read_u32_array(
		gdev, GROAD_REG_SETUP_CACHE_BASE,
		&counters->setup_cache_hits, 4);
	if (ret || raster_version < GROAD_STALL_COUNTERS_VERSION)
		return ret;

	ret = groad_control_read_u32_array(
		gdev, GROAD_REG_PIPELINE_STALL_BASE,
		&counters->perspective_requests, 8);
	if (ret || raster_version < GROAD_NONBLOCKING_L1_TMU_VERSION)
		return ret;

	return groad_control_read_u32_array(
		gdev, GROAD_REG_TMU_MSHR_BASE,
		&counters->texture_mshr_allocations, 4);
}

static void groad_delta_monotonic_hw_counters(
	struct drm_groad_hw_counters *counters,
	const struct drm_groad_hw_counters *before)
{
	unsigned int lane;

	for (lane = 0; lane < GROAD_HW_COUNTER_LANES; ++lane) {
		counters->lane_tiles[lane] -= before->lane_tiles[lane];
		counters->lane_done[lane] -= before->lane_done[lane];
		counters->lane_busy_cycles[lane] -=
			before->lane_busy_cycles[lane];
		counters->lane_wait_tile_cycles[lane] -=
			before->lane_wait_tile_cycles[lane];
		counters->lane_wait_writeback_cycles[lane] -=
			before->lane_wait_writeback_cycles[lane];
		counters->lane_read_grants[lane] -=
			before->lane_read_grants[lane];
		counters->lane_write_grants[lane] -=
			before->lane_write_grants[lane];
		counters->lane_raster_cycles[lane] -=
			before->lane_raster_cycles[lane];
		counters->lane_writer_cycles[lane] -=
			before->lane_writer_cycles[lane];
		counters->lane_aw_stall_cycles[lane] -=
			before->lane_aw_stall_cycles[lane];
		counters->lane_w_stall_cycles[lane] -=
			before->lane_w_stall_cycles[lane];
		counters->lane_skipped_write_tiles[lane] -=
			before->lane_skipped_write_tiles[lane];
	}
	counters->arb_wait_cycles -= before->arb_wait_cycles;
	counters->tiles_processed -= before->tiles_processed;
	counters->empty_tiles -= before->empty_tiles;
	counters->nonempty_tiles -= before->nonempty_tiles;
	counters->texture_cache_hits -= before->texture_cache_hits;
	counters->texture_cache_misses -= before->texture_cache_misses;
	counters->texture_cache_fills -= before->texture_cache_fills;
	counters->texture_cache_flushes -= before->texture_cache_flushes;
	counters->texture_l2_hits -= before->texture_l2_hits;
	counters->texture_l2_misses -= before->texture_l2_misses;
	counters->texture_l2_fills -= before->texture_l2_fills;
	counters->texture_l2_flushes -= before->texture_l2_flushes;
	counters->texture_l2_mem_reads -= before->texture_l2_mem_reads;
	counters->texture_l2_bank_stalls -=
		before->texture_l2_bank_stalls;
	counters->texture_l2_parallel_cycles -=
		before->texture_l2_parallel_cycles;
	counters->setup_cache_hits -= before->setup_cache_hits;
	counters->setup_cache_misses -= before->setup_cache_misses;
	counters->setup_cache_fills -= before->setup_cache_fills;
	counters->setup_cache_coalesced -= before->setup_cache_coalesced;
	counters->perspective_requests -= before->perspective_requests;
	counters->perspective_req_stall_cycles -=
		before->perspective_req_stall_cycles;
	counters->perspective_rsp_wait_cycles -=
		before->perspective_rsp_wait_cycles;
	counters->texture_requests -= before->texture_requests;
	counters->texture_req_stall_cycles -=
		before->texture_req_stall_cycles;
	counters->texture_rsp_wait_cycles -=
		before->texture_rsp_wait_cycles;
	counters->texture_mshr_allocations -=
		before->texture_mshr_allocations;
	counters->texture_mshr_coalesces -=
		before->texture_mshr_coalesces;
	counters->texture_hit_under_miss_cycles -=
		before->texture_hit_under_miss_cycles;
	counters->setup_req_stall_cycles -= before->setup_req_stall_cycles;
	counters->setup_rsp_wait_cycles -= before->setup_rsp_wait_cycles;
}

static bool groad_is_fury_profile(u32 version)
{
	return (version >> 16) == 0x000fu;
}

static int groad_query_raster_clock(struct groad_drm_device *gdev,
				  u32 version, u32 *clock_hz)
{
	u32 info[4];
	int ret;

	if (groad_has_clock_info(version)) {
		ret = groad_control_read_u32_array(gdev, GROAD_REG_CLOCK_INFO,
						 info, ARRAY_SIZE(info));
		if (ret)
			return ret;
		if (!groad_clock_info_valid(version, info))
			return -EPROTO;
		*clock_hz = info[0];
		return 0;
	}
	*clock_hz = groad_is_fury_profile(version) ?
		GROAD_FURY_RASTER_CLOCK_HZ : GROAD_STABLE_RASTER_CLOCK_HZ;
	return 0;
}

static bool groad_has_hw_counters(u32 version)
{
	/* Fury removes the wide debug-counter banks from the 400 MHz build. */
	return !groad_is_fury_profile(version);
}

/* Caller holds hw_lock. Do not advertise a probe from its version alone. */
static int groad_query_fragment_probe(struct groad_drm_device *gdev,
				      u32 version, bool *available)
{
	u32 caps = 0;
	int ret;

	*available = false;
	if (!groad_has_diagnostic_caps_register(version))
		return 0;
	ret = groad_control_read_u32(gdev, GROAD_REG_DIAGNOSTIC_CAPS, &caps);
	if (ret)
		return ret;
	*available = groad_fragment_probe_available(version, caps);
	return 0;
}

static bool groad_has_stream_geometry_trace(u32 version)
{
	u32 family = version >> 16;

	if (family == 0x000fu)
		return version >= GROAD_RASTER_GEOMETRY_TRACE_SINK_FURY_VERSION;
	if (family == 0x000eu)
		return version >= GROAD_RASTER_GEOMETRY_TRACE_SINK_VERSION;
	return false;
}

/* Caller holds hw_lock; new images may compile out both trace writers. */
static int groad_query_geometry_trace(struct groad_drm_device *gdev,
				      u32 version, bool *available)
{
	u32 caps = 0;
	int ret;

	*available = false;
	if (groad_has_geometry_trace_caps(version)) {
		ret = groad_control_read_u32(gdev, GROAD_REG_DIAGNOSTIC_CAPS, &caps);
		if (ret)
			return ret;
	}
	*available = groad_geometry_trace_available(version, caps);
	return 0;
}

static int groad_collect_job_hw_counters(
	struct groad_drm_device *gdev,
	const struct drm_groad_hw_counters *before,
	struct drm_groad_job_stats *stats)
{
	struct drm_groad_hw_counters *counters = &stats->hw_counters;
	u32 cycles_lo;
	u32 cycles_hi;
	u32 raster_version;
	int ret;

	memset(counters, 0, sizeof(*counters));
	ret = groad_control_read_u32(gdev, GROAD_REG_VERSION,
				     &raster_version);
	if (ret)
		return ret;
	if (!groad_has_hw_counters(raster_version))
		return -EOPNOTSUPP;
	ret = groad_query_raster_clock(gdev, raster_version,
				     &counters->raster_clock_hz);
	if (ret)
		return ret;
	ret = groad_control_read_u32(gdev, GROAD_REG_LANE_COUNT,
				     &counters->raster_lane_count);
	if (ret)
		return ret;
	ret = groad_control_read_u32_array(gdev, GROAD_REG_PHASE_BASE,
					   &counters->command_fetch_cycles, 13);
	if (ret)
		return ret;
	ret = groad_control_read_u32(gdev, GROAD_REG_TILE_LIST_WRITES,
				     &counters->tile_list_write_count);
	if (ret)
		return ret;
	ret = groad_control_read_u32_array(gdev, GROAD_REG_TILE_STATS_BASE,
					   &counters->small_tile_count, 4);
	if (ret)
		return ret;
	ret = groad_control_read_u32_array(gdev, GROAD_REG_TILE_HIST_BASE,
					   &counters->tile_hist_le4, 4);
	if (ret)
		return ret;
	ret = groad_control_read_u32_array(gdev, GROAD_REG_TILE_HIST_TAIL,
					   &counters->tile_hist_gt32, 3);
	if (ret)
		return ret;
	ret = groad_control_read_u32_array(gdev, GROAD_REG_TILE_PAGE_BASE,
					   &counters->page_write_count, 4);
	if (ret)
		return ret;
	ret = groad_control_read_u32_array(gdev, GROAD_REG_FRONTEND_BASE,
					   &counters->frontend_prefetch_requests,
					   8);
	if (ret)
		return ret;
	ret = groad_control_read_u32_array(gdev,
					   GROAD_REG_VERTEX_CACHE_BASE,
					   &counters->frontend_vertex_cache_hits,
					   2);
	if (ret)
		return ret;
	ret = groad_collect_monotonic_hw_counters(gdev, counters);
	if (ret)
		return ret;
	groad_delta_monotonic_hw_counters(counters, before);

	if (raster_version >= GROAD_TILE_PREFETCH_STATS_VERSION) {
		ret = groad_control_read_u32_array(
			gdev, GROAD_REG_TILE_PREFETCH_BASE,
			&counters->tile_prefetch_current_hits, 5);
		if (ret)
			return ret;
	}
	if (raster_version >= GROAD_GEOMETRY_PERF_VERSION) {
		ret = groad_control_read_u32_array(
			gdev, GROAD_REG_GEOMETRY_PERF_BASE,
			&counters->geometry_total_cycles, 13);
		if (ret)
			return ret;
	}
	if (raster_version >= GROAD_FOUR_CONTEXT_TMU_VERSION) {
		ret = groad_control_read_u32_array(
			gdev, GROAD_REG_TMU_CONTEXT_BASE,
			&counters->texture_context_sum_cycles, 4);
		if (!ret)
			ret = groad_control_read_u32(
				gdev, GROAD_REG_TMU_CONTEXT_BASE + 0x10u,
				&counters->texture_context_max_inflight);
		if (ret)
			return ret;
	}

	ret = groad_control_read_u32(gdev, GROAD_REG_LAST_CYCLES_LO,
				     &cycles_lo);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_LAST_CYCLES_HI,
					    &cycles_hi);
	if (ret)
		return ret;
	stats->hw_cycles = ((u64)cycles_hi << 32) | cycles_lo;
	stats->flags |= GROAD_JOB_STATS_VALID_HW_COUNTERS;
	return 0;
}

static int groad_read_raster_identity(struct groad_drm_device *gdev,
				      u32 *version)
{
	u32 magic;
	int ret;

	ret = groad_control_read_u32(gdev, GROAD_REG_MAGIC, &magic);
	if (ret)
		return ret;
	if (magic != GROAD_RASTER_MAGIC)
		return -ENODEV;
	return groad_control_read_u32(gdev, GROAD_REG_VERSION, version);
}

static bool groad_uses_fury_half_resolution(u32 version)
{
	u32 family = version >> 16;

	return !groad_has_native_render_target(version) &&
		(family == 0x000eu || family == 0x000fu) &&
		(version & 0xffffu) >= GROAD_FURY_HALF_RES_REVISION;
}

static int groad_collect_geometry_diagnostics(
	struct groad_drm_device *gdev, struct drm_groad_job_stats *stats)
{
	int ret;

	ret = groad_control_read_u32(gdev,
		GROAD_REG_CLIP_COORD_SATURATIONS,
		&stats->clip_coord_saturations);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_UV_SATURATIONS,
			&stats->uv_saturations);
	if (!ret)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_CLIP_DISTANCE_OVERFLOWS,
			&stats->clip_distance_overflows);
	if (!ret)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_CLIP_ATTRIBUTE_OVERFLOWS,
			&stats->clip_attribute_overflows);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_CLIP_INTERSECTIONS,
			&stats->clip_intersections);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_CLIPPED_PRIMITIVES,
			&stats->clipped_primitives);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_VARYING_SATURATIONS,
			&stats->varying_saturations);
	if (!ret)
		stats->flags |= GROAD_JOB_STATS_VALID_GEOMETRY;
	return ret;
}

static int groad_collect_fragment_probe(
	struct groad_drm_device *gdev, u32 raster_version,
	struct drm_groad_job_stats *stats)
{
	int ret;
	u32 caps = 0, i;

	ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_STATUS,
		&stats->fragment_status);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_TRIANGLE,
			&stats->fragment_triangle);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_U_OVER_W,
			(u32 *)&stats->fragment_u_over_w);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_V_OVER_W,
			(u32 *)&stats->fragment_v_over_w);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_INV_W,
			(u32 *)&stats->fragment_inv_w);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_U,
			(u32 *)&stats->fragment_u);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_V,
			(u32 *)&stats->fragment_v);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_TEXEL,
			&stats->fragment_texel);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_PRIMARY,
			&stats->fragment_primary);
	if (!ret)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_DESTINATION,
			&stats->fragment_destination);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_FINAL,
			&stats->fragment_final);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_DEPTH,
			(u32 *)&stats->fragment_depth);
	if (!ret && raster_version >= GROAD_FRAGMENT_TEXTURE_PROBE_VERSION)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_TEXTURE_DEBUG,
			&stats->fragment_texture_debug);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_DEPTH_REJECT_PROBE_VERSION)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_DEPTH_REJECT_STATUS,
			&stats->fragment_depth_reject_status);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_DEPTH_REJECT_PROBE_VERSION)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_DEPTH_REJECT_TRIANGLE,
			&stats->fragment_depth_reject_triangle);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_DEPTH_REJECT_PROBE_VERSION)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_DEPTH_REJECT_PIPELINE,
			&stats->fragment_depth_reject_pipeline_state);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_DEPTH_REJECT_PROBE_VERSION)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_DEPTH_REJECT_INCOMING,
			(u32 *)&stats->fragment_depth_reject_incoming);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_DEPTH_REJECT_PROBE_VERSION)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_DEPTH_REJECT_STORED,
			(u32 *)&stats->fragment_depth_reject_stored);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_SETUP_PROBE_VERSION)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_PIPELINE_STATE,
			&stats->fragment_pipeline_state);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_SETUP_PROBE_VERSION)
		ret = groad_control_read_u32(gdev,
			GROAD_REG_FRAGMENT_TEXTURE_INDEX,
			&stats->fragment_texture_index);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_SETUP_PROBE_VERSION)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_U_DX,
			(u32 *)&stats->fragment_u_dx);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_SETUP_PROBE_VERSION)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_U_DY,
			(u32 *)&stats->fragment_u_dy);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_SETUP_PROBE_VERSION)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_U_C,
			(u32 *)&stats->fragment_u_c);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_SETUP_PROBE_VERSION)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_V_DX,
			(u32 *)&stats->fragment_v_dx);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_SETUP_PROBE_VERSION)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_V_DY,
			(u32 *)&stats->fragment_v_dy);
	if (!ret &&
	    raster_version >= GROAD_FRAGMENT_SETUP_PROBE_VERSION)
		ret = groad_control_read_u32(gdev, GROAD_REG_FRAGMENT_V_C,
			(u32 *)&stats->fragment_v_c);
	/* Read only when advertised: production and older debug cores do not
	 * implement PIN1. Preserve the original PXP1 register interpretation. */
	if (!ret && groad_has_diagnostic_caps_register(raster_version))
		ret = groad_control_read_u32(gdev, GROAD_REG_DIAGNOSTIC_CAPS, &caps);
	if (!ret && (caps & GROAD_DIAGNOSTIC_CAP_PIXEL_INPUTS))
		for (i = 0; i < ARRAY_SIZE(stats->fragment_inputs) && !ret; ++i)
			ret = groad_control_read_u32(gdev, GROAD_REG_PIXEL_INPUTS + i * 4u,
				&stats->fragment_inputs[i]);
	if (!ret)
		stats->flags |= GROAD_JOB_STATS_VALID_FRAGMENT;
	return ret;
}

static int groad_capture_geometry(struct groad_job *job)
{
	struct groad_gem_object *object;
	struct iosys_map trace_map = IOSYS_MAP_INIT_VADDR(NULL);
	struct drm_groad_geometry_trace *header;
	void *bounce_cpu = NULL;
	dma_addr_t bounce_dma = 0;
	u32 bounce_size = 0;
	u32 vertex_count;
	u32 primitive_count;
	u32 vertex_bytes;
	u32 primitive_bytes;
	int ret;

	if (!job->geometry_trace)
		return 0;
	object = to_groad_gem(job->geometry_trace);
	if (!job->model_geometry_mode ||
	    !object->shmem_backed ||
	    job->geometry_trace_size < GROAD_GEOMETRY_TRACE_BUFFER_BYTES ||
	    job->geometry_trace->size < GROAD_GEOMETRY_TRACE_BUFFER_BYTES ||
	    sizeof(*header) > GROAD_GEOMETRY_TRACE_HEADER_BYTES)
		return -EINVAL;

	ret = groad_control_read_u32(job->gdev,
		GROAD_REG_GEOMETRY_VERTEX_COUNT, &vertex_count);
	if (!ret)
		ret = groad_control_read_u32(job->gdev,
			GROAD_REG_GEOMETRY_PRIMITIVE_COUNT, &primitive_count);
	if (ret)
		return ret;
	if (vertex_count > GROAD_GEOMETRY_TRACE_MAX_VERTICES ||
	    primitive_count > GROAD_GEOMETRY_TRACE_MAX_PRIMITIVES)
		return -EOVERFLOW;

	vertex_bytes = vertex_count * GROAD_GEOMETRY_TRACE_VERTEX_STRIDE;
	primitive_bytes = primitive_count *
		GROAD_GEOMETRY_TRACE_PRIMITIVE_STRIDE;
	ret = drm_gem_vmap(job->geometry_trace, &trace_map);
	if (ret)
		return ret;
	if (trace_map.is_iomem) {
		ret = -EINVAL;
		goto out_unmap;
	}
	header = trace_map.vaddr;
	memset(header, 0, GROAD_GEOMETRY_TRACE_HEADER_BYTES);

	if (vertex_bytes || primitive_bytes) {
		for (bounce_size = GROAD_GEOMETRY_TRACE_BOUNCE_BYTES;
		     bounce_size >= PAGE_SIZE; bounce_size >>= 1) {
			bounce_cpu = groad_dma_alloc(job->gdev,
				bounce_size, &bounce_dma, GFP_KERNEL | __GFP_NOWARN);
			if (bounce_cpu)
				break;
		}
		if (!bounce_cpu) {
			ret = -ENOMEM;
			goto out_unmap;
		}
	}

	if (vertex_bytes) {
		ret = groad_c2h_download_bounced(job->gdev,
			(u8 *)trace_map.vaddr + GROAD_GEOMETRY_TRACE_VERTEX_OFFSET,
			GROAD_GEOMETRY_VERTEX_BASE, vertex_bytes, bounce_cpu,
			bounce_dma, bounce_size, job->timeout_ms);
		if (ret)
			goto out_free_bounce;
	}
	if (primitive_bytes) {
		ret = groad_c2h_download_bounced(job->gdev,
			(u8 *)trace_map.vaddr + GROAD_GEOMETRY_TRACE_PRIMITIVE_OFFSET,
			GROAD_GEOMETRY_PRIMITIVE_BASE, primitive_bytes, bounce_cpu,
			bounce_dma, bounce_size, job->timeout_ms);
		if (ret)
			goto out_free_bounce;
	}

	header->version = GROAD_GEOMETRY_TRACE_VERSION;
	header->header_size = sizeof(*header);
	header->flags = GROAD_GEOMETRY_TRACE_MODEL_SPACE;
	header->vertex_count = vertex_count;
	header->primitive_count = primitive_count;
	header->vertex_stride = GROAD_GEOMETRY_TRACE_VERTEX_STRIDE;
	header->primitive_stride = GROAD_GEOMETRY_TRACE_PRIMITIVE_STRIDE;
	header->user_cookie = job->user_cookie;
	header->vertex_offset = GROAD_GEOMETRY_TRACE_VERTEX_OFFSET;
	header->primitive_offset = GROAD_GEOMETRY_TRACE_PRIMITIVE_OFFSET;
	header->vertex_bytes = vertex_bytes;
	header->primitive_bytes = primitive_bytes;
	smp_wmb();
	WRITE_ONCE(header->magic, GROAD_GEOMETRY_TRACE_MAGIC);
	ret = 0;

out_free_bounce:
	if (bounce_cpu)
		groad_dma_free(job->gdev, bounce_size, bounce_cpu,
				  bounce_dma);
out_unmap:
	drm_gem_vunmap(job->geometry_trace, &trace_map);
	return ret;
}

/* Private metadata: never trust userspace-writable trace headers for DMA sizes.
 * The geometry BO already has the job's write fence and lifetime reference.
 */
struct groad_descriptor_capture {
	struct iosys_map map;
	struct drm_groad_descriptor_trace header;
	void *data;
	void *bounce;
	dma_addr_t bounce_dma;
};

static int groad_descriptor_capture_begin(struct groad_job *job,
	struct groad_descriptor_capture *capture, u64 table, u64 texture, u32 version)
{
	int ret;

	if (!job->capture_descriptors)
		return 0;
	if (job->texture_desc_size > GROAD_DESCRIPTOR_TRACE_MAX_COUNT *
	    GROAD_DESCRIPTOR_TRACE_STRIDE)
		return -EOVERFLOW;
	ret = drm_gem_vmap(job->geometry_trace, &capture->map);
	if (ret)
		return ret;
	if (capture->map.is_iomem) {
		drm_gem_vunmap(job->geometry_trace, &capture->map);
		return -EINVAL;
	}
	capture->data = (u8 *)capture->map.vaddr + GROAD_GEOMETRY_TRACE_BUFFER_BYTES;
	memset(capture->data, 0, GROAD_DESCRIPTOR_TRACE_SETUP_OFFSET);
	capture->header.version = GROAD_DESCRIPTOR_TRACE_VERSION;
	capture->header.header_size = sizeof(capture->header);
	capture->header.user_cookie = job->user_cookie;
	capture->header.table_vram = table;
	capture->header.texture_vram = texture;
	capture->header.raster_version = version;
	capture->header.descriptor_count = job->texture_desc_size /
		GROAD_DESCRIPTOR_TRACE_STRIDE;
	if (job->texture_desc_size)
		memcpy((u8 *)capture->data + GROAD_DESCRIPTOR_TRACE_EXPECTED_OFFSET,
		       job->texture_desc_cpu, job->texture_desc_size);
	capture->header.flags = GROAD_DESCRIPTOR_TRACE_EXPECTED;
	capture->bounce = groad_dma_alloc(job->gdev, PAGE_SIZE,
		&capture->bounce_dma, GFP_KERNEL);
	return capture->bounce ? 0 : -ENOMEM;
}

static int groad_descriptor_capture_read(struct groad_job *job,
	struct groad_descriptor_capture *capture, u32 stage)
{
	u64 source;
	u32 bytes = job->texture_desc_size;
	u32 offset;
	int ret;

	if (!job->capture_descriptors)
		return 0;
	source = capture->header.table_vram;
	if (stage == GROAD_DESCRIPTOR_TRACE_SETUP) {
		u32 count;

		ret = groad_control_read_u32(job->gdev,
			GROAD_REG_GEOMETRY_PRIMITIVE_COUNT, &count);
		if (ret)
			return ret;
		if (count > GROAD_GEOMETRY_TRACE_MAX_PRIMITIVES)
			return -EOVERFLOW;
		capture->header.primitive_count = count;
		bytes = count * GROAD_DESCRIPTOR_TRACE_SETUP_STRIDE;
		source = 0x91000000ull;
		offset = GROAD_DESCRIPTOR_TRACE_SETUP_OFFSET;
	} else {
		offset = stage == GROAD_DESCRIPTOR_TRACE_BEFORE ?
			GROAD_DESCRIPTOR_TRACE_BEFORE_OFFSET :
			GROAD_DESCRIPTOR_TRACE_AFTER_OFFSET;
	}
	ret = groad_c2h_download_bounced(job->gdev,
		(u8 *)capture->data + offset, source, bytes,
		capture->bounce, capture->bounce_dma, PAGE_SIZE, job->timeout_ms);
	if (!ret) {
		capture->header.flags |= stage;
		if (stage == GROAD_DESCRIPTOR_TRACE_SETUP)
			capture->header.setup_bytes = bytes;
	}
	return ret;
}

static void groad_descriptor_capture_end(struct groad_job *job,
	struct groad_descriptor_capture *capture, int result)
{
	struct drm_groad_descriptor_trace *header;

	if (!capture)
		return;
	header = capture->data;
	if (!header)
		goto out_free;
	capture->header.result = result;
	memcpy(header, &capture->header, sizeof(*header));
	smp_wmb();
	WRITE_ONCE(header->magic, GROAD_DESCRIPTOR_TRACE_MAGIC);
	if (capture->bounce)
		groad_dma_free(job->gdev, PAGE_SIZE,
			capture->bounce, capture->bounce_dma);
	drm_gem_vunmap(job->geometry_trace, &capture->map);
out_free:
	kfree(capture);
}

static int groad_texture_chain_size(u32 width, u32 height, u32 level_count,
				    u32 tile_bytes, u64 *size_out)
{
	u64 total = 0;
	u32 level;

	if (!width || !height || !level_count ||
	    level_count > GROAD_TEXTURE_MAX_LEVELS ||
	    (tile_bytes != GROAD_TEXTURE_ARGB_TILE_BYTES &&
	     tile_bytes != GROAD_TEXTURE_INDEX_TILE_BYTES) || !size_out)
		return -EINVAL;

	for (level = 0; level < level_count; ++level) {
		u64 tiles_x = DIV_ROUND_UP_ULL(width, GROAD_TEXTURE_TILE_WIDTH);
		u64 tiles_y = DIV_ROUND_UP_ULL(height, GROAD_TEXTURE_TILE_HEIGHT);
		u64 level_size;

		if (tiles_x > U64_MAX / tile_bytes)
			return -EOVERFLOW;
		level_size = tiles_x * tile_bytes;
		if (tiles_y > U64_MAX / level_size ||
		    total > U64_MAX - level_size * tiles_y)
			return -EOVERFLOW;
		total += level_size * tiles_y;

		if (level + 1u < level_count && width == 1u && height == 1u)
			return -EINVAL;
		width = max_t(u32, width / 2u, 1u);
		height = max_t(u32, height / 2u, 1u);
	}
	*size_out = total;
	return 0;
}

static int groad_validate_and_patch_texture_descriptors(
	struct groad_job *job, u64 texture_vram)
{
	u8 *descriptors;
	u32 count;
	u32 i;

	if (!job->texture_desc_size)
		return job->texture_size ? -EINVAL : 0;
	if (!job->texture_desc || !job->texture ||
	    job->texture_desc_size % GROAD_TEXTURE_DESCRIPTOR_BYTES)
		return -EINVAL;

	descriptors = job->texture_desc_cpu;
	count = job->texture_desc_size / GROAD_TEXTURE_DESCRIPTOR_BYTES;
	if (!count || count > 4096u)
		return -EINVAL;
	for (i = 0; i < count; ++i) {
		u8 *descriptor = descriptors +
			i * GROAD_TEXTURE_DESCRIPTOR_BYTES;
		u64 offset = get_unaligned_le64(descriptor);
		u16 width = get_unaligned_le16(descriptor + 8u);
		u16 height = get_unaligned_le16(descriptor + 10u);
		u8 level_count = descriptor[12];
		u8 flags = descriptor[13];
		u16 format_identity = get_unaligned_le16(descriptor + 14u);
		bool indexed = format_identity & GROAD_TEXTURE_INDEX_FORMAT_BIT;
		u16 identity = format_identity & GROAD_TEXTURE_IDENTITY_MASK;
		u32 tile_bytes = indexed ? GROAD_TEXTURE_INDEX_TILE_BYTES :
			GROAD_TEXTURE_ARGB_TILE_BYTES;
		u64 chain_size;
		u64 resource_size;
		int ret;

		ret = groad_texture_chain_size(width, height, level_count,
					       tile_bytes, &chain_size);
		if (ret)
			return ret;
		if (indexed) {
			if (chain_size >
			    U64_MAX - GROAD_TEXTURE_INDEX_PALETTE_BYTES)
				return -EOVERFLOW;
			resource_size = GROAD_TEXTURE_INDEX_PALETTE_BYTES +
				chain_size;
		} else {
			resource_size = chain_size;
		}
		if (!identity || (offset & 63u) || (flags & 7u) > 5u ||
		    ((flags >> 4) & 3u) > 1u || ((flags >> 6) & 3u) > 1u ||
		    offset > job->texture_size ||
		    resource_size > job->texture_size - offset ||
		    texture_vram > U64_MAX - offset)
			return -EINVAL;
		put_unaligned_le64(texture_vram + offset, descriptor);
	}
	return 0;
}

static int groad_validate_index_data(struct groad_job *job, u32 vertex_count,
				     u32 index_count, u32 texture_count)
{
	const u8 *data = to_drm_gem_dma_obj(job->index)->vaddr;
	u32 triangle_count = index_count / 3u;
	u32 i;

	for (i = 0; i < triangle_count; ++i) {
		const u8 *primitive = data + (u64)i * 16u;
		u16 i0 = get_unaligned_le16(primitive);
		u16 i1 = get_unaligned_le16(primitive + 2u);
		u16 i2 = get_unaligned_le16(primitive + 4u);
		u32 state = get_unaligned_le16(primitive + 6u);
		u32 flags = get_unaligned_le32(primitive + 12u);
		u32 descriptor = (flags & GROAD_PRIMITIVE_TEXTURE_INDEX_MASK) >>
			GROAD_PRIMITIVE_TEXTURE_INDEX_SHIFT;

		state |= flags & 0xffff0000u;
		if (i0 >= vertex_count || i1 >= vertex_count ||
		    i2 >= vertex_count ||
		    flags & ~(GROAD_PRIMITIVE_TEXTURE_ENABLE |
			      GROAD_PRIMITIVE_TEXTURE_INDEX_MASK |
			      (GROAD_PIPELINE_STATE_VALID_MASK & 0xffff0000u)) ||
		    state & ~GROAD_PIPELINE_STATE_VALID_MASK ||
		    ((state & GROAD_PIPELINE_BLEND_MODE_MASK) >>
		     GROAD_PIPELINE_BLEND_MODE_SHIFT) >
			GROAD_PIPELINE_BLEND_MODE_MAX ||
		    ((flags & GROAD_PRIMITIVE_TEXTURE_ENABLE) &&
		     (!texture_count || descriptor >= texture_count)))
			return -EINVAL;
	}
	return 0;
}

static int groad_validate_model_draw_data(struct groad_job *job,
					  u32 vertex_count, u32 draw_count,
					  u32 generated_index_count,
					  u32 texture_count)
{
	const u8 *vertices = to_drm_gem_dma_obj(job->vertex)->vaddr;
	const u8 *draws = to_drm_gem_dma_obj(job->index)->vaddr;
	u64 triangle_count = 0;
	u64 output_vertex_count = 0;
	u32 i;

	for (i = 0; i < vertex_count; ++i) {
		const u8 *vertex = vertices + (u64)i * 32u;
		u32 flags = get_unaligned_le32(vertex + 24u);
		u32 descriptor = (flags & GROAD_PRIMITIVE_TEXTURE_INDEX_MASK) >>
			GROAD_PRIMITIVE_TEXTURE_INDEX_SHIFT;

		if (get_unaligned_le32(vertex + 28u) ||
		    flags & ~(GROAD_PRIMITIVE_TEXTURE_ENABLE |
			      GROAD_PRIMITIVE_TEXTURE_INDEX_MASK) ||
		    ((flags & GROAD_PRIMITIVE_TEXTURE_ENABLE) &&
		     (!texture_count || descriptor >= texture_count)))
			return -EINVAL;
	}

	for (i = 0; i < draw_count; ++i) {
		const u8 *draw = draws + (u64)i * GROAD_DRAW_ARRAYS_BYTES;
		u32 first = get_unaligned_le32(draw);
		u32 count = get_unaligned_le32(draw + 4u);
		u32 topology = get_unaligned_le32(draw + 8u);
		u32 state = get_unaligned_le32(draw + 12u);
		s32 depth_near = (s32)get_unaligned_le32(draw + 96u);
		s32 depth_far = (s32)get_unaligned_le32(draw + 100u);
		u32 triangles;

		if (state & ~GROAD_PIPELINE_STATE_VALID_MASK ||
		    ((state & GROAD_PIPELINE_BLEND_MODE_MASK) >>
		     GROAD_PIPELINE_BLEND_MODE_SHIFT) >
			GROAD_PIPELINE_BLEND_MODE_MAX ||
		    first > vertex_count ||
		    count > vertex_count - first ||
		    (s32)get_unaligned_le32(draw + 88u) <= 0 ||
		    (s32)get_unaligned_le32(draw + 92u) <= 0 ||
		    depth_near < 0 || depth_near > 65536 ||
		    depth_far < 0 || depth_far > 65536 ||
		    get_unaligned_le32(draw + 104u) ||
		    get_unaligned_le32(draw + 108u))
			return -EINVAL;

		switch (topology) {
		case 0u:
			triangles = count / 3u;
			break;
		case 1u:
			triangles = (count / 4u) * 2u;
			break;
		case 2u:
		case 3u:
		case 4u:
			triangles = count >= 3u ? count - 2u : 0u;
			break;
		default:
			return -EINVAL;
		}
		if (!triangles)
			return -EINVAL;
		triangle_count += triangles;
		output_vertex_count += count;
		if (triangle_count > U32_MAX / 3u ||
		    output_vertex_count > 65536u)
			return -EOVERFLOW;
	}

	return triangle_count * 3u == generated_index_count ? 0 : -EINVAL;
}

static u32 groad_bind_texture_cache_epoch(struct groad_job *job,
					  u64 descriptor_vram,
					  u64 texture_vram,
					  u32 logical_generation)
{
	struct groad_texture_cache_binding *binding =
		&job->gdev->texture_cache_binding;
	struct groad_gem_object *descriptor =
		to_groad_gem(job->texture_desc);
	struct groad_gem_object *texture = to_groad_gem(job->texture);
	u64 descriptor_content_seq = atomic64_read(&descriptor->content_seq);
	u64 texture_content_seq = atomic64_read(&texture->content_seq);

	if (!binding->valid ||
	    binding->descriptor_object_id != descriptor->object_id ||
	    binding->texture_object_id != texture->object_id ||
	    binding->descriptor_content_seq != descriptor_content_seq ||
	    binding->texture_content_seq != texture_content_seq ||
	    binding->descriptor_vram != descriptor_vram ||
	    binding->texture_vram != texture_vram ||
	    binding->logical_generation != logical_generation) {
		job->gdev->texture_cache_epoch++;
		if (!job->gdev->texture_cache_epoch)
			job->gdev->texture_cache_epoch++;
		binding->descriptor_object_id = descriptor->object_id;
		binding->texture_object_id = texture->object_id;
		binding->descriptor_content_seq = descriptor_content_seq;
		binding->texture_content_seq = texture_content_seq;
		binding->descriptor_vram = descriptor_vram;
		binding->texture_vram = texture_vram;
		binding->logical_generation = logical_generation;
		binding->hardware_epoch = job->gdev->texture_cache_epoch;
		binding->valid = true;
	}
	job->texture_cache_bound = true;
	return binding->hardware_epoch;
}

static int groad_validate_and_patch_commands(struct groad_job *job,
					     u64 framebuffer_vram,
					     u64 present_target_vram,
					     u64 vertex_vram,
					     u64 index_vram,
					     u64 texture_desc_vram,
					     u64 texture_vram,
					     bool fury_half_resolution)
{
	u8 *data = job->command_cpu;
	u32 total_size;
	u32 command_count;
	u32 seen = 0;
	u32 offset = 16;
	u32 vertex_count = 0;
	u32 index_count = 0;
	u32 draw_index_count = 0;
	u32 texture_count = 0;
	u32 vertex_format = 0;
	u32 index_format = 0;
	bool framebuffer_seen = false;
	bool present_target_seen = false;
	bool vertex_seen = false;
	bool index_seen = false;
	bool texture_seen = false;
	bool draw_seen = false;
	bool end_seen = false;
	u32 render_width = fury_half_resolution ? job->width / 2u : job->width;
	u32 render_active_height = fury_half_resolution ?
		job->height / 2u : job->height;
	u32 render_height = ALIGN(render_active_height, 16u);
	u32 render_stride = render_width * 4u;

	if (job->command_size < 32 || job->command_size > GROAD_MAX_COMMAND_BYTES ||
	    get_unaligned_le32(data) != GROAD_CMD_MAGIC ||
	    get_unaligned_le32(data + 4) != GROAD_CMD_ABI_VERSION)
		return -EINVAL;

	total_size = get_unaligned_le32(data + 8);
	command_count = get_unaligned_le32(data + 12);
	if (total_size != job->command_size || !command_count)
		return -EINVAL;

	while (offset + 8 <= total_size && seen < command_count) {
		u8 *command = data + offset;
		u32 type = get_unaligned_le32(command);
		u32 size = get_unaligned_le32(command + 4);

		if (size < 16 || (size & 15u) || size > total_size - offset)
			return -EINVAL;

		switch (type) {
		case GROAD_CMD_END:
			if (size != 16 || seen + 1 != command_count)
				return -EINVAL;
			end_seen = true;
			break;
		case GROAD_CMD_CLEAR_COLOR:
			if (size != 16)
				return -EINVAL;
			break;
		case GROAD_CMD_SET_FRAMEBUFFER:
			if (size != 32 || framebuffer_seen)
				return -EINVAL;
			put_unaligned_le64(framebuffer_vram, command + 8);
			put_unaligned_le32(render_width, command + 16);
			put_unaligned_le32(render_height, command + 20);
			put_unaligned_le32(render_stride, command + 24);
			framebuffer_seen = true;
			break;
		case GROAD_CMD_SET_PRESENT_TARGET:
			if (size != 32 || present_target_seen)
				return -EINVAL;
			put_unaligned_le64(present_target_vram, command + 8);
			put_unaligned_le32(job->width, command + 16);
			put_unaligned_le32(job->height, command + 20);
			put_unaligned_le32(job->stride, command + 24);
			present_target_seen = true;
			break;
		case GROAD_CMD_BIND_VERTEX_BUFFER: {
			u32 stride;
			u32 count;
			u32 format;

			if (size != 32 || vertex_seen)
				return -EINVAL;
			stride = get_unaligned_le32(command + 16);
			count = get_unaligned_le32(command + 20);
			format = get_unaligned_le32(command + 24);
			if (!count ||
			    !((format == GROAD_VERTEX_SCREEN_XYZI32 &&
			       stride == 16u) ||
			      (format == GROAD_VERTEX_MODEL_XYZ_Q16_16 &&
			       stride == 32u)) ||
			    (u64)stride * count > job->vertex_size)
				return -EINVAL;
			put_unaligned_le64(vertex_vram, command + 8);
			vertex_count = count;
			vertex_format = format;
			vertex_seen = true;
			break;
		}
		case GROAD_CMD_BIND_INDEX_BUFFER: {
			u32 count;
			u32 format;

			if (size != 32 || index_seen)
				return -EINVAL;
			count = get_unaligned_le32(command + 16);
			format = get_unaligned_le32(command + 20);
			if (!count ||
			    !((format == GROAD_INDEX_TRI16_COLOR32 &&
			       !(count % 3u) &&
			       (u64)(count / 3u) * 16u <= job->index_size) ||
			      (format == GROAD_INDEX_DRAW_ARRAYS_V1 &&
			       (u64)count * GROAD_DRAW_ARRAYS_BYTES <=
				job->index_size)))
				return -EINVAL;
			put_unaligned_le64(index_vram, command + 8);
			index_count = count;
			index_format = format;
			index_seen = true;
			break;
		}
		case GROAD_CMD_BIND_TEXTURE_TABLE: {
			u32 count = get_unaligned_le32(command + 16);
			u32 stride = get_unaligned_le32(command + 20);
			u32 generation = get_unaligned_le32(command + 24);
			u32 format = get_unaligned_le32(command + 28);

			if (size != 32 || texture_seen || !count || count > 4096u ||
			    stride != GROAD_TEXTURE_DESCRIPTOR_BYTES || !generation ||
			    format != GROAD_TEXTURE_DESCRIPTOR_V1 ||
			    (u64)count * GROAD_TEXTURE_DESCRIPTOR_BYTES !=
				job->texture_desc_size)
				return -EINVAL;
			put_unaligned_le64(texture_desc_vram, command + 8);
			generation = groad_bind_texture_cache_epoch(
				job, texture_desc_vram, texture_vram, generation);
			put_unaligned_le32(generation, command + 24);
			texture_count = count;
			texture_seen = true;
			break;
		}
		case GROAD_CMD_DRAW_INDEXED:
			if (size != 32 || draw_seen || !vertex_seen || !index_seen ||
			    get_unaligned_le32(command + 8) != 0u ||
			    (s32)get_unaligned_le32(command + 16) != 0)
				return -EINVAL;
			draw_index_count = get_unaligned_le32(command + 12);
			if (!draw_index_count || draw_index_count % 3u ||
			    (index_format == GROAD_INDEX_TRI16_COLOR32 &&
			     draw_index_count != index_count))
				return -EINVAL;
			draw_seen = true;
			break;
		case GROAD_CMD_FENCE:
			if (size != 16)
				return -EINVAL;
			break;
		default:
			return -EINVAL;
		}

		offset += size;
		seen++;
		if (end_seen)
			break;
	}

	if (offset != total_size || seen != command_count || !end_seen ||
	    !framebuffer_seen || !present_target_seen || !vertex_seen ||
	    !index_seen || !draw_seen ||
	    texture_seen != !!job->texture_desc_size || !vertex_count)
		return -EINVAL;
	if (vertex_format == GROAD_VERTEX_MODEL_XYZ_Q16_16 ||
	    index_format == GROAD_INDEX_DRAW_ARRAYS_V1) {
		if (vertex_format != GROAD_VERTEX_MODEL_XYZ_Q16_16 ||
		    index_format != GROAD_INDEX_DRAW_ARRAYS_V1 ||
		    groad_validate_model_draw_data(job, vertex_count, index_count,
					   draw_index_count, texture_count))
			return -EINVAL;
		job->model_geometry_mode = true;
	} else if (groad_validate_index_data(job, vertex_count, index_count,
					     texture_count)) {
		return -EINVAL;
	}
	if (job->geometry_trace && !job->model_geometry_mode)
		return -EINVAL;
	return groad_validate_and_patch_texture_descriptors(job, texture_vram);
}

static int groad_wait_fence(struct groad_job *job, struct dma_fence *fence,
			    unsigned long deadline)
{
	long ret;
	int status;

	for (;;) {
		status = groad_context_status(job->gdev, job->ctx);
		if (status)
			return status;
		status = dma_fence_get_status(fence);
		if (status)
			return status < 0 ? status : 0;
		if (time_after_eq(jiffies, deadline))
			return -ETIMEDOUT;
		ret = dma_fence_wait_timeout(fence, true,
			min_t(unsigned long, deadline - jiffies,
			      max_t(unsigned long, 1, msecs_to_jiffies(20))));
		if (ret < 0)
			return (int)ret;
	}
}

static int groad_wait_dependencies(struct groad_job *job)
{
	unsigned long deadline = jiffies + msecs_to_jiffies(job->timeout_ms);
	unsigned int i;
	int ret = groad_context_status(job->gdev, job->ctx);

	if (ret)
		return ret;
	if (job->in_fence) {
		ret = groad_wait_fence(job, job->in_fence, deadline);
		if (ret)
			return ret;
	}
	for (i = 0; i < job->implicit_fence_count; ++i) {
		ret = groad_wait_fence(job, job->implicit_fences[i], deadline);
		if (ret)
			return ret;
	}
	return 0;
}

static const char *groad_fault_source_name(u32 source)
{
	switch (source) {
	case 1:
		return "control";
	case 2:
		return "command";
	case 3:
		return "geometry";
	case 4:
		return "raster";
	case 5:
		return "present";
	case 6:
		return "state";
	default:
		return "unknown";
	}
}

static int groad_run_job(struct groad_job *job)
{
	struct groad_drm_device *gdev = job->gdev;
	struct groad_descriptor_capture *descriptor_capture = NULL;
	struct drm_gem_dma_object *target_dma_object;
	struct drm_groad_hw_counters hw_counters_before = { 0 };
	u64 dependency_start_ns;
	u64 upload_start_ns;
	u64 hw_start_ns = 0;
	u64 present_start_ns = 0;
	u64 c2h_start_ns;
	u64 command_vram;
	u64 texture_desc_vram = 0;
	u64 target_dma;
	u64 target_vram;
	u64 vertex_vram;
	u64 index_vram;
	u64 texture_vram = 0;
	u64 framebuffer_vram;
	u32 vram_slot;
	u32 version;
	u32 seq_before;
	u32 status = 0;
	u32 seq_after = 0;
	u32 debug_state;
	unsigned long deadline;
	bool hw_started = false;
	bool recover_renderer = false;
	bool render_in_flight = false;
	bool present_seen = false;
	bool fragment_probe_armed = false;
	bool geometry_trace_armed = false;
	bool hw_counter_baseline_valid = false;
	bool fury_half_resolution;
	int ret;

	if (job->collect_stats)
		dependency_start_ns = ktime_get_ns();
	ret = groad_wait_dependencies(job);
	if (job->collect_stats) {
		job->stats.dependency_ns = ktime_get_ns() - dependency_start_ns;
		job->stats.flags |= GROAD_JOB_STATS_VALID_DEPENDENCY;
	}
	if (ret)
		return ret;

	ret = groad_dma_object_address(job->target, job->target_offset,
				       job->frame_bytes,
				       &target_dma);
	if (ret)
		return ret;
	ret = groad_vram_object_address(job->target, job->target_offset,
					job->frame_bytes, &target_vram);
	if (ret)
		return ret;
	target_dma_object = to_drm_gem_dma_obj(job->target);
	ret = groad_vram_object_address(job->command, 0, job->command_size,
					&command_vram);
	if (ret)
		return ret;
	ret = groad_vram_object_address(job->vertex, 0, job->vertex_size,
					&vertex_vram);
	if (ret)
		return ret;
	ret = groad_vram_object_address(job->index, 0, job->index_size,
					&index_vram);
	if (ret)
		return ret;
	if (job->texture_desc_size) {
		ret = groad_vram_object_address(job->texture_desc, 0,
						job->texture_desc_size,
						&texture_desc_vram);
		if (ret)
			return ret;
	}
	if (job->texture_size) {
		ret = groad_vram_object_address(job->texture, 0,
						job->texture_size, &texture_vram);
		if (ret)
			return ret;
	}
	vram_slot = (u32)atomic_inc_return(&gdev->vram_slot) & 1u;
	mutex_lock(&gdev->hw_lock);
	ret = groad_context_status(gdev, job->ctx);
	if (ret)
		goto out_unlock;
	/* Never upload over resources still owned by a previous render. */
	ret = groad_control_read_u32(gdev, GROAD_REG_STATUS, &status);
	if (ret)
		goto out_unlock;
	ret = groad_control_read_u32(gdev, GROAD_REG_DONE_SEQ, &seq_before);
	if (ret)
		goto out_unlock;
	seq_after = seq_before;
	if (status & 5u) {
		ret = status & 1u ? -EBUSY : -EIO;
		recover_renderer = true;
		goto out_unlock;
	}
	ret = groad_read_raster_identity(gdev, &version);
	if (ret)
		goto out_unlock;
	if (!groad_render_target_valid(version, job->width, job->height,
				      job->stride)) {
		ret = -EINVAL;
		goto out_unlock;
	}
	framebuffer_vram = !vram_slot ? GROAD_VRAM_FRAMEBUFFER0 :
		(groad_has_native_render_target(version) ?
		 GROAD_VRAM_NATIVE_FRAMEBUFFER1 : GROAD_VRAM_FRAMEBUFFER1);
	ret = groad_query_raster_clock(gdev, version,
				     &job->stats.hw_counters.raster_clock_hz);
	if (ret)
		goto out_unlock;
	(void)groad_control_read_u32(gdev, GROAD_REG_LANE_COUNT,
		&job->stats.hw_counters.raster_lane_count);
	fury_half_resolution = groad_uses_fury_half_resolution(version);
	if (fury_half_resolution &&
	    ((job->width & 31u) || (job->height & 1u) ||
	     job->width / 2u > GROAD_FURY_RENDER_WIDTH ||
	     job->height / 2u > GROAD_FURY_RENDER_ACTIVE_HEIGHT ||
	     ALIGN(job->height / 2u, 16u) > GROAD_FURY_RENDER_HEIGHT)) {
		ret = -EINVAL;
		goto out_unlock;
	}
	ret = groad_validate_and_patch_commands(
		job, framebuffer_vram, target_vram, vertex_vram, index_vram,
		texture_desc_vram, texture_vram, fury_half_resolution);
	if (ret)
		goto out_unlock;
	if ((job->width > GROAD_LEGACY_FB_WIDTH ||
	     job->height > GROAD_LEGACY_FB_HEIGHT) &&
	    version < GROAD_720P_VERSION) {
		ret = -EPROTO;
		goto out_unlock;
	}
	if (version < GROAD_SIGNED_TEXCOORD_VERSION) {
		ret = -EPROTO;
		goto out_unlock;
	}
	if (job->fragment_probe_enabled) {
		bool available;

		ret = groad_query_fragment_probe(gdev, version, &available);
		if (!ret && !available)
			ret = -EOPNOTSUPP;
		if (ret)
			goto out_unlock;
	}
	if (job->geometry_trace) {
		bool available;

		ret = groad_query_geometry_trace(gdev, version, &available);
		if (!ret && !available)
			ret = -EOPNOTSUPP;
		if (ret)
			goto out_unlock;
	}
	if (job->capture_descriptors) {
		descriptor_capture = kzalloc(sizeof(*descriptor_capture), GFP_KERNEL);
		if (!descriptor_capture) {
			ret = -ENOMEM;
			goto out_unlock;
		}
	}
	ret = groad_descriptor_capture_begin(job, descriptor_capture,
		texture_desc_vram, texture_vram, version);
	if (ret)
		goto out_unlock;
	if (job->collect_stats)
		upload_start_ns = ktime_get_ns();
	ret = groad_upload_object_if_dirty(job, job->vertex,
					   job->vertex_size);
	if (ret)
		goto out_upload;
	ret = groad_upload_object_if_dirty(job, job->index,
					   job->index_size);
	if (ret)
		goto out_upload;
	if (job->texture_size) {
		ret = groad_upload_object_if_dirty(job, job->texture,
						   job->texture_size);
		if (ret)
			goto out_upload;
	}
	if (job->texture_desc_size) {
		ret = groad_h2c_upload(gdev, job->texture_desc_cpu,
				       job->texture_desc_dma,
				       texture_desc_vram,
				       job->texture_desc_size,
				       job->timeout_ms);
		if (ret)
			goto out_upload;
	}
	ret = groad_h2c_upload(gdev, job->command_cpu, job->command_dma,
			       command_vram,
			       job->command_size, job->timeout_ms);

out_upload:
	if (job->collect_stats) {
		job->stats.upload_ns = ktime_get_ns() - upload_start_ns;
		job->stats.flags |= GROAD_JOB_STATS_VALID_UPLOAD;
	}
	if (ret)
		goto out_unlock;

	ret = groad_descriptor_capture_read(job, descriptor_capture,
		GROAD_DESCRIPTOR_TRACE_BEFORE);
	if (ret)
		goto out_unlock;
	if (job->collect_stats && groad_has_hw_counters(version) &&
	    !groad_collect_monotonic_hw_counters(
		    gdev, &hw_counters_before))
		hw_counter_baseline_valid = true;

	ret = groad_control_write_u32(gdev, GROAD_REG_DRAW_MODE, 2u);
	if (!ret)
		ret = groad_control_write_u32(gdev, GROAD_REG_COMMAND_LO,
			lower_32_bits(command_vram));
	if (!ret)
		ret = groad_control_write_u32(gdev, GROAD_REG_COMMAND_HI,
			upper_32_bits(command_vram));
	if (!ret)
		ret = groad_control_write_u32(gdev, GROAD_REG_COMMAND_SIZE,
					      job->command_size);
	if (!ret && job->fragment_probe_enabled) {
		u32 probe_config = BIT(31) |
			((u32)(fury_half_resolution ?
				job->fragment_probe_y / 2u :
				job->fragment_probe_y) << 16) |
			(fury_half_resolution ? job->fragment_probe_x / 2u :
				job->fragment_probe_x);
		u32 probe_readback = 0u;

		ret = groad_control_write_u32(gdev,
			GROAD_REG_FRAGMENT_PROBE_CONFIG, probe_config);
		if (!ret) {
			fragment_probe_armed = true;
			ret = groad_control_read_u32(gdev,
				GROAD_REG_FRAGMENT_PROBE_CONFIG, &probe_readback);
		}
		if (!ret && probe_readback != probe_config) {
			dev_err_ratelimited(gdev->drm.dev,
				"fragment probe config readback mismatch: wrote %#x read %#x\n",
				probe_config, probe_readback);
			ret = -EIO;
		}
		if (!ret)
			job->fragment_probe_config_verified = true;
	}
	if (!ret && job->geometry_trace) {
		u32 trace_readback = 0u;

		ret = groad_control_write_u32(gdev,
			GROAD_REG_GEOMETRY_TRACE_CONFIG, 1u);
		if (!ret) {
			geometry_trace_armed = true;
			ret = groad_control_read_u32(gdev,
				GROAD_REG_GEOMETRY_TRACE_CONFIG,
				&trace_readback);
		}
		if (!ret && trace_readback != 1u) {
			dev_err_ratelimited(gdev->drm.dev,
				"geometry trace config readback mismatch: wrote 0x1 read %#x\n",
				trace_readback);
			ret = -EIO;
		}
	}
	if (!ret)
		ret = groad_control_write_u32(gdev, GROAD_REG_START, 1u);
	if (ret)
		goto out_unlock;
	render_in_flight = true;

	if (job->collect_stats) {
		hw_start_ns = ktime_get_ns();
		hw_started = true;
	}
	deadline = jiffies + msecs_to_jiffies(job->timeout_ms);
	for (;;) {
		if (READ_ONCE(gdev->stopping)) {
			ret = -ENODEV;
			job->quarantine = true;
			goto out_hw;
		}
		if (READ_ONCE(job->ctx->cancelled)) {
			ret = -ECANCELED;
			recover_renderer = true;
			goto out_hw;
		}
		if (job->collect_stats) {
			job->stats.poll_count++;
			ret = groad_control_read_u32(gdev, GROAD_REG_DEBUG_STATE,
						     &debug_state);
			if (ret)
				goto out_hw;
			debug_state &= GROAD_RENDER_STATE_MASK;
			if (!present_seen &&
			    (debug_state == GROAD_RENDER_STATE_PRESENT_START ||
			     debug_state == GROAD_RENDER_STATE_PRESENT_WAIT)) {
				present_start_ns = ktime_get_ns();
				present_seen = true;
			}
		}
		ret = groad_control_read_u32(gdev, GROAD_REG_STATUS, &status);
		if (ret)
			goto out_hw;
		ret = groad_control_read_u32(gdev, GROAD_REG_DONE_SEQ,
					     &seq_after);
		if (ret)
			goto out_hw;
		if (status & 4u) {
			if (status & BIT(31)) {
				dev_err_ratelimited(gdev->drm.dev,
					"render fault: status=%#010x source=%u(%s) code=%u unit_state=%u axi_resp=%u render_state=%u flags=%#x seq=%u->%u\n",
					status, (status >> 27) & 0xfu,
					groad_fault_source_name((status >> 27) & 0xfu),
					(status >> 22) & 0x1fu,
					(status >> 15) & 0x7fu,
					(status >> 13) & 0x3u,
					(status >> 7) & 0x3fu,
					(status >> 4) & 0x7u,
					seq_before, seq_after);
			} else {
				dev_err_ratelimited(gdev->drm.dev,
					"render fault without hardware syndrome: status=%#010x seq=%u->%u\n",
					status, seq_before, seq_after);
			}
			ret = -EIO;
			recover_renderer = true;
			goto out_hw;
		}
		if (!(status & 1u) && seq_after != seq_before) {
			render_in_flight = false;
			break;
		}
		if (time_after(jiffies, deadline)) {
			ret = -ETIMEDOUT;
			recover_renderer = true;
			goto out_hw;
		}
		usleep_range(500, 1000);
	}

	ret = 0;
out_hw:
	if (hw_started) {
		u64 hw_end_ns = ktime_get_ns();

		job->stats.hw_ns = hw_end_ns - hw_start_ns;
		job->stats.flags |= GROAD_JOB_STATS_VALID_HW;
		if (present_seen) {
			job->stats.raster_ns = present_start_ns - hw_start_ns;
			job->stats.present_ns = hw_end_ns - present_start_ns;
			job->stats.flags |= GROAD_JOB_STATS_VALID_HW_SPLIT;
		}
	}
	if (ret)
		goto out_unlock;
	if (job->collect_stats && hw_counter_baseline_valid)
		groad_collect_job_hw_counters(gdev, &hw_counters_before,
					      &job->stats);
	if (job->collect_stats &&
	    groad_has_hw_counters(version) &&
	    version >= GROAD_GEOMETRY_DIAGNOSTICS_VERSION)
		groad_collect_geometry_diagnostics(gdev, &job->stats);
	if (job->fragment_probe_enabled) {
		ret = groad_collect_fragment_probe(gdev, version, &job->stats);
		if (ret)
			goto out_unlock;
		if (job->fragment_probe_config_verified)
			job->stats.fragment_status |=
				GROAD_FRAGMENT_STATUS_CONFIGURED;
	}
	if (job->geometry_trace) {
		if (!groad_has_stream_geometry_trace(version))
			ret = -EPROTO;
		else
			ret = groad_capture_geometry(job);
		if (ret)
			goto out_unlock;
	}
	ret = groad_descriptor_capture_read(job, descriptor_capture,
		GROAD_DESCRIPTOR_TRACE_AFTER);
	if (!ret)
		ret = groad_descriptor_capture_read(job, descriptor_capture,
			GROAD_DESCRIPTOR_TRACE_SETUP);
	if (ret)
		goto out_unlock;

	if (job->collect_stats)
		c2h_start_ns = ktime_get_ns();
	ret = groad_c2h_download(
		gdev, (u8 *)target_dma_object->vaddr + job->target_offset,
		(dma_addr_t)target_dma, target_vram, job->frame_bytes,
		job->timeout_ms);
	if (job->collect_stats) {
		job->stats.c2h_ns = ktime_get_ns() - c2h_start_ns;
		job->stats.flags |= GROAD_JOB_STATS_VALID_C2H;
	}
out_unlock:
	/* PCIe quiesce can race any MMIO read, not just the top of the poll.
	 * Once START was issued, only completion or recovery retires ownership.
	 */
	if (ret && render_in_flight)
		recover_renderer = true;
	if (gdev->dma_uncertain || job->quarantine) {
		job->quarantine = true;
		geometry_trace_armed = fragment_probe_armed = false;
	} else if (recover_renderer) {
		job->quarantine = !groad_recover_renderer(job, ret, status, seq_after);
		geometry_trace_armed = fragment_probe_armed = false;
	}
	if (geometry_trace_armed) {
		int clear_ret = groad_control_write_u32(
			gdev, GROAD_REG_GEOMETRY_TRACE_CONFIG, 0u);

		if (!ret && clear_ret)
			ret = clear_ret;
	}
	if (fragment_probe_armed) {
		int clear_ret = groad_control_write_u32(
			gdev, GROAD_REG_FRAGMENT_PROBE_CONFIG, 0u);

		if (!ret && clear_ret)
			ret = clear_ret;
	}
	if (ret && job->texture_cache_bound)
		gdev->texture_cache_binding.valid = false;
	groad_descriptor_capture_end(job, descriptor_capture, ret);
	mutex_unlock(&gdev->hw_lock);
	return ret;
}

static void groad_job_free(struct groad_job *job)
{
	unsigned int i;

	if (!job)
		return;
	for (i = 0; i < job->implicit_fence_count; ++i)
		dma_fence_put(job->implicit_fences[i]);
	kfree(job->implicit_fences);
	dma_fence_put(job->in_fence);
	drm_gem_object_put(job->command);
	drm_gem_object_put(job->vertex);
	drm_gem_object_put(job->index);
	drm_gem_object_put(job->texture_desc);
	drm_gem_object_put(job->texture);
	drm_gem_object_put(job->geometry_trace);
	drm_gem_object_put(job->target);
	if (job->command_cpu) {
		groad_dma_free(job->gdev, GROAD_MAX_COMMAND_BYTES,
				  job->command_cpu, job->command_dma);
	}
	if (job->texture_desc_cpu) {
		groad_dma_free(job->gdev, job->texture_desc_size,
				  job->texture_desc_cpu,
				  job->texture_desc_dma);
	}
	groad_context_put(job->ctx);
	if (job->out_fence)
		dma_fence_put(&job->out_fence->base);
	kfree(job);
}

static void groad_job_work(struct work_struct *work)
{
	struct groad_job *job = container_of(work, struct groad_job, work);
	u64 work_start_ns = job->collect_stats ? ktime_get_ns() : 0;
	int ret;

	if (job->collect_stats) {
		job->stats.ctx_id = job->ctx->id;
		job->stats.user_cookie = job->user_cookie;
		job->stats.queue_ns = work_start_ns - job->queued_ns;
		job->stats.flags |= GROAD_JOB_STATS_VALID_QUEUE;
	}
	ret = groad_run_job(job);
	if (job->collect_stats) {
		job->stats.result = ret;
		job->stats.total_ns = ktime_get_ns() - job->queued_ns;
		job->stats.flags |= GROAD_JOB_STATS_VALID_TOTAL;
		groad_context_store_job_stats(job->ctx, &job->stats);
	}
	if (ret)
		dma_fence_set_error(&job->out_fence->base, ret);
	dma_fence_signal(&job->out_fence->base);
	if (job->quarantine) {
		/* One active worker can fault. Further jobs fail before touching HW. */
		if (!job->gdev->quarantine_module_pin) {
			__module_get(THIS_MODULE);
			job->gdev->quarantine_module_pin = true;
		}
		list_add_tail(&job->quarantine_entry, &job->gdev->quarantined_jobs);
	} else {
		groad_job_free(job);
	}
}

static int groad_open(struct drm_device *drm, struct drm_file *file)
{
	struct groad_file *gfile;
	struct groad_drm_device *gdev = to_groad(drm);

	if (READ_ONCE(gdev->stopping) || READ_ONCE(gdev->suspending))
		return -ENODEV;
	if (READ_ONCE(gdev->wedged))
		return -EIO;

	gfile = kzalloc(sizeof(*gfile), GFP_KERNEL);
	if (!gfile)
		return -ENOMEM;
	mutex_init(&gfile->lock);
	idr_init(&gfile->contexts);
	file->driver_priv = gfile;
	return 0;
}

static void groad_postclose(struct drm_device *drm, struct drm_file *file)
{
	struct groad_file *gfile = file->driver_priv;
	struct groad_context *ctx;
	int id;

	if (!gfile)
		return;
	idr_for_each_entry(&gfile->contexts, ctx, id) {
		WRITE_ONCE(ctx->cancelled, true);
		groad_context_put(ctx);
	}
	idr_destroy(&gfile->contexts);
	kfree(gfile);
	file->driver_priv = NULL;
}

static int groad_ioctl_get_param(struct drm_device *drm, void *data,
				 struct drm_file *file)
{
	struct groad_drm_device *gdev = to_groad(drm);
	struct drm_groad_get_param *args = data;
	u32 version = 0;
	int ret = 0;

	switch (args->param) {
	case GROAD_PARAM_UAPI_VERSION:
		args->value = ((u64)GROAD_DRM_UAPI_MAJOR << 32) |
			      GROAD_DRM_UAPI_MINOR;
		break;
	case GROAD_PARAM_CAPABILITIES:
		args->value = GROAD_CAP_GEM_DMA_BUF | GROAD_CAP_SYNCOBJ |
			      GROAD_CAP_IMPLICIT_SYNC |
			      GROAD_CAP_VRAM_RESOURCES |
			      GROAD_CAP_JOB_PROFILING;
		mutex_lock(&gdev->hw_lock);
		if (!groad_read_raster_identity(gdev, &version)) {
			bool probe_available = false;
			bool trace_available = false;
			u32 light_id;

			if (!groad_control_read_u32(gdev, GROAD_REG_LIGHT_ID, &light_id) &&
			    light_id == GROAD_LIGHT_MAGIC)
				args->value |= GROAD_CAP_VERTEX_LIGHTING;
			if (groad_has_hw_counters(version))
				args->value |= GROAD_CAP_HW_COUNTERS;
			if (version >= GROAD_DDR_READBACK_VERSION)
				args->value |= GROAD_CAP_VRAM_RENDER_TARGET;
			if (version >= GROAD_VARIABLE_TARGET_VERSION)
				args->value |= GROAD_CAP_VARIABLE_RENDER_TARGET;
			if (groad_has_native_render_target(version))
				args->value |= GROAD_CAP_NATIVE_RENDER_TARGET;
			ret = groad_query_geometry_trace(gdev, version,
						 &trace_available);
			if (!ret && trace_available)
				args->value |= GROAD_CAP_GEOMETRY_TRACE |
					GROAD_CAP_DESCRIPTOR_TRACE;
			if (!ret)
				ret = groad_query_fragment_probe(gdev, version,
						 &probe_available);
			if (!ret && probe_available)
				args->value |= GROAD_CAP_FRAGMENT_PROBE;
		}
		mutex_unlock(&gdev->hw_lock);
		break;
	case GROAD_PARAM_RASTER_VERSION:
		mutex_lock(&gdev->hw_lock);
		ret = groad_read_raster_identity(gdev, &version);
		mutex_unlock(&gdev->hw_lock);
		if (!ret)
			args->value = version;
		break;
	case GROAD_PARAM_MAX_WIDTH:
		mutex_lock(&gdev->hw_lock);
		ret = groad_read_raster_identity(gdev, &version);
		mutex_unlock(&gdev->hw_lock);
		if (!ret)
			args->value = groad_has_native_render_target(version) ?
				GROAD_FB_WIDTH : (version >= GROAD_720P_VERSION ?
				GROAD_720P_FB_WIDTH : GROAD_LEGACY_FB_WIDTH);
		break;
	case GROAD_PARAM_MAX_HEIGHT:
		mutex_lock(&gdev->hw_lock);
		ret = groad_read_raster_identity(gdev, &version);
		mutex_unlock(&gdev->hw_lock);
		if (!ret)
			args->value = groad_has_native_render_target(version) ?
				GROAD_FB_HEIGHT : (version >= GROAD_720P_VERSION ?
				GROAD_720P_FB_HEIGHT : GROAD_LEGACY_FB_HEIGHT);
		break;
	case GROAD_PARAM_VRAM_TOTAL:
		args->value = GROAD_VRAM_HEAP_SIZE;
		break;
	case GROAD_PARAM_VRAM_AVAILABLE:
		args->value = GROAD_VRAM_HEAP_SIZE -
			      atomic64_read(&gdev->vram_used);
		break;
	default:
		ret = -EINVAL;
	}
	return ret;
}

static u64 groad_bo_max_size(u32 flags)
{
	switch (flags) {
	case GROAD_BO_SCANOUT:
		return GROAD_MAX_SCANOUT_BYTES;
	case GROAD_BO_COMMAND:
		return GROAD_MAX_COMMAND_BYTES;
	case GROAD_BO_VERTEX:
		return GROAD_MAX_VERTEX_BYTES;
	case GROAD_BO_INDEX:
		return GROAD_MAX_INDEX_BYTES;
	case GROAD_BO_TEXTURE_DESC:
		return min_t(u64, GROAD_MAX_TEXTURE_DESC_BYTES,
			     4096u * GROAD_TEXTURE_DESCRIPTOR_BYTES);
	case GROAD_BO_TEXTURE_DATA:
		return GROAD_MAX_TEXTURE_BYTES;
	case GROAD_BO_GEOMETRY_TRACE:
		return GROAD_GEOMETRY_DESCRIPTOR_BUFFER_BYTES;
	default:
		return 0;
	}
}

static int groad_ioctl_gem_create(struct drm_device *drm, void *data,
				  struct drm_file *file)
{
	struct groad_drm_device *gdev = to_groad(drm);
	struct drm_groad_gem_create *args = data;
	struct drm_gem_object *base;
	struct groad_gem_object *object;
	u64 max_size;
	size_t size;
	int ret;

	max_size = groad_bo_max_size(args->flags);
	if (!args->size || args->size > SIZE_MAX || !max_size ||
	    args->size > max_size)
		return -EINVAL;
	size = PAGE_ALIGN((size_t)args->size);
	if (args->flags == GROAD_BO_GEOMETRY_TRACE ||
	    args->flags == GROAD_BO_TEXTURE_DATA) {
		struct drm_gem_shmem_object *shmem_obj;

		shmem_obj = drm_gem_shmem_create(drm, size);
		if (IS_ERR(shmem_obj))
			return PTR_ERR(shmem_obj);
		base = &shmem_obj->base;
		object = to_groad_gem(base);
		object->shmem_backed = true;
		base->funcs = &groad_shmem_gem_object_funcs;
	} else {
		struct drm_gem_dma_object *dma_obj;

		dma_obj = drm_gem_dma_create(drm, size);
		if (IS_ERR(dma_obj))
			return PTR_ERR(dma_obj);
		base = &dma_obj->base;
		object = to_groad_gem(base);
		base->funcs = &groad_gem_object_funcs;
	}

	object->flags = args->flags;
	ret = groad_gem_alloc_vram(gdev, object, size);
	if (ret) {
		drm_gem_object_put(base);
		return ret;
	}
	ret = drm_gem_handle_create(file, base, &args->handle);
	drm_gem_object_put(base);
	if (!ret)
		args->size = size;
	return ret;
}

static int groad_ioctl_gem_info(struct drm_device *drm, void *data,
				struct drm_file *file)
{
	struct drm_groad_gem_info *args = data;
	struct drm_gem_object *object;
	int ret;

	object = drm_gem_object_lookup(file, args->handle);
	if (!object)
		return -ENOENT;
	ret = drm_gem_create_mmap_offset(object);
	if (!ret) {
		args->size = object->size;
		args->flags = to_groad_gem(object)->flags;
		args->mmap_offset = drm_vma_node_offset_addr(&object->vma_node);
	}
	drm_gem_object_put(object);
	return ret;
}

static struct drm_gem_object *groad_lookup_cpu_access_bo(
	struct drm_file *file, const struct drm_groad_gem_cpu_access *args)
{
	struct drm_gem_object *object;

	if (!args->handle || args->flags != GROAD_GEM_CPU_ACCESS_WRITE ||
	    !args->size || args->timeout_ms > GROAD_MAX_TIMEOUT_MS)
		return ERR_PTR(-EINVAL);
	object = drm_gem_object_lookup(file, args->handle);
	if (!object)
		return ERR_PTR(-ENOENT);
	if (object->import_attach || args->offset > object->size ||
	    args->size > object->size - args->offset) {
		drm_gem_object_put(object);
		return ERR_PTR(-EINVAL);
	}
	if (!groad_bo_uses_vram(to_groad_gem(object)->flags)) {
		drm_gem_object_put(object);
		return ERR_PTR(-EINVAL);
	}
	return object;
}

static int groad_ioctl_gem_cpu_prep(struct drm_device *drm, void *data,
				    struct drm_file *file)
{
	struct drm_groad_gem_cpu_access *args = data;
	struct drm_gem_object *object;
	unsigned long timeout;
	long ret;

	object = groad_lookup_cpu_access_bo(file, args);
	if (IS_ERR(object))
		return PTR_ERR(object);
	timeout = msecs_to_jiffies(args->timeout_ms ? args->timeout_ms : 15000u);
	ret = dma_resv_wait_timeout(object->resv, dma_resv_usage_rw(true),
				    true, timeout);
	drm_gem_object_put(object);
	if (ret < 0)
		return (int)ret;
	return ret ? 0 : -ETIMEDOUT;
}

static int groad_ioctl_gem_cpu_fini(struct drm_device *drm, void *data,
				    struct drm_file *file)
{
	struct drm_groad_gem_cpu_access *args = data;
	struct drm_gem_object *object;

	object = groad_lookup_cpu_access_bo(file, args);
	if (IS_ERR(object))
		return PTR_ERR(object);
	dma_wmb();
	atomic64_inc(&to_groad_gem(object)->content_seq);
	drm_gem_object_put(object);
	return 0;
}

static int groad_ioctl_ctx_create(struct drm_device *drm, void *data,
				  struct drm_file *file)
{
	struct drm_groad_ctx_create *args = data;
	struct groad_file *gfile = file->driver_priv;
	struct groad_drm_device *gdev = to_groad(drm);
	struct groad_context *ctx;
	int id;

	if (args->flags)
		return -EINVAL;
	ctx = kzalloc(sizeof(*ctx), GFP_KERNEL);
	if (!ctx)
		return -ENOMEM;
	kref_init(&ctx->refcount);
	spin_lock_init(&ctx->stats_lock);
	mutex_lock(&gdev->hw_lock);
	if (gdev->stopping || gdev->suspending || gdev->wedged) {
		id = (gdev->stopping || gdev->suspending) ? -ENODEV : -EIO;
		mutex_unlock(&gdev->hw_lock);
		groad_context_put(ctx);
		return id;
	}
	ctx->recovery_epoch = atomic64_read(&gdev->recovery_epoch);
	mutex_unlock(&gdev->hw_lock);

	mutex_lock(&gfile->lock);
	id = idr_alloc(&gfile->contexts, ctx, 1, 0, GFP_KERNEL);
	if (id >= 0) {
		ctx->id = id;
		args->id = id;
	}
	mutex_unlock(&gfile->lock);
	if (id < 0)
		groad_context_put(ctx);
	return id < 0 ? id : 0;
}

static int groad_ioctl_ctx_destroy(struct drm_device *drm, void *data,
				   struct drm_file *file)
{
	struct drm_groad_ctx_destroy *args = data;
	struct groad_file *gfile = file->driver_priv;
	struct groad_context *ctx;

	mutex_lock(&gfile->lock);
	ctx = idr_remove(&gfile->contexts, args->id);
	mutex_unlock(&gfile->lock);
	if (!ctx)
		return -ENOENT;
	WRITE_ONCE(ctx->cancelled, true);
	groad_context_put(ctx);
	return 0;
}

static int groad_ioctl_job_stats(struct drm_device *drm, void *data,
				 struct drm_file *file)
{
	struct drm_groad_job_stats *args = data;
	struct groad_file *gfile = file->driver_priv;
	struct drm_groad_job_stats stats;
	struct groad_context *ctx;
	int ret;

	if (!args->ctx_id || args->flags)
		return -EINVAL;

	mutex_lock(&gfile->lock);
	ctx = idr_find(&gfile->contexts, args->ctx_id);
	if (ctx)
		kref_get(&ctx->refcount);
	mutex_unlock(&gfile->lock);
	if (!ctx)
		return -ENOENT;

	ret = groad_context_lookup_job_stats(ctx, args->user_cookie, &stats);
	groad_context_put(ctx);
	if (!ret)
		*args = stats;
	return ret;
}

static struct drm_gem_object *groad_lookup_optional_bo(struct drm_file *file,
						       u32 handle,
						       u32 size)
{
	struct drm_gem_object *object;

	if (!handle && !size)
		return NULL;
	if (!handle || !size)
		return ERR_PTR(-EINVAL);
	object = drm_gem_object_lookup(file, handle);
	if (!object)
		return ERR_PTR(-ENOENT);
	if (object->import_attach || size > object->size) {
		drm_gem_object_put(object);
		return ERR_PTR(-EINVAL);
	}
	return object;
}

static int groad_job_lookup_bos(struct groad_job *job,
				struct drm_groad_exec *args,
				struct drm_file *file)
{
	job->command = groad_lookup_optional_bo(file, args->command_handle,
						     args->command_size);
	if (IS_ERR_OR_NULL(job->command)) {
		job->command = NULL;
		return -EINVAL;
	}
	job->vertex = groad_lookup_optional_bo(file, args->vertex_handle,
						    args->vertex_size);
	if (IS_ERR_OR_NULL(job->vertex)) {
		job->vertex = NULL;
		return -EINVAL;
	}
	job->index = groad_lookup_optional_bo(file, args->index_handle,
						   args->index_size);
	if (IS_ERR_OR_NULL(job->index)) {
		job->index = NULL;
		return -EINVAL;
	}
	job->texture_desc = groad_lookup_optional_bo(file,
		args->texture_desc_handle, args->texture_desc_size);
	if (IS_ERR(job->texture_desc)) {
		job->texture_desc = NULL;
		return -EINVAL;
	}
	job->texture = groad_lookup_optional_bo(file, args->texture_handle,
						     args->texture_size);
	if (IS_ERR(job->texture)) {
		job->texture = NULL;
		return -EINVAL;
	}
	job->geometry_trace = groad_lookup_optional_bo(
		file, args->geometry_trace_handle, args->geometry_trace_size);
	if (IS_ERR(job->geometry_trace)) {
		job->geometry_trace = NULL;
		return -EINVAL;
	}
	job->target = groad_lookup_optional_bo(file, args->target_handle,
						    args->stride * args->height);
	if (IS_ERR_OR_NULL(job->target)) {
		job->target = NULL;
		return -EINVAL;
	}
	if (!(to_groad_gem(job->command)->flags & GROAD_BO_COMMAND) ||
	    !(to_groad_gem(job->vertex)->flags & GROAD_BO_VERTEX) ||
	    !(to_groad_gem(job->index)->flags & GROAD_BO_INDEX) ||
	    (job->texture_desc &&
	     !(to_groad_gem(job->texture_desc)->flags & GROAD_BO_TEXTURE_DESC)) ||
	    (job->texture &&
	     !(to_groad_gem(job->texture)->flags & GROAD_BO_TEXTURE_DATA)) ||
	    (job->geometry_trace &&
	     to_groad_gem(job->geometry_trace)->flags !=
		GROAD_BO_GEOMETRY_TRACE) ||
	    !(to_groad_gem(job->target)->flags & GROAD_BO_SCANOUT))
		return -EINVAL;
	return 0;
}

static int groad_job_prepare_command(struct groad_job *job)
{
	struct drm_gem_dma_object *source = to_drm_gem_dma_obj(job->command);

	job->command_cpu = groad_dma_alloc(job->gdev,
		GROAD_MAX_COMMAND_BYTES, &job->command_dma, GFP_KERNEL);
	if (!job->command_cpu)
		return -ENOMEM;
	memcpy(job->command_cpu, source->vaddr, job->command_size);
	return 0;
}

static int groad_job_prepare_texture_descriptors(struct groad_job *job)
{
	struct drm_gem_dma_object *source;

	if (!job->texture_desc_size)
		return 0;
	source = to_drm_gem_dma_obj(job->texture_desc);
	job->texture_desc_cpu = groad_dma_alloc(job->gdev,
		job->texture_desc_size, &job->texture_desc_dma, GFP_KERNEL);
	if (!job->texture_desc_cpu)
		return -ENOMEM;
	memcpy(job->texture_desc_cpu, source->vaddr,
	       job->texture_desc_size);
	return 0;
}

static int groad_append_resv_fences(struct groad_job *job,
				    struct dma_resv *resv,
				    enum dma_resv_usage usage)
{
	struct dma_fence **fences;
	struct dma_fence **all;
	unsigned int count;
	unsigned int i;
	int ret;

	ret = dma_resv_get_fences(resv, usage, &count, &fences);
	if (ret || !count)
		return ret;
	if (count > UINT_MAX - job->implicit_fence_count) {
		ret = -EOVERFLOW;
		goto put_fences;
	}
	all = krealloc_array(job->implicit_fences,
		job->implicit_fence_count + count, sizeof(*all), GFP_KERNEL);
	if (!all) {
		ret = -ENOMEM;
		goto put_fences;
	}
	memcpy(all + job->implicit_fence_count, fences,
	       count * sizeof(*fences));
	job->implicit_fences = all;
	job->implicit_fence_count += count;
	kfree(fences);
	return 0;

put_fences:
	for (i = 0; i < count; ++i)
		dma_fence_put(fences[i]);
	kfree(fences);
	return ret;
}

static int groad_track_bo_fence(struct groad_job *job,
				struct drm_gem_object *object, bool write)
{
	enum dma_resv_usage wait_usage = dma_resv_usage_rw(write);
	enum dma_resv_usage fence_usage = write ? DMA_RESV_USAGE_WRITE :
		DMA_RESV_USAGE_READ;
	int ret;

	ret = dma_resv_lock(object->resv, NULL);
	if (ret)
		return ret;
	ret = groad_append_resv_fences(job, object->resv, wait_usage);
	if (!ret)
		ret = dma_resv_reserve_fences(object->resv, 1);
	if (!ret)
		dma_resv_add_fence(object->resv, &job->out_fence->base,
				   fence_usage);
	dma_resv_unlock(object->resv);
	return ret;
}

static int groad_attach_output_fence(struct groad_job *job,
				     struct drm_groad_exec *args,
				     struct drm_file *file)
{
	struct drm_gem_object *read_objects[] = {
		job->command,
		job->vertex,
		job->index,
		job->texture_desc,
		job->texture,
	};
	struct drm_syncobj *syncobj = NULL;
	unsigned int i;
	int ret;

	lockdep_assert_held(&job->gdev->submit_lock);
	for (i = 0; i < ARRAY_SIZE(read_objects); ++i) {
		if (!read_objects[i])
			continue;
		ret = groad_track_bo_fence(job, read_objects[i], false);
		if (ret)
			goto out_unlock;
	}
	ret = groad_track_bo_fence(job, job->target, true);
	if (ret)
		goto out_unlock;
	if (job->geometry_trace) {
		ret = groad_track_bo_fence(job, job->geometry_trace, true);
		if (ret)
			goto out_unlock;
	}

	if (!args->out_syncobj) {
		ret = 0;
		goto out_unlock;
	}
	syncobj = drm_syncobj_find(file, args->out_syncobj);
	if (!syncobj) {
		ret = -ENOENT;
		goto out_unlock;
	}
	if (args->out_point) {
		struct dma_fence_chain *chain = dma_fence_chain_alloc();

		if (!chain) {
			drm_syncobj_put(syncobj);
			ret = -ENOMEM;
			goto out_unlock;
		}
		drm_syncobj_add_point(syncobj, chain, &job->out_fence->base,
				      args->out_point);
	} else {
		drm_syncobj_replace_fence(syncobj, &job->out_fence->base);
	}
	drm_syncobj_put(syncobj);
	ret = 0;
out_unlock:
	return ret;
}

static int groad_ioctl_exec(struct drm_device *drm, void *data,
			    struct drm_file *file)
{
	struct groad_drm_device *gdev = to_groad(drm);
	struct drm_groad_exec *args = data;
	struct groad_file *gfile = file->driver_priv;
	struct groad_context *ctx;
	struct groad_job *job;
	int ret;

	if (!(args->flags & GROAD_EXEC_RELOCATABLE) ||
	    (args->flags & ~GROAD_EXEC_VALID_FLAGS) ||
	    ((args->flags & GROAD_EXEC_FRAGMENT_PROBE) &&
	     !(args->flags & GROAD_EXEC_COLLECT_STATS)) ||
	    (!!(args->flags & GROAD_EXEC_CAPTURE_GEOMETRY) !=
	     !!args->geometry_trace_handle) ||
	    ((args->flags & GROAD_EXEC_CAPTURE_DESCRIPTORS) &&
	     !(args->flags & GROAD_EXEC_CAPTURE_GEOMETRY)) ||
	    ((args->flags & GROAD_EXEC_CAPTURE_GEOMETRY) &&
	     args->geometry_trace_size !=
		((args->flags & GROAD_EXEC_CAPTURE_DESCRIPTORS) ?
		 GROAD_GEOMETRY_DESCRIPTOR_BUFFER_BYTES :
		 GROAD_GEOMETRY_TRACE_BUFFER_BYTES)) ||
	    (!(args->flags & GROAD_EXEC_CAPTURE_GEOMETRY) &&
	     args->geometry_trace_size) ||
	    ((args->flags & GROAD_EXEC_FRAGMENT_PROBE) &&
	     (args->fragment_probe_x >= args->width ||
	      args->fragment_probe_y >= args->height)) ||
	    (!(args->flags & GROAD_EXEC_FRAGMENT_PROBE) &&
	     (args->fragment_probe_x || args->fragment_probe_y)) ||
	    !args->width || args->width > GROAD_FB_WIDTH ||
	    !args->height || args->height > GROAD_FB_HEIGHT ||
	    (args->width & 15u) ||
	    args->stride < args->width * 4u ||
	    args->stride > GROAD_FB_STRIDE || (args->stride & 63u) ||
	    (args->target_offset & 15u) ||
	    !args->command_size || args->command_size > GROAD_MAX_COMMAND_BYTES ||
	    !args->vertex_size || !args->index_size ||
	    args->timeout_ms > GROAD_MAX_TIMEOUT_MS ||
	    (!args->in_syncobj && args->in_point) ||
	    (!args->out_syncobj && args->out_point))
		return -EINVAL;

	mutex_lock(&gfile->lock);
	ctx = idr_find(&gfile->contexts, args->ctx_id);
	if (ctx)
		kref_get(&ctx->refcount);
	mutex_unlock(&gfile->lock);
	if (!ctx)
		return -ENOENT;

	ret = groad_context_status(gdev, ctx);
	if (ret) {
		groad_context_put(ctx);
		return ret;
	}
	job = kzalloc(sizeof(*job), GFP_KERNEL);
	if (!job) {
		groad_context_put(ctx);
		return -ENOMEM;
	}
	INIT_WORK(&job->work, groad_job_work);
	INIT_LIST_HEAD(&job->quarantine_entry);
	job->gdev = gdev;
	job->ctx = ctx;
	job->command_size = args->command_size;
	job->vertex_size = args->vertex_size;
	job->index_size = args->index_size;
	job->texture_desc_size = args->texture_desc_size;
	job->texture_size = args->texture_size;
	job->geometry_trace_size = args->geometry_trace_size;
	job->capture_descriptors =
		(args->flags & GROAD_EXEC_CAPTURE_DESCRIPTORS) != 0;
	job->width = args->width;
	job->height = args->height;
	job->stride = args->stride;
	job->frame_bytes = args->stride * args->height;
	job->timeout_ms = args->timeout_ms ? args->timeout_ms : 15000u;
	job->target_offset = args->target_offset;
	job->user_cookie = args->user_cookie;
	job->collect_stats =
		(args->flags & GROAD_EXEC_COLLECT_STATS) != 0;
	job->fragment_probe_enabled =
		(args->flags & GROAD_EXEC_FRAGMENT_PROBE) != 0;
	job->fragment_probe_x = args->fragment_probe_x;
	job->fragment_probe_y = args->fragment_probe_y;
	job->out_fence = groad_fence_create(gdev);
	if (!job->out_fence) {
		ret = -ENOMEM;
		goto err_job;
	}
	ret = groad_job_lookup_bos(job, args, file);
	if (ret)
		goto err_job;
	if (job->frame_bytes > GROAD_FB_BYTES ||
	    job->frame_bytes > job->target->size) {
		ret = -EINVAL;
		goto err_job;
	}
	if (args->target_offset > job->target->size ||
	    job->frame_bytes >
		job->target->size - args->target_offset) {
		ret = -EINVAL;
		goto err_job;
	}
	ret = groad_job_prepare_command(job);
	if (ret)
		goto err_job;
	ret = groad_job_prepare_texture_descriptors(job);
	if (ret)
		goto err_job;
	if (args->in_syncobj) {
		ret = drm_syncobj_find_fence(file, args->in_syncobj,
					     args->in_point, 0,
					     &job->in_fence);
		if (ret)
			goto err_job;
	}
	/* Reservation dependencies and work order must be published atomically.
	 * Otherwise B can wait for A on the single worker while A is queued later.
	 */
	mutex_lock(&gdev->submit_lock);
	ret = groad_context_status(gdev, ctx);
	if (ret)
		goto err_submit;
	ret = groad_attach_output_fence(job, args, file);
	if (ret)
		goto err_submit;

	if (job->collect_stats)
		job->queued_ns = ktime_get_ns();
	queue_work(gdev->wq, &job->work);
	mutex_unlock(&gdev->submit_lock);
	return 0;

err_submit:
	mutex_unlock(&gdev->submit_lock);
err_job:
	if (job->out_fence) {
		dma_fence_set_error(&job->out_fence->base, ret);
		dma_fence_signal(&job->out_fence->base);
	}
	groad_job_free(job);
	return ret;
}

/* A render-node client supplies numerical operands only. It cannot select
 * BAR offsets, run DMA or read another context's lighting registers. All
 * inputs read by this invocation are replaced under the same device lock. */
static int groad_light_write_block(struct groad_drm_device *gdev,
				   const u32 *words, unsigned int first,
				   unsigned int count)
{
	unsigned int i;
	int ret;

	for (i = first; i < first + count; ++i) {
		ret = groad_control_write_u32(gdev, GROAD_REG_LIGHT_OPERANDS + 4 * i,
					      words[i]);
		if (ret)
			return ret;
	}
	return 0;
}

static int groad_light_execute(struct groad_drm_device *gdev,
			       struct groad_context *ctx,
			       struct drm_groad_light_vertex *args)
{
	u32 id, status, token, complete, rgba;
	u32 count = GROAD_LIGHT_HEADER_WORDS;
	u64 deadline;
	unsigned int light;
	int ret;

	lockdep_assert_held(&gdev->hw_lock);
	ret = groad_context_status(gdev, ctx);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_LIGHT_ID, &id);
	if (ret)
		return ret;
	if (id != GROAD_LIGHT_MAGIC)
		return id == U32_MAX ? -ENODEV : -EOPNOTSUPP;
	ret = groad_control_read_u32(gdev, GROAD_REG_LIGHT_STATUS, &status);
	if (ret)
		return ret;
	/* Avoid zero, PCI all-ones and any token already active/completed,
	 * including a request left by an earlier binding of the driver. */
	do {
		token = ++gdev->light_token & GROAD_LIGHT_TOKEN_MASK;
	} while (!token || token == (status & GROAD_LIGHT_TOKEN_MASK));
	ret = groad_control_write_u32(gdev, GROAD_REG_LIGHT_BEGIN, token);
	if (!ret)
		ret = groad_light_write_block(gdev, args->words, 0, GROAD_LIGHT_HEADER_WORDS);
	for (light = 0; !ret && light < 8; ++light) {
		if (args->words[0] & BIT(light)) {
			ret = groad_light_write_block(gdev, args->words,
				GROAD_LIGHT_RECORD_BASE + light * GROAD_LIGHT_RECORD_STRIDE,
				GROAD_LIGHT_RECORD_WORDS);
			count += GROAD_LIGHT_RECORD_WORDS;
		}
	}
	if (!ret)
		ret = groad_control_write_u32(gdev, GROAD_REG_LIGHT_SUBMIT, count);
	deadline = ktime_get_ns() + GROAD_LIGHT_TIMEOUT_NS;
	while (!ret) {
		ret = groad_context_status(gdev, ctx);
		if (!ret)
			ret = groad_control_read_u32(gdev, GROAD_REG_LIGHT_COMPLETE, &complete);
		if (ret || complete == token)
			break;
		if (complete == U32_MAX)
			ret = -ENODEV;
		else if (ktime_get_ns() >= deadline)
			ret = -ETIMEDOUT;
		else if (signal_pending(current))
			ret = -EINTR;
		if (ret)
			break;
		usleep_range(20, 50);
	}
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_LIGHT_COLOR, &rgba);
	if (!ret)
		ret = groad_control_read_u32(gdev, GROAD_REG_LIGHT_STATUS, &status);
	if (!ret && status != token)
		ret = -EIO;
	if (!ret)
		ret = groad_context_status(gdev, ctx);
	if (!ret)
		args->rgba = rgba;
	else
		/* Local compute only: cancel under hw_lock, no PCI DMA to drain. */
		(void)groad_control_write_u32(gdev, GROAD_REG_LIGHT_BEGIN, 0);
	return ret;
}

static int groad_ioctl_light_vertex(struct drm_device *drm, void *data,
				    struct drm_file *file)
{
	struct drm_groad_light_vertex *args = data;
	struct groad_file *gfile = file->driver_priv;
	struct groad_drm_device *gdev = to_groad(drm);
	struct groad_context *ctx;
	int ret;

	if (args->words[0] & ~0x7ffu)
		return -EINVAL;
	mutex_lock(&gfile->lock);
	ctx = idr_find(&gfile->contexts, args->ctx_id);
	if (ctx)
		kref_get(&ctx->refcount);
	mutex_unlock(&gfile->lock);
	if (!ctx)
		return -ENOENT;
	ret = mutex_lock_interruptible(&gdev->hw_lock);
	if (!ret) {
		ret = groad_light_execute(gdev, ctx, args);
		mutex_unlock(&gdev->hw_lock);
	}
	groad_context_put(ctx);
	return ret;
}

static const struct drm_ioctl_desc groad_ioctls[] = {
	DRM_IOCTL_DEF_DRV(GROAD_GET_PARAM, groad_ioctl_get_param,
			  DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_GEM_CREATE, groad_ioctl_gem_create,
			  DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_GEM_INFO, groad_ioctl_gem_info,
			  DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_CTX_CREATE, groad_ioctl_ctx_create,
			  DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_CTX_DESTROY, groad_ioctl_ctx_destroy,
			  DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_EXEC, groad_ioctl_exec, DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_LIGHT_VERTEX, groad_ioctl_light_vertex,
			  DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_GEM_CPU_PREP, groad_ioctl_gem_cpu_prep,
			  DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_GEM_CPU_FINI, groad_ioctl_gem_cpu_fini,
			  DRM_RENDER_ALLOW),
	DRM_IOCTL_DEF_DRV(GROAD_JOB_STATS, groad_ioctl_job_stats,
			  DRM_RENDER_ALLOW),
};

DEFINE_DRM_GEM_DMA_FOPS(groad_fops);

static void groad_drm_release(struct drm_device *drm)
{
	struct groad_drm_device *gdev = to_groad(drm);

	/* GEMs can outlive driver unbind. Their final put still removes VRAM
	 * nodes, so the allocator belongs to drm_device lifetime, not PCI bind.
	 */
	if (gdev->vram_initialized) {
		WARN_ON(!drm_mm_clean(&gdev->vram_mm));
		drm_mm_takedown(&gdev->vram_mm);
	}
	WARN_ON(!list_empty(&gdev->dma_buffers));
	WARN_ON(!list_empty(&gdev->quarantined_jobs));
}

static const struct drm_driver groad_drm_driver = {
	.driver_features = DRIVER_GEM | DRIVER_RENDER | DRIVER_SYNCOBJ |
			   DRIVER_SYNCOBJ_TIMELINE,
	.open = groad_open,
	.postclose = groad_postclose,
	.release = groad_drm_release,
	.ioctls = groad_ioctls,
	.num_ioctls = ARRAY_SIZE(groad_ioctls),
	.fops = &groad_fops,
	.gem_create_object = groad_gem_create_object,
	DRM_GEM_DMA_DRIVER_OPS,
	.name = GROAD_DRIVER_NAME,
	.desc = GROAD_DRIVER_DESC,
	.major = GROAD_DRM_UAPI_MAJOR,
	.minor = GROAD_DRM_UAPI_MINOR,
};

int groad_drm_register(struct xdma_pci_dev *xpdev)
{
	struct groad_drm_device *gdev;
	int user_bar_idx;
	int ret;

	if (!xpdev || !xpdev->pdev || !xpdev->xdev)
		return -EINVAL;
	if (xpdev->xdev->h2c_channel_max < 1 ||
	    xpdev->xdev->c2h_channel_max < 1) {
		dev_err(&xpdev->pdev->dev,
			"GROAD requires XDMA H2C and C2H channel 0 as its VRAM copy engines\n");
		return -ENODEV;
	}
	user_bar_idx = xpdev->xdev->user_bar_idx;
	if (user_bar_idx < 0 || user_bar_idx >= XDMA_BAR_NUM ||
	    !xpdev->xdev->bar[user_bar_idx] ||
	    pci_resource_len(xpdev->pdev, user_bar_idx) <
		GROAD_CONTROL_BAR_OFFSET + GROAD_CONTROL_BAR_SIZE) {
		dev_err(&xpdev->pdev->dev,
			"GROAD user BAR is missing or smaller than 0x%x bytes\n",
			GROAD_CONTROL_BAR_OFFSET + GROAD_CONTROL_BAR_SIZE);
		return -ENODEV;
	}

	gdev = devm_drm_dev_alloc(&xpdev->pdev->dev, &groad_drm_driver,
				  struct groad_drm_device, drm);
	if (IS_ERR(gdev)) {
		ret = PTR_ERR(gdev);
		dev_err(&xpdev->pdev->dev,
			"GROAD DRM device allocation failed: %d\n", ret);
		return ret;
	}
	gdev->xpdev = xpdev;
	gdev->user_bar = xpdev->xdev->bar[user_bar_idx];
	gdev->user_bar_size = pci_resource_len(xpdev->pdev, user_bar_idx);
	mutex_init(&gdev->submit_lock);
	mutex_init(&gdev->hw_lock);
	mutex_init(&gdev->vram_lock);
	mutex_init(&gdev->dma_buffers_lock);
	INIT_LIST_HEAD(&gdev->dma_buffers);
	INIT_LIST_HEAD(&gdev->quarantined_jobs);
	atomic64_set(&gdev->recovery_epoch, 1);
	drm_mm_init(&gdev->vram_mm, GROAD_VRAM_HEAP_START,
		    GROAD_VRAM_HEAP_SIZE);
	gdev->vram_initialized = true;
	atomic64_set(&gdev->vram_used, 0);
	atomic64_set(&gdev->object_seq, 0);
	gdev->fence_context = dma_fence_context_alloc(1);
	atomic64_set(&gdev->fence_seqno, 0);
	atomic_set(&gdev->vram_slot, -1);
	gdev->wq = alloc_ordered_workqueue("groad-render", WQ_MEM_RECLAIM);
	if (!gdev->wq) {
		dev_err(&xpdev->pdev->dev,
			"GROAD DRM render workqueue allocation failed\n");
		ret = -ENOMEM;
		goto err_vram;
	}

	ret = drm_dev_register(&gdev->drm, 0);
	if (ret) {
		dev_err(&xpdev->pdev->dev,
			"GROAD DRM device registration failed: %d\n", ret);
		goto err_wq;
	}
	gdev->registered = true;
	xpdev->groad_drm = gdev;
	dev_info(&xpdev->pdev->dev,
		 "registered GROAD DRM render node with %llu MiB managed DDR4 VRAM, H2C uploads and C2H GEM presentation\n",
		 GROAD_VRAM_HEAP_SIZE >> 20);
	return 0;

err_wq:
	destroy_workqueue(gdev->wq);
err_vram:
	drm_mm_takedown(&gdev->vram_mm);
	gdev->vram_initialized = false;
	return ret;
}

/* PM owns hw_lock and keeps admission closed. Only this path may access
 * diagnostics while stopping is set: PCI core has already restored D0/BARs.
 * Do not weaken the stopping guards used by renderer jobs or AER recovery.
 */
static unsigned int groad_pm_read(void *opaque, unsigned int reg)
{
	struct groad_drm_device *gdev = opaque;

	lockdep_assert_held(&gdev->hw_lock);
	if (!gdev->user_bar || pci_channel_offline(gdev->xpdev->pdev))
		return ~0u;
	return ioread32(gdev->user_bar + reg);
}

static void groad_pm_write(void *opaque, unsigned int reg, unsigned int value)
{
	struct groad_drm_device *gdev = opaque;

	lockdep_assert_held(&gdev->hw_lock);
	if (gdev->user_bar && !pci_channel_offline(gdev->xpdev->pdev))
		iowrite32(value, gdev->user_bar + reg);
}

static int groad_pm_wait_ready(struct groad_drm_device *gdev)
{
	u64 start = groad_recovery_milliseconds(gdev);
	u32 status = ~0u;

	/* Never touch the renderer's clock domain before independent diagnostics
	 * confirm the clocks, DDR calibration and resets. Reject poisoned reads.
	 */
	for (;;) {
		if (groad_pm_read(gdev, GROAD_DIAG_MAGIC_REG) != GROAD_DIAG_MAGIC)
			return -ENODEV;
		status = groad_pm_read(gdev, GROAD_DIAG_STATUS_REG);
		if (status != ~0u &&
		    (status & GROAD_DIAG_READY_MASK) == GROAD_DIAG_READY)
			return 0;
		if (groad_recovery_milliseconds(gdev) - start >= GROAD_PM_TIMEOUT_MS) {
			dev_err(gdev->drm.dev, "PM: GPU/DDR not ready, diagnostics=%#x\n",
				status);
			return -ETIMEDOUT;
		}
		groad_recovery_wait(gdev);
	}
}

static int groad_pm_reset_renderer(struct groad_drm_device *gdev)
{
	static const struct groad_recovery_io io = {
		.read = groad_pm_read,
		.write = groad_pm_write,
		.milliseconds = groad_recovery_milliseconds,
		.wait = groad_recovery_wait,
	};
	struct groad_recovery_result result;
	enum groad_recovery_outcome outcome;
	u32 status;
	int ret;

	outcome = groad_recovery_attempt(&io, gdev, GROAD_PM_TIMEOUT_MS, &result);
	if (outcome != GROAD_RECOVERY_OK) {
		dev_err(gdev->drm.dev,
			"PM: GPU drain/reset failed: outcome=%u status=%#x reason=%u\n",
			outcome, result.status, result.reason);
		return -EIO;
	}
	ret = groad_pm_wait_ready(gdev);
	if (ret)
		return ret;
	if (groad_pm_read(gdev, GROAD_CONTROL_BAR_OFFSET + GROAD_REG_MAGIC) !=
	    GROAD_RASTER_MAGIC ||
	    groad_pm_read(gdev, GROAD_CONTROL_BAR_OFFSET + GROAD_REG_VERSION) !=
	    gdev->pm_raster_version)
		return -ENODEV;
	status = groad_pm_read(gdev, GROAD_CONTROL_BAR_OFFSET + GROAD_REG_STATUS);
	return (status & 5u) ? -EIO : 0;
}

void groad_drm_pm_fail(struct groad_drm_device *gdev)
{
	if (!gdev)
		return;
	mutex_lock(&gdev->hw_lock);
	WRITE_ONCE(gdev->stopping, true);
	WRITE_ONCE(gdev->wedged, true);
	gdev->texture_cache_binding.valid = false;
	mutex_unlock(&gdev->hw_lock);
}

int groad_drm_pm_suspend(struct groad_drm_device *gdev)
{
	u32 recovery_magic;
	int ret;

	if (!gdev)
		return 0;
	mutex_lock(&gdev->submit_lock);
	if (READ_ONCE(gdev->stopping) || READ_ONCE(gdev->suspending) ||
	    READ_ONCE(gdev->wedged)) {
		mutex_unlock(&gdev->submit_lock);
		return -EBUSY;
	}
	WRITE_ONCE(gdev->suspending, true);
	atomic64_inc(&gdev->recovery_epoch);
	mutex_unlock(&gdev->submit_lock);
	/* Dependency waits/queued jobs stop, but active DMA/render/readback is
	 * allowed to finish with MMIO and IRQs available. Do not use AER quiesce.
	 */
	flush_workqueue(gdev->wq);
	mutex_lock(&gdev->hw_lock);
	if (READ_ONCE(gdev->stopping) || READ_ONCE(gdev->wedged) ||
	    groad_drm_has_quarantine(gdev) ||
	    xdma_device_dma_unsafe(gdev->xpdev->xdev)) {
		ret = -EIO;
		goto fail;
	}
	ret = groad_pm_wait_ready(gdev);
	if (ret)
		goto fail;
	recovery_magic = groad_pm_read(gdev, GROAD_RECOVERY_MAGIC_REG);
	if (recovery_magic == ~0u) {
		ret = -ENODEV;
		goto fail;
	}
	if (recovery_magic != GROAD_RECOVERY_MAGIC) {
		/* No hardware mutation yet. Older bitstreams can still render, but
		 * cannot provide the drain/reset proof needed for safe system sleep.
		 */
		WRITE_ONCE(gdev->suspending, false);
		ret = -EOPNOTSUPP;
		goto out;
	}
	if (groad_pm_read(gdev, GROAD_CONTROL_BAR_OFFSET + GROAD_REG_MAGIC) !=
	    GROAD_RASTER_MAGIC) {
		ret = -ENODEV;
		goto fail;
	}
	gdev->pm_raster_version = groad_pm_read(gdev,
		GROAD_CONTROL_BAR_OFFSET + GROAD_REG_VERSION);
	if (!gdev->pm_raster_version || gdev->pm_raster_version == ~0u) {
		ret = -ENODEV;
		goto fail;
	}
	ret = groad_pm_reset_renderer(gdev);
	if (ret)
		goto fail;
	gdev->texture_cache_binding.valid = false;
	WRITE_ONCE(gdev->stopping, true);
	goto out;
fail:
	WRITE_ONCE(gdev->stopping, true);
	WRITE_ONCE(gdev->wedged, true);
out:
	mutex_unlock(&gdev->hw_lock);
	if (ret)
		dev_err(gdev->drm.dev, "PM: suspend refused (%d)\n", ret);
	return ret;
}

int groad_drm_pm_resume(struct groad_drm_device *gdev)
{
	int ret = -EIO;

	if (!gdev)
		return 0;
	mutex_lock(&gdev->hw_lock);
	if (!READ_ONCE(gdev->suspending) || !READ_ONCE(gdev->stopping) ||
	    READ_ONCE(gdev->wedged) || groad_drm_has_quarantine(gdev) ||
	    xdma_device_dma_unsafe(gdev->xpdev->xdev))
		goto fail;
	ret = groad_pm_wait_ready(gdev);
	if (ret)
		goto fail;
	if (groad_pm_read(gdev, GROAD_CONTROL_BAR_OFFSET + GROAD_REG_MAGIC) !=
	    GROAD_RASTER_MAGIC ||
	    groad_pm_read(gdev, GROAD_CONTROL_BAR_OFFSET + GROAD_REG_VERSION) !=
	    gdev->pm_raster_version) {
		ret = -ENODEV;
		goto fail;
	}
	ret = groad_pm_reset_renderer(gdev);
	if (ret)
		goto fail;
	/* VRAM retention across S3 is not assumed. Existing GEMs are reuploaded
	 * by the resident_epoch check; pre-sleep contexts stay lost.
	 */
	atomic64_inc(&gdev->recovery_epoch);
	gdev->texture_cache_binding.valid = false;
	atomic_set(&gdev->vram_slot, -1);
	WRITE_ONCE(gdev->stopping, false);
	WRITE_ONCE(gdev->suspending, false);
	mutex_unlock(&gdev->hw_lock);
	dev_info(gdev->drm.dev,
		 "PM: GPU resumed; old contexts lost, VRAM uploads required\n");
	return 0;
fail:
	WRITE_ONCE(gdev->stopping, true);
	WRITE_ONCE(gdev->wedged, true);
	gdev->texture_cache_binding.valid = false;
	mutex_unlock(&gdev->hw_lock);
	dev_err(gdev->drm.dev, "PM: GPU resume failed (%d); device remains offline\n", ret);
	return ret;
}

void groad_drm_quiesce(struct groad_drm_device *gdev)
{
	if (!gdev)
		return;
	mutex_lock(&gdev->submit_lock);
	WRITE_ONCE(gdev->stopping, true);
	atomic64_inc(&gdev->recovery_epoch);
	mutex_unlock(&gdev->submit_lock);
	/* Pending dependency waits observe stopping at most 20 ms later.
	 * An active renderer job keeps its resources; no reset is attempted on
	 * a PCIe channel that may already be frozen by error recovery.
	 */
	if (gdev->wq)
		flush_workqueue(gdev->wq);
	/* Synchronous render-node requests do not run on the worker. Wait for
	 * an in-flight BAR access before XDMA can unmap or reset the device.
	 * New light requests observe stopping under hw_lock. */
	mutex_lock(&gdev->hw_lock);
	mutex_unlock(&gdev->hw_lock);
}

void groad_drm_resume(struct groad_drm_device *gdev)
{
	if (!gdev)
		return;
	WRITE_ONCE(gdev->wedged, true);
	gdev->texture_cache_binding.valid = false;
	dev_warn(gdev->drm.dev,
		 "PCIe reset does not prove GPU/DDR recovery; DRM remains offline\n");
}

bool groad_drm_has_quarantine(struct groad_drm_device *gdev)
{
	return gdev && (READ_ONCE(gdev->dma_uncertain) ||
		       !list_empty(&gdev->quarantined_jobs));
}

void groad_drm_unregister(struct groad_drm_device *gdev)
{
	if (!gdev)
		return;
	groad_drm_quiesce(gdev);
	if (gdev->registered) {
		drm_dev_unplug(&gdev->drm);
		gdev->registered = false;
	}
	if (gdev->wq) {
		flush_workqueue(gdev->wq);
		destroy_workqueue(gdev->wq);
		gdev->wq = NULL;
	}
	if (!list_empty(&gdev->quarantined_jobs))
		dev_err(gdev->drm.dev,
			"retaining uncertain GPU/DMA resources; no bus-stop proof at unbind\n");
	gdev->user_bar = NULL;
}
