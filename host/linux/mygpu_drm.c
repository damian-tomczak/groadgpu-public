#define _GNU_SOURCE

#include "mygpu_drm.h"
#include "mygpu_descriptor_trace.h"
#include "mygpu_cmd.h"
#include "mygpu_geometry_trace.h"

#include <drm/groad_drm.h>
#include "groad_raster_caps.h"

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/sync_file.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <xf86drm.h>

#define MYGPU_DRM_DRIVER_NAME "groad"
#define MYGPU_DRM_RENDER_FIRST 128
#define MYGPU_DRM_RENDER_LAST 191

static uint64_t monotonic_ns(void)
{
    struct timespec now;

    clock_gettime(CLOCK_MONOTONIC, &now);
    return (uint64_t)now.tv_sec * 1000000000ull + (uint64_t)now.tv_nsec;
}

static bool raster_uses_fury_half_resolution(uint32_t version)
{
    uint32_t family = version >> 16;

    return !groad_has_native_render_target(version) &&
        (family == 0x000eu || family == 0x000fu) &&
        (version & 0xffffu) >= MYGPU_RASTER_FURY_HALF_RES_REVISION;
}

static bool raster_has_stream_geometry_trace(uint32_t version)
{
    uint32_t family = version >> 16;

    if (family == 0x000fu) {
        return version >=
            MYGPU_RASTER_GEOMETRY_TRACE_SINK_CLOCK_VERSION;
    }
    if (family == 0x000eu) {
        return version >= MYGPU_RASTER_GEOMETRY_TRACE_SINK_VERSION;
    }
    return false;
}

static int ioctl_retry(int fd, unsigned long request, void *arg)
{
    int rc;

    do {
        rc = drmIoctl(fd, request, arg);
    } while (rc < 0 && errno == EINTR);
    return rc;
}

static bool fd_is_groad(int fd)
{
    drmVersionPtr version = drmGetVersion(fd);
    bool matches = false;

    if (version && version->name) {
        matches = version->name_len == strlen(MYGPU_DRM_DRIVER_NAME) &&
                  memcmp(version->name, MYGPU_DRM_DRIVER_NAME,
                         version->name_len) == 0;
    }
    drmFreeVersion(version);
    return matches;
}

static int open_groad_node(const char *preferred, char *path_out,
                           size_t path_size)
{
    char path[128];
    int fd;

    if (preferred && preferred[0] != '\0') {
        fd = open(preferred, O_RDWR | O_CLOEXEC);
        if (fd < 0) {
            return -1;
        }
        if (!fd_is_groad(fd)) {
            close(fd);
            errno = ENODEV;
            return -1;
        }
        snprintf(path_out, path_size, "%s", preferred);
        return fd;
    }

    for (int minor = MYGPU_DRM_RENDER_FIRST;
         minor <= MYGPU_DRM_RENDER_LAST; ++minor) {
        snprintf(path, sizeof(path), "/dev/dri/renderD%d", minor);
        fd = open(path, O_RDWR | O_CLOEXEC);
        if (fd < 0) {
            continue;
        }
        if (fd_is_groad(fd)) {
            snprintf(path_out, path_size, "%s", path);
            return fd;
        }
        close(fd);
    }

    errno = ENODEV;
    return -1;
}

static int groad_get_param(int fd, uint32_t param, uint64_t *value)
{
    struct drm_groad_get_param args = {
        .param = param,
    };

    if (ioctl_retry(fd, DRM_IOCTL_GROAD_GET_PARAM, &args) != 0) {
        return -1;
    }
    *value = args.value;
    return 0;
}

static int device_open_failed(struct mygpu_drm_device *device,
                              const char *preferred_node,
                              const char *stage, int error)
{
    const char *node = "auto";

    if (device && device->node[0] != '\0') {
        node = device->node;
    } else if (preferred_node && preferred_node[0] != '\0') {
        node = preferred_node;
    }
    if (error == 0) {
        error = EIO;
    }
    fprintf(stderr,
            "GROAD DRM init failed: stage=%s node=%s errno=%d (%s)\n",
            stage, node, error, strerror(error));
    mygpu_drm_device_close(device);
    errno = error;
    return -1;
}

static int render_operation_failed(const struct mygpu_drm_device *device,
                                   const char *stage, int error)
{
    const char *node = "unopened";
    uint32_t raster_version = 0;

    if (device) {
        if (device->node[0] != '\0') {
            node = device->node;
        }
        raster_version = device->raster_version;
    }
    if (error == 0) {
        error = EIO;
    }
    fprintf(stderr,
            "GROAD DRM render failed: stage=%s node=%s "
            "raster=0x%08x errno=%d (%s)\n",
            stage, node, raster_version, error, strerror(error));
    errno = error;
    return -1;
}

static void bo_destroy(struct mygpu_drm_device *device,
                       struct mygpu_drm_bo *bo)
{
    if (!device || !bo) {
        return;
    }
    if (bo->map && bo->map != MAP_FAILED) {
        munmap(bo->map, (size_t)bo->size);
    }
    if (bo->prime_fd >= 0) {
        close(bo->prime_fd);
    }
    if (device->fd >= 0 && bo->handle) {
        drmCloseBufferHandle(device->fd, bo->handle);
    }
    memset(bo, 0, sizeof(*bo));
    bo->prime_fd = -1;
}

static int bo_create(struct mygpu_drm_device *device,
                     struct mygpu_drm_bo *bo, uint64_t size,
                     uint32_t flags, bool export_prime)
{
    struct drm_groad_gem_create create = {
        .size = size,
        .flags = flags,
    };
    struct drm_groad_gem_info info;
    int saved_errno;

    if (!device || device->fd < 0 || !bo || size == 0) {
        errno = EINVAL;
        return -1;
    }
    memset(bo, 0, sizeof(*bo));
    bo->prime_fd = -1;
    if (ioctl_retry(device->fd, DRM_IOCTL_GROAD_GEM_CREATE, &create) != 0) {
        return -1;
    }
    bo->handle = create.handle;
    bo->flags = flags;
    bo->size = create.size;

    memset(&info, 0, sizeof(info));
    info.handle = bo->handle;
    if (ioctl_retry(device->fd, DRM_IOCTL_GROAD_GEM_INFO, &info) != 0) {
        goto fail;
    }
    bo->mmap_offset = info.mmap_offset;
    bo->map = mmap(NULL, (size_t)bo->size, PROT_READ | PROT_WRITE,
                   MAP_SHARED, device->fd, (off_t)bo->mmap_offset);
    if (bo->map == MAP_FAILED) {
        bo->map = NULL;
        goto fail;
    }
    if (export_prime &&
        drmPrimeHandleToFD(device->fd, bo->handle,
                           DRM_CLOEXEC | DRM_RDWR, &bo->prime_fd) != 0) {
        goto fail;
    }
    return 0;

fail:
    saved_errno = errno;
    bo_destroy(device, bo);
    errno = saved_errno;
    return -1;
}

static int bo_ensure(struct mygpu_drm_device *device,
                     struct mygpu_drm_bo *bo, uint64_t size,
                     uint32_t flags)
{
    if (size == 0) {
        bo_destroy(device, bo);
        return 0;
    }
    if (bo->handle && bo->size >= size && bo->flags == flags) {
        return 0;
    }
    bo_destroy(device, bo);
    return bo_create(device, bo, size, flags, false);
}

static int bo_cpu_access(struct mygpu_drm_device *device,
                         struct mygpu_drm_bo *bo, uint64_t size,
                         unsigned timeout_ms, bool begin)
{
    struct drm_groad_gem_cpu_access access = {
        .handle = bo->handle,
        .flags = GROAD_GEM_CPU_ACCESS_WRITE,
        .size = size,
        .timeout_ms = timeout_ms,
    };
    unsigned long request = begin ? DRM_IOCTL_GROAD_GEM_CPU_PREP :
                                    DRM_IOCTL_GROAD_GEM_CPU_FINI;

    return ioctl_retry(device->fd, request, &access);
}

static int bo_update(struct mygpu_drm_device *device,
                     struct mygpu_drm_bo *bo, const void *data,
                     uint64_t size, unsigned timeout_ms)
{
    if (!device || !bo || !bo->handle || !bo->map || !data ||
        !size || size > bo->size) {
        errno = EINVAL;
        return -1;
    }
    if (bo->valid_size == size && memcmp(bo->map, data, (size_t)size) == 0) {
        return 0;
    }
    if (bo_cpu_access(device, bo, size, timeout_ms, true) != 0) {
        return -1;
    }
    memcpy(bo->map, data, (size_t)size);
    __sync_synchronize();
    if (bo_cpu_access(device, bo, size, timeout_ms, false) != 0) {
        bo->valid_size = 0;
        return -1;
    }
    bo->valid_size = size;
    return 0;
}

int mygpu_drm_device_open(struct mygpu_drm_device *device,
                          const char *preferred_node, bool quiet)
{
    struct drm_groad_ctx_create create = {0};
    uint64_t uapi_version = 0;
    uint64_t raster_version = 0;
    const uint64_t required_capabilities =
        GROAD_CAP_GEM_DMA_BUF | GROAD_CAP_SYNCOBJ |
        GROAD_CAP_VRAM_RENDER_TARGET | GROAD_CAP_VRAM_RESOURCES |
        GROAD_CAP_JOB_PROFILING | GROAD_CAP_VARIABLE_RENDER_TARGET;
    uint64_t max_width = 0;
    uint64_t max_height = 0;

    if (!device) {
        errno = EINVAL;
        return -1;
    }
    memset(device, 0, sizeof(*device));
    device->fd = -1;
    device->command.prime_fd = -1;
    device->vertices.prime_fd = -1;
    device->indices.prime_fd = -1;
    device->texture_descriptors.prime_fd = -1;
    device->texture_data.prime_fd = -1;
    device->geometry_trace.prime_fd = -1;
    device->quiet = quiet;

    device->fd = open_groad_node(preferred_node, device->node,
                                 sizeof(device->node));
    if (device->fd < 0) {
        return device_open_failed(device, preferred_node,
                                  "discover-render-node", errno);
    }
    if (groad_get_param(device->fd, GROAD_PARAM_UAPI_VERSION,
                        &uapi_version) != 0) {
        return device_open_failed(device, preferred_node,
                                  "get-uapi-version", errno);
    }
    if (groad_get_param(device->fd, GROAD_PARAM_CAPABILITIES,
                        &device->capabilities) != 0) {
        return device_open_failed(device, preferred_node,
                                  "get-capabilities", errno);
    }
    if (groad_get_param(device->fd, GROAD_PARAM_VRAM_TOTAL,
                        &device->vram_total) != 0 ||
        groad_get_param(device->fd, GROAD_PARAM_VRAM_AVAILABLE,
                        &device->vram_available) != 0) {
        return device_open_failed(device, preferred_node,
                                  "get-vram-info", errno);
    }
    if (groad_get_param(device->fd, GROAD_PARAM_RASTER_VERSION,
                        &raster_version) != 0) {
        return device_open_failed(device, preferred_node,
                                  "read-raster-identity", errno);
    }
    if (groad_get_param(device->fd, GROAD_PARAM_MAX_WIDTH, &max_width) != 0 ||
        groad_get_param(device->fd, GROAD_PARAM_MAX_HEIGHT, &max_height) != 0) {
        return device_open_failed(device, preferred_node,
                                  "get-render-limits", errno);
    }
    if ((uint32_t)(uapi_version >> 32) != GROAD_DRM_UAPI_MAJOR ||
        (uint32_t)uapi_version < GROAD_DRM_DRAW_MIN_MINOR ||
        (device->capabilities & required_capabilities) !=
            required_capabilities || !device->vram_total ||
        raster_version < MYGPU_RASTER_SIGNED_TEXCOORD_VERSION ||
        !max_width || max_width > UINT32_MAX ||
        !max_height || max_height > UINT32_MAX) {
        fprintf(stderr,
                "GROAD DRM protocol mismatch: uapi=%" PRIu64 ".%" PRIu64
                " raster=0x%08" PRIx64 "/0x%08x"
                " caps=0x%016" PRIx64 " required=0x%016" PRIx64 "\n",
                uapi_version >> 32,
                (uint64_t)(uapi_version & 0xffffffffull),
                raster_version, MYGPU_RASTER_SIGNED_TEXCOORD_VERSION,
                device->capabilities, required_capabilities);
        return device_open_failed(device, preferred_node,
                                  "validate-uapi-capabilities",
                                  EPROTONOSUPPORT);
    }
    if (groad_has_native_render_target((uint32_t)raster_version) &&
        !(device->capabilities & GROAD_CAP_NATIVE_RENDER_TARGET)) {
        fprintf(stderr, "Native-resolution bitstream requires an updated GROAD driver.\n");
        return device_open_failed(device, preferred_node,
                                  "native-target-driver", EPROTONOSUPPORT);
    }
    device->raster_version = (uint32_t)raster_version;
    device->max_width = (uint32_t)max_width;
    device->max_height = (uint32_t)max_height;
    if (ioctl_retry(device->fd, DRM_IOCTL_GROAD_CTX_CREATE, &create) != 0) {
        return device_open_failed(device, preferred_node,
                                  "create-context", errno);
    }
    device->ctx_id = create.id;

    if (!quiet) {
        printf("GROAD DRM: node=%s uapi=%" PRIu64 ".%" PRIu64
               " raster=0x%08x caps=0x%016" PRIx64
               " max=%ux%u vram=%" PRIu64 "/%" PRIu64 " MiB free/total\n",
               device->node, uapi_version >> 32,
               (uint64_t)(uapi_version & 0xffffffffull),
               device->raster_version,
               device->capabilities,
               device->max_width, device->max_height,
               device->vram_available >> 20,
               device->vram_total >> 20);
        fflush(stdout);
    }
    return 0;
}

void mygpu_drm_device_close(struct mygpu_drm_device *device)
{
    if (!device) {
        return;
    }
    bo_destroy(device, &device->geometry_trace);
    bo_destroy(device, &device->texture_data);
    bo_destroy(device, &device->texture_descriptors);
    bo_destroy(device, &device->indices);
    bo_destroy(device, &device->vertices);
    bo_destroy(device, &device->command);
    mygpu_submission_texture_cache_destroy(&device->texture_pack_cache);
    if (device->fd >= 0 && device->ctx_id) {
        struct drm_groad_ctx_destroy destroy = {
            .id = device->ctx_id,
        };

        (void)ioctl_retry(device->fd, DRM_IOCTL_GROAD_CTX_DESTROY,
                          &destroy);
    }
    if (device->fd >= 0) {
        close(device->fd);
    }
    memset(device, 0, sizeof(*device));
    device->fd = -1;
}

int mygpu_drm_light_vertex(struct mygpu_drm_device *device,
                           const uint32_t words[GROAD_LIGHT_PACKET_WORDS],
                           uint32_t *argb)
{
    _Static_assert(GROAD_LIGHT_PACKET_WORDS == GROAD_LIGHT_WORDS,
                   "Lighting layout and DRM request must agree");
    if (!device || device->fd < 0 || !device->ctx_id || !words || !argb) {
        errno = EINVAL;
        return -1;
    }
    if (!(device->capabilities & GROAD_CAP_VERTEX_LIGHTING)) {
        errno = EOPNOTSUPP;
        return -1;
    }
    struct drm_groad_light_vertex request;
    request.ctx_id = device->ctx_id;
    request.rgba = 0;
    memcpy(request.words, words, sizeof(request.words));
    if (ioctl_retry(device->fd, DRM_IOCTL_GROAD_LIGHT_VERTEX, &request) != 0)
        return -1;
    *argb = request.rgba;
    return 0;
}

int mygpu_drm_target_create(struct mygpu_drm_device *device,
                            struct mygpu_drm_target *target,
                            uint32_t surface_width,
                            uint32_t surface_height,
                            uint32_t content_width,
                            uint32_t content_height,
                            uint32_t stride,
                            uint64_t content_offset)
{
    uint64_t size;

    if (!device || !target || !surface_width || !surface_height ||
        !content_width || !content_height ||
        content_width > device->max_width ||
        content_height > device->max_height ||
        !groad_render_target_valid(device->raster_version, content_width,
                                   content_height, stride) ||
        surface_width < content_width ||
        surface_width > UINT32_MAX / 4u ||
        stride < surface_width * 4u ||
        stride > device->max_width * 4u ||
        (stride & 63u) ||
        (uint64_t)stride > UINT64_MAX / surface_height) {
        errno = EINVAL;
        return -1;
    }
    memset(target, 0, sizeof(*target));
    target->bo.prime_fd = -1;
    size = (uint64_t)stride * surface_height;
    if (content_offset > size ||
        (uint64_t)content_width * 4u > stride ||
        (uint64_t)content_height * stride > size - content_offset) {
        errno = EINVAL;
        return -1;
    }
    if (bo_create(device, &target->bo, size, GROAD_BO_SCANOUT, true) != 0) {
        return -1;
    }
    if (drmSyncobjCreate(device->fd, 0, &target->syncobj) != 0) {
        int saved_errno = errno;

        bo_destroy(device, &target->bo);
        errno = saved_errno;
        return -1;
    }
    target->width = content_width;
    target->height = content_height;
    target->stride = stride;
    target->content_offset = content_offset;
    memset(target->bo.map, 0, (size_t)target->bo.size);
    return 0;
}

void mygpu_drm_target_destroy(struct mygpu_drm_device *device,
                              struct mygpu_drm_target *target)
{
    if (!device || !target) {
        return;
    }
    if (device->fd >= 0 && target->syncobj) {
        drmSyncobjDestroy(device->fd, target->syncobj);
    }
    bo_destroy(device, &target->bo);
    memset(target, 0, sizeof(*target));
    target->bo.prime_fd = -1;
}

static int prepare_submission_bos(struct mygpu_drm_device *device,
                                  const struct mygpu_submission_blob *blob)
{
    if (bo_ensure(device, &device->command, blob->command_size,
                  GROAD_BO_COMMAND) != 0 ||
        bo_ensure(device, &device->vertices, blob->vertex_size,
                  GROAD_BO_VERTEX) != 0 ||
        bo_ensure(device, &device->indices, blob->index_size,
                  GROAD_BO_INDEX) != 0 ||
        bo_ensure(device, &device->texture_descriptors,
                  blob->texture_descriptor_size,
                  GROAD_BO_TEXTURE_DESC) != 0 ||
        bo_ensure(device, &device->texture_data, blob->texture_size,
                  GROAD_BO_TEXTURE_DATA) != 0) {
        return -1;
    }
    return 0;
}

int mygpu_drm_submit_scene(struct mygpu_drm_device *device,
                           struct mygpu_drm_target *target,
                           const struct mygpu_hw_scene *scene,
                           bool collect_stats,
                           bool capture_geometry,
                           bool capture_descriptors,
                           const struct mygpu_fragment_probe_request *probe,
                           unsigned timeout_ms,
                           uint64_t *submit_ns)
{
    struct mygpu_submission_blob blob;
    struct drm_groad_exec exec;
    uint64_t start_ns = submit_ns ? monotonic_ns() : 0;
    uint64_t user_cookie;
    bool texture_bos_current;
    uint32_t trace_bytes = capture_descriptors ?
        GROAD_GEOMETRY_DESCRIPTOR_BUFFER_BYTES : GROAD_GEOMETRY_TRACE_BUFFER_BYTES;

    if (submit_ns) {
        *submit_ns = 0;
    }
    if (!device || device->fd < 0 || !target || !target->bo.handle ||
        !target->syncobj || !scene) {
        return render_operation_failed(device, "validate-submit", EINVAL);
    }
    if (capture_geometry &&
        (!(device->capabilities & GROAD_CAP_GEOMETRY_TRACE) ||
         !raster_has_stream_geometry_trace(device->raster_version))) {
        return render_operation_failed(device, "geometry-trace-capability",
                                       EPROTONOSUPPORT);
    }
    if (capture_descriptors && (!capture_geometry ||
        !(device->capabilities & GROAD_CAP_DESCRIPTOR_TRACE))) {
        fprintf(stderr, "Descriptor capture needs GROAD KMD UAPI 1.20 or newer; "
                "pull, install-driver and reboot. No new bitstream is needed.\n");
        return render_operation_failed(device, "descriptor-trace-capability",
                                       EPROTONOSUPPORT);
    }
    if (probe && probe->enabled &&
        (!(device->capabilities & GROAD_CAP_FRAGMENT_PROBE) ||
         device->raster_version < MYGPU_RASTER_FRAGMENT_PROBE_VERSION)) {
        fprintf(stderr, "This bitstream does not expose the fragment probe; "
                "use a probe-capable image and matching KMD.\n");
        return render_operation_failed(device, "fragment-probe-capability",
                                       EPROTONOSUPPORT);
    }
    if (mygpu_build_relocatable_submission_scaled_for_version_cached(
            scene,
            raster_uses_fury_half_resolution(device->raster_version) ?
                2u : 1u,
            device->raster_version, &device->texture_pack_cache,
            &blob) != 0) {
        return render_operation_failed(device, "build-submission", errno);
    }
    if (prepare_submission_bos(device, &blob) != 0) {
        int saved_errno = errno;

        mygpu_submission_blob_destroy(&blob);
        return render_operation_failed(device, "prepare-bos", saved_errno);
    }
    if (capture_geometry &&
        bo_ensure(device, &device->geometry_trace,
                  trace_bytes,
                  GROAD_BO_GEOMETRY_TRACE) != 0) {
        int saved_errno = errno;

        mygpu_submission_blob_destroy(&blob);
        return render_operation_failed(device, "prepare-geometry-trace-bo",
                                       saved_errno);
    }

    texture_bos_current = blob.texture_cache_hit &&
        device->uploaded_texture_signature == blob.texture_signature &&
        device->texture_descriptors.valid_size ==
            blob.texture_descriptor_size &&
        device->texture_data.valid_size == blob.texture_size;
    if (bo_update(device, &device->command, blob.command,
                  blob.command_size, timeout_ms) != 0 ||
        bo_update(device, &device->vertices, blob.vertices,
                  blob.vertex_size, timeout_ms) != 0 ||
        bo_update(device, &device->indices, blob.indices,
                  blob.index_size, timeout_ms) != 0) {
        int saved_errno = errno;

        mygpu_submission_blob_destroy(&blob);
        return render_operation_failed(device, "update-staging-bos",
                                       saved_errno);
    }
    if (blob.texture_descriptor_size && !texture_bos_current) {
        if (bo_update(device, &device->texture_descriptors,
                      blob.texture_descriptors,
                      blob.texture_descriptor_size, timeout_ms) != 0 ||
            bo_update(device, &device->texture_data, blob.texture_data,
                      blob.texture_size, timeout_ms) != 0) {
            int saved_errno = errno;

            mygpu_submission_blob_destroy(&blob);
            return render_operation_failed(device, "update-texture-bos",
                                           saved_errno);
        }
        device->uploaded_texture_signature = blob.texture_signature;
    }

    if (drmSyncobjReset(device->fd, &target->syncobj, 1) != 0) {
        int saved_errno = errno;

        mygpu_submission_blob_destroy(&blob);
        return render_operation_failed(device, "reset-syncobj", saved_errno);
    }
    memset(&exec, 0, sizeof(exec));
    exec.ctx_id = device->ctx_id;
    exec.flags = GROAD_EXEC_RELOCATABLE;
    if (collect_stats) {
        exec.flags |= GROAD_EXEC_COLLECT_STATS;
    }
    if (capture_geometry) {
        struct drm_groad_geometry_trace *trace =
            device->geometry_trace.map;

        trace->magic = 0;
        __sync_synchronize();
        exec.flags |= GROAD_EXEC_CAPTURE_GEOMETRY;
        exec.geometry_trace_handle = device->geometry_trace.handle;
        exec.geometry_trace_size = trace_bytes;
        if (capture_descriptors) {
            struct drm_groad_descriptor_trace *descriptors = (void *)(
                (unsigned char *)trace + GROAD_GEOMETRY_TRACE_BUFFER_BYTES);

            descriptors->magic = 0;
            __sync_synchronize();
            exec.flags |= GROAD_EXEC_CAPTURE_DESCRIPTORS;
        }
    }
    if (probe && probe->enabled) {
        exec.flags |= GROAD_EXEC_FRAGMENT_PROBE;
        exec.fragment_probe_x = probe->x;
        exec.fragment_probe_y = probe->y;
    }
    exec.command_handle = device->command.handle;
    exec.command_size = (uint32_t)blob.command_size;
    exec.vertex_handle = device->vertices.handle;
    exec.vertex_size = (uint32_t)blob.vertex_size;
    exec.index_handle = device->indices.handle;
    exec.index_size = (uint32_t)blob.index_size;
    exec.texture_desc_handle = device->texture_descriptors.handle;
    exec.texture_desc_size = (uint32_t)blob.texture_descriptor_size;
    exec.texture_handle = device->texture_data.handle;
    exec.texture_size = (uint32_t)blob.texture_size;
    exec.target_handle = target->bo.handle;
    exec.width = target->width;
    exec.height = target->height;
    exec.stride = target->stride;
    exec.target_offset = target->content_offset;
    exec.out_syncobj = target->syncobj;
    exec.timeout_ms = timeout_ms;
    user_cookie = __atomic_add_fetch(&device->next_user_cookie, 1u,
                                     __ATOMIC_RELAXED);
    if (user_cookie == 0) {
        user_cookie = __atomic_add_fetch(&device->next_user_cookie, 1u,
                                         __ATOMIC_RELAXED);
    }
    exec.user_cookie = user_cookie;

    mygpu_submission_blob_destroy(&blob);
    if (ioctl_retry(device->fd, DRM_IOCTL_GROAD_EXEC, &exec) != 0) {
        return render_operation_failed(device, "exec-ioctl", errno);
    }
    target->last_user_cookie = user_cookie;
    if (submit_ns) {
        *submit_ns = monotonic_ns() - start_ns;
    }
    return 0;
}

int mygpu_drm_write_descriptor_trace(struct mygpu_drm_device *device,
                                     const struct mygpu_drm_target *target,
                                     const char *path)
{
    uint32_t first = 0;
    uint32_t syncobj;

    if (!device || !target || !device->geometry_trace.map ||
        device->geometry_trace.size < GROAD_GEOMETRY_DESCRIPTOR_BUFFER_BYTES) {
        errno = EINVAL;
        return -1;
    }
    /* A wait timeout must not race an unfinished KMD capture. An error fence
     * still permits exporting the completed, explicitly partial snapshot. */
    syncobj = target->syncobj;
    if (drmSyncobjWait(device->fd, &syncobj, 1, 0,
                      DRM_SYNCOBJ_WAIT_FLAGS_WAIT_ALL, &first) != 0)
        return -1;
    __sync_synchronize();
    return mygpu_descriptor_trace_write(path,
        (unsigned char *)device->geometry_trace.map + GROAD_GEOMETRY_TRACE_BUFFER_BYTES,
        device->geometry_trace.size - GROAD_GEOMETRY_TRACE_BUFFER_BYTES,
        target->last_user_cookie);
}

static int geometry_trace_validate(
    const struct mygpu_drm_device *device,
    const struct mygpu_drm_target *target,
    const struct drm_groad_geometry_trace *trace)
{
    uint64_t vertex_end;
    uint64_t primitive_end;

    if (!device || !target || !trace ||
        trace->magic != GROAD_GEOMETRY_TRACE_MAGIC ||
        trace->version != GROAD_GEOMETRY_TRACE_VERSION ||
        trace->header_size != sizeof(*trace) ||
        !(trace->flags & GROAD_GEOMETRY_TRACE_MODEL_SPACE) ||
        trace->vertex_count > GROAD_GEOMETRY_TRACE_MAX_VERTICES ||
        trace->primitive_count > GROAD_GEOMETRY_TRACE_MAX_PRIMITIVES ||
        trace->vertex_stride != GROAD_GEOMETRY_TRACE_VERTEX_STRIDE ||
        trace->primitive_stride != GROAD_GEOMETRY_TRACE_PRIMITIVE_STRIDE ||
        trace->vertex_offset != GROAD_GEOMETRY_TRACE_VERTEX_OFFSET ||
        trace->primitive_offset != GROAD_GEOMETRY_TRACE_PRIMITIVE_OFFSET ||
        trace->vertex_bytes !=
            (uint64_t)trace->vertex_count * trace->vertex_stride ||
        trace->primitive_bytes !=
            (uint64_t)trace->primitive_count * trace->primitive_stride ||
        trace->user_cookie != target->last_user_cookie) {
        errno = EPROTO;
        return -1;
    }
    vertex_end = trace->vertex_offset + trace->vertex_bytes;
    primitive_end = trace->primitive_offset + trace->primitive_bytes;
    if (vertex_end < trace->vertex_offset ||
        primitive_end < trace->primitive_offset ||
        vertex_end > device->geometry_trace.size ||
        primitive_end > device->geometry_trace.size) {
        errno = EOVERFLOW;
        return -1;
    }
    return 0;
}

int mygpu_drm_write_geometry_trace(struct mygpu_drm_device *device,
                                   const struct mygpu_drm_target *target,
                                   const char *path)
{
    const struct drm_groad_geometry_trace *trace;
    const struct mygpu_geometry_vertex *vertices;
    const struct mygpu_indexed_primitive *primitives;
    struct mygpu_geometry_trace_writer *writer = NULL;
    int saved_errno = 0;

    if (!device || !target || !path || !path[0] ||
        !device->geometry_trace.handle || !device->geometry_trace.map) {
        errno = EINVAL;
        return -1;
    }
    __sync_synchronize();
    trace = device->geometry_trace.map;
    if (geometry_trace_validate(device, target, trace) != 0) {
        return -1;
    }
    vertices = (const struct mygpu_geometry_vertex *)
        ((const uint8_t *)trace + trace->vertex_offset);
    primitives = (const struct mygpu_indexed_primitive *)
        ((const uint8_t *)trace + trace->primitive_offset);
    if (mygpu_geometry_trace_writer_open_scaled(
            &writer, path, MYGPU_GEOMETRY_TRACE_FPGA,
            target->width, target->height,
            raster_uses_fury_half_resolution(device->raster_version) ? 2u : 1u,
            trace->user_cookie) != 0) {
        return -1;
    }
    for (uint32_t i = 0; i < trace->primitive_count; ++i) {
        const struct mygpu_indexed_primitive *primitive = &primitives[i];
        struct mygpu_geometry_triangle triangle = {0};
        uint32_t indices[3] = {
            primitive->i0,
            primitive->i1,
            primitive->i2,
        };

        if (indices[0] >= trace->vertex_count ||
            indices[1] >= trace->vertex_count ||
            indices[2] >= trace->vertex_count) {
            saved_errno = EPROTO;
            break;
        }
        for (unsigned vertex = 0; vertex < 3; ++vertex) {
            triangle.vertices[vertex] = vertices[indices[vertex]];
        }
        triangle.primitive.pipeline_state =
            primitive->reserved0 | (primitive->flags & 0xffff0000u);
        triangle.primitive.color = primitive->color;
        triangle.primitive.flags = primitive->flags & 0x0000ffffu;
        if (mygpu_geometry_trace_writer_append(writer, &triangle) != 0) {
            saved_errno = errno;
            break;
        }
    }
    if (mygpu_geometry_trace_writer_close(writer) != 0 && !saved_errno) {
        saved_errno = errno;
    }
    if (saved_errno) {
        errno = saved_errno;
        return -1;
    }
    return 0;
}

static int syncobj_fence_status(int fd, uint32_t syncobj)
{
    struct sync_file_info info;
    int sync_file_fd = -1;
    int status;

    if (drmSyncobjExportSyncFile(fd, syncobj, &sync_file_fd) != 0) {
        return -1;
    }
    memset(&info, 0, sizeof(info));
    if (ioctl(sync_file_fd, SYNC_IOC_FILE_INFO, &info) != 0) {
        int saved_errno = errno;

        close(sync_file_fd);
        errno = saved_errno;
        return -1;
    }
    close(sync_file_fd);
    status = info.status;
    if (status < 0) {
        errno = -status;
        return -1;
    }
    return status == 1 ? 0 : -1;
}

static void copy_job_hw_counters(
    struct mygpu_drm_job_stats *stats,
    const struct drm_groad_job_stats *args)
{
    const struct drm_groad_hw_counters *src = &args->hw_counters;
    struct mygpu_raster_phase_counters *phase = &stats->phases;
    struct mygpu_raster_stream_debug *stream = &stats->stream_debug;

    stats->hw_cycles = args->hw_cycles;
    stats->raster_clock_hz = src->raster_clock_hz;
    stats->raster_lane_count = src->raster_lane_count;
    phase->command_fetch_cycles = src->command_fetch_cycles;
    phase->vertex_fetch_cycles = src->vertex_fetch_cycles;
    phase->primitive_fetch_cycles = src->primitive_fetch_cycles;
    phase->input_fetch_cycles = src->input_fetch_cycles;
    phase->setup_cycles = src->setup_cycles;
    phase->bin_cycles = src->bin_cycles;
    phase->clear_cycles = src->clear_cycles;
    phase->tile_fetch_cycles = src->tile_fetch_cycles;
    phase->raster_cycles = src->raster_cycles;
    phase->write_cycles = src->write_cycles;
    phase->axi_read_stall_cycles = src->axi_read_stall_cycles;
    phase->axi_write_stall_cycles = src->axi_write_stall_cycles;
    phase->renderer_mode = src->renderer_mode;

    stream->tile_list_write_count = src->tile_list_write_count;
    stream->small_tile_count = src->small_tile_count;
    stream->small_tile_entries = src->small_tile_entries;
    stream->ddr_tile_flush_count = src->ddr_tile_flush_count;
    stream->ddr_tile_fetch_count = src->ddr_tile_fetch_count;
    stream->tile_hist_le4 = src->tile_hist_le4;
    stream->tile_hist_5_8 = src->tile_hist_5_8;
    stream->tile_hist_9_16 = src->tile_hist_9_16;
    stream->tile_hist_17_32 = src->tile_hist_17_32;
    stream->tile_hist_gt32 = src->tile_hist_gt32;
    stream->nonempty_tile_count = src->tile_nonempty_count;
    stream->tile_entry_total = src->tile_entry_total;
    stream->page_write_count = src->page_write_count;
    stream->page_alloc_count = src->page_alloc_count;
    stream->page_full_count = src->page_full_count;
    stream->page_partial_count = src->page_partial_count;

#define COPY_LANE_COUNTERS(n)                                              \
    do {                                                                    \
        stream->lane##n##_tiles = src->lane_tiles[n];                      \
        stream->lane##n##_done = src->lane_done[n];                        \
        stream->lane##n##_busy_cycles = src->lane_busy_cycles[n];          \
        stream->lane##n##_wait_tile_fetch_cycles =                         \
            src->lane_wait_tile_cycles[n];                                  \
        stream->lane##n##_wait_writeback_cycles =                          \
            src->lane_wait_writeback_cycles[n];                             \
        stream->rd_arb_lane##n##_grants = src->lane_read_grants[n];        \
        stream->wr_arb_lane##n##_grants = src->lane_write_grants[n];       \
        stream->lane##n##_raster_cycles = src->lane_raster_cycles[n];      \
        stream->lane##n##_writer_cycles = src->lane_writer_cycles[n];      \
        stream->lane##n##_aw_stall_cycles =                                \
            src->lane_aw_stall_cycles[n];                                   \
        stream->lane##n##_w_stall_cycles =                                 \
            src->lane_w_stall_cycles[n];                                    \
        stream->lane##n##_skipped_write_tiles =                            \
            src->lane_skipped_write_tiles[n];                               \
    } while (0)

    COPY_LANE_COUNTERS(0);
    COPY_LANE_COUNTERS(1);
    COPY_LANE_COUNTERS(2);
    COPY_LANE_COUNTERS(3);
#undef COPY_LANE_COUNTERS

    stream->arb_wait_cycles = src->arb_wait_cycles;
    stream->scheduler_max_outstanding = src->scheduler_max_outstanding;
    stream->tiles_processed = src->tiles_processed;
    stream->empty_tiles = src->empty_tiles;
    stream->nonempty_tiles = src->nonempty_tiles;
    stream->fb_clear_bursts = src->fb_clear_bursts;
    stream->fb_clear_beats = src->fb_clear_beats;
    stream->frontend_prefetch_requests = src->frontend_prefetch_requests;
    stream->frontend_prefetch_hits = src->frontend_prefetch_hits;
    stream->frontend_prefetch_misses = src->frontend_prefetch_misses;
    stream->frontend_prefetch_completions =
        src->frontend_prefetch_completions;
    stream->frontend_prefetch_busy_cycles =
        src->frontend_prefetch_busy_cycles;
    stream->frontend_prefetch_wait_cycles =
        src->frontend_prefetch_wait_cycles;
    stream->frontend_prefetch_ar_stall_cycles =
        src->frontend_prefetch_ar_stall_cycles;
    stream->frontend_prefetch_r_stall_cycles =
        src->frontend_prefetch_r_stall_cycles;
    stream->frontend_vertex_cache_hits =
        src->frontend_vertex_cache_hits;
    stream->frontend_vertex_cache_misses =
        src->frontend_vertex_cache_misses;
    stream->texture_cache_hits = src->texture_cache_hits;
    stream->texture_cache_misses = src->texture_cache_misses;
    stream->texture_cache_fills = src->texture_cache_fills;
    stream->texture_cache_flushes = src->texture_cache_flushes;
    stream->texture_l2_hits = src->texture_l2_hits;
    stream->texture_l2_misses = src->texture_l2_misses;
    stream->texture_l2_fills = src->texture_l2_fills;
    stream->texture_l2_flushes = src->texture_l2_flushes;
    stream->texture_l2_mem_reads = src->texture_l2_mem_reads;
    stream->texture_l2_bank_stalls = src->texture_l2_bank_stalls;
    stream->texture_l2_max_outstanding =
        src->texture_l2_max_outstanding;
    stream->texture_l2_parallel_cycles =
        src->texture_l2_parallel_cycles;
    stream->texture_context_sum_cycles =
        src->texture_context_sum_cycles;
    stream->texture_context_active_cycles =
        src->texture_context_active_cycles;
    stream->texture_context_parallel_cycles =
        src->texture_context_parallel_cycles;
    stream->texture_context_full_cycles =
        src->texture_context_full_cycles;
    stream->texture_context_max_inflight =
        src->texture_context_max_inflight;
    stream->texture_mshr_allocations = src->texture_mshr_allocations;
    stream->texture_mshr_coalesces = src->texture_mshr_coalesces;
    stream->texture_hit_under_miss_cycles =
        src->texture_hit_under_miss_cycles;
    stream->texture_mshr_max_occupancy =
        src->texture_mshr_max_occupancy;
    stream->setup_cache_hits = src->setup_cache_hits;
    stream->setup_cache_misses = src->setup_cache_misses;
    stream->setup_cache_fills = src->setup_cache_fills;
    stream->setup_cache_coalesced = src->setup_cache_coalesced;
    stream->perspective_requests = src->perspective_requests;
    stream->perspective_req_stall_cycles =
        src->perspective_req_stall_cycles;
    stream->perspective_rsp_wait_cycles =
        src->perspective_rsp_wait_cycles;
    stream->texture_requests = src->texture_requests;
    stream->texture_req_stall_cycles = src->texture_req_stall_cycles;
    stream->texture_rsp_wait_cycles = src->texture_rsp_wait_cycles;
    stream->setup_req_stall_cycles = src->setup_req_stall_cycles;
    stream->setup_rsp_wait_cycles = src->setup_rsp_wait_cycles;
    stream->tile_prefetch_current_hits =
        src->tile_prefetch_current_hits;
    stream->tile_prefetch_next_hits = src->tile_prefetch_next_hits;
    stream->tile_prefetch_requests = src->tile_prefetch_requests;
    stream->tile_prefetch_completions =
        src->tile_prefetch_completions;
    stream->tile_prefetch_wait_cycles =
        src->tile_prefetch_wait_cycles;
    stream->geometry_total_cycles = src->geometry_total_cycles;
    stream->geometry_vertex_read_cycles =
        src->geometry_vertex_read_cycles;
    stream->geometry_transform_cycles =
        src->geometry_transform_cycles;
    stream->geometry_vertex_write_cycles =
        src->geometry_vertex_write_cycles;
    stream->geometry_primitive_read_cycles =
        src->geometry_primitive_read_cycles;
    stream->geometry_clip_cycles = src->geometry_clip_cycles;
    stream->geometry_primitive_write_cycles =
        src->geometry_primitive_write_cycles;
    stream->geometry_axi_read_wait_cycles =
        src->geometry_axi_read_wait_cycles;
    stream->geometry_axi_write_wait_cycles =
        src->geometry_axi_write_wait_cycles;
    stream->geometry_vertex_cache_hits =
        src->geometry_vertex_cache_hits;
    stream->geometry_vertex_cache_misses =
        src->geometry_vertex_cache_misses;
    stream->geometry_axi_read_bursts =
        src->geometry_axi_read_bursts;
    stream->geometry_axi_write_bursts =
        src->geometry_axi_write_bursts;
}

static int get_job_stats(struct mygpu_drm_device *device,
                         const struct mygpu_drm_target *target,
                         struct mygpu_drm_job_stats *stats)
{
    struct drm_groad_job_stats args = {
        .ctx_id = device->ctx_id,
        .user_cookie = target->last_user_cookie,
    };

    if (!target->last_user_cookie || !stats) {
        errno = EINVAL;
        return -1;
    }
    if (ioctl_retry(device->fd, DRM_IOCTL_GROAD_JOB_STATS, &args) != 0) {
        return -1;
    }
    memset(stats, 0, sizeof(*stats));
    stats->flags = args.flags;
    stats->result = args.result;
    stats->poll_count = args.poll_count;
    stats->queue_ns = args.queue_ns;
    stats->dependency_ns = args.dependency_ns;
    stats->upload_ns = args.upload_ns;
    stats->hw_ns = args.hw_ns;
    stats->raster_ns = args.raster_ns;
    stats->present_ns = args.present_ns;
    stats->c2h_ns = args.c2h_ns;
    stats->total_ns = args.total_ns;
    copy_job_hw_counters(stats, &args);
    stats->geometry_diagnostics.clip_coord_saturations =
        args.clip_coord_saturations;
    stats->geometry_diagnostics.uv_saturations = args.uv_saturations;
    stats->geometry_diagnostics.clip_distance_overflows =
        args.clip_distance_overflows;
    stats->geometry_diagnostics.clip_attribute_overflows =
        args.clip_attribute_overflows;
    stats->geometry_diagnostics.clip_intersections =
        args.clip_intersections;
    stats->geometry_diagnostics.clipped_primitives =
        args.clipped_primitives;
    stats->geometry_diagnostics.varying_saturations =
        args.varying_saturations;
    stats->fragment_probe.status = args.fragment_status;
    stats->fragment_probe.valid =
        (args.fragment_status & GROAD_FRAGMENT_STATUS_VALID) != 0;
    stats->fragment_probe.output_enabled =
        (args.fragment_status & GROAD_FRAGMENT_STATUS_OUTPUT_ENABLED) != 0;
    stats->fragment_probe.textured =
        (args.fragment_status & GROAD_FRAGMENT_STATUS_TEXTURED) != 0;
    stats->fragment_probe.pixel = (uint8_t)(
        (args.fragment_status & GROAD_FRAGMENT_STATUS_PIXEL_MASK) >>
        GROAD_FRAGMENT_STATUS_PIXEL_SHIFT);
    stats->fragment_probe.lane = (uint8_t)(
        (args.fragment_status & GROAD_FRAGMENT_STATUS_LANE_MASK) >>
        GROAD_FRAGMENT_STATUS_LANE_SHIFT);
    stats->fragment_probe.triangle = args.fragment_triangle;
    stats->fragment_probe.u_over_w_q17_15 = args.fragment_u_over_w;
    stats->fragment_probe.v_over_w_q17_15 = args.fragment_v_over_w;
    stats->fragment_probe.inv_w_q16_16 = args.fragment_inv_w;
    stats->fragment_probe.u_q17_15 = args.fragment_u;
    stats->fragment_probe.v_q17_15 = args.fragment_v;
    stats->fragment_probe.texel = args.fragment_texel;
    stats->fragment_probe.primary = args.fragment_primary;
    stats->fragment_probe.destination = args.fragment_destination;
    stats->fragment_probe.final_color = args.fragment_final;
    stats->fragment_probe.depth = args.fragment_depth;
    stats->fragment_probe.texture_debug_valid =
        (args.fragment_texture_debug & GROAD_FRAGMENT_TEXTURE_VALID) != 0;
    stats->fragment_probe.texture_linear =
        (args.fragment_texture_debug & GROAD_FRAGMENT_TEXTURE_LINEAR) != 0;
    stats->fragment_probe.texture_mip_blend =
        (args.fragment_texture_debug & GROAD_FRAGMENT_TEXTURE_MIP_BLEND) != 0;
    stats->fragment_probe.texture_magnification =
        (args.fragment_texture_debug &
         GROAD_FRAGMENT_TEXTURE_MAGNIFICATION) != 0;
    stats->fragment_probe.texture_mip0 = (uint8_t)(
        (args.fragment_texture_debug >> GROAD_FRAGMENT_TEXTURE_MIP0_SHIFT) &
        GROAD_FRAGMENT_TEXTURE_BYTE_MASK);
    stats->fragment_probe.texture_mip1 = (uint8_t)(
        (args.fragment_texture_debug >> GROAD_FRAGMENT_TEXTURE_MIP1_SHIFT) &
        GROAD_FRAGMENT_TEXTURE_BYTE_MASK);
    stats->fragment_probe.texture_lod_fraction = (uint8_t)(
        (args.fragment_texture_debug >>
         GROAD_FRAGMENT_TEXTURE_LOD_FRAC_SHIFT) &
        GROAD_FRAGMENT_TEXTURE_BYTE_MASK);
    stats->fragment_probe.texture_min_filter = (uint8_t)(
        (args.fragment_texture_debug &
         GROAD_FRAGMENT_TEXTURE_MIN_FILTER_MASK) >>
        GROAD_FRAGMENT_TEXTURE_MIN_FILTER_SHIFT);
    stats->fragment_probe.pipeline_state =
        args.fragment_pipeline_state;
    stats->fragment_probe.texture_index =
        args.fragment_texture_index;
    stats->fragment_probe.u_dx = args.fragment_u_dx;
    stats->fragment_probe.u_dy = args.fragment_u_dy;
    stats->fragment_probe.u_c = args.fragment_u_c;
    stats->fragment_probe.v_dx = args.fragment_v_dx;
    stats->fragment_probe.v_dy = args.fragment_v_dy;
    stats->fragment_probe.v_c = args.fragment_v_c;
    stats->fragment_probe.depth_reject_status =
        args.fragment_depth_reject_status;
    stats->fragment_probe.depth_reject_valid =
        (args.fragment_depth_reject_status &
         GROAD_FRAGMENT_STATUS_VALID) != 0;
    stats->fragment_probe.depth_reject_pixel = (uint8_t)(
        (args.fragment_depth_reject_status &
         GROAD_FRAGMENT_STATUS_PIXEL_MASK) >>
        GROAD_FRAGMENT_STATUS_PIXEL_SHIFT);
    stats->fragment_probe.depth_reject_lane = (uint8_t)(
        (args.fragment_depth_reject_status &
         GROAD_FRAGMENT_STATUS_LANE_MASK) >>
        GROAD_FRAGMENT_STATUS_LANE_SHIFT);
    stats->fragment_probe.depth_reject_triangle =
        args.fragment_depth_reject_triangle;
    stats->fragment_probe.depth_reject_pipeline_state =
        args.fragment_depth_reject_pipeline_state;
    stats->fragment_probe.depth_reject_incoming =
        args.fragment_depth_reject_incoming;
    stats->fragment_probe.depth_reject_stored =
        args.fragment_depth_reject_stored;
    if (args.fragment_status & MYGPU_PIXEL_PROBE_PASSIVE) {
        const uint32_t words[22] = {
            args.fragment_status, args.fragment_triangle,
            (uint32_t)args.fragment_u_over_w, (uint32_t)args.fragment_v_over_w,
            (uint32_t)args.fragment_inv_w, (uint32_t)args.fragment_u,
            (uint32_t)args.fragment_v, args.fragment_texel,
            args.fragment_primary, args.fragment_destination, args.fragment_final,
            (uint32_t)args.fragment_depth, args.fragment_texture_debug,
            args.fragment_pipeline_state, 0, args.fragment_texture_index,
            (uint32_t)args.fragment_u_dx, (uint32_t)args.fragment_u_dy,
            (uint32_t)args.fragment_u_c, (uint32_t)args.fragment_v_dx,
            (uint32_t)args.fragment_v_dy, (uint32_t)args.fragment_v_c
        };
        stats->fragment_probe.writeback = mygpu_pixel_probe_decode(words);
        stats->fragment_probe.inputs = mygpu_pixel_inputs_decode(
            args.fragment_inputs, &stats->fragment_probe.writeback);
    }
    stats->timing_valid =
        (args.flags & (GROAD_JOB_STATS_VALID_QUEUE |
                       GROAD_JOB_STATS_VALID_DEPENDENCY |
                       GROAD_JOB_STATS_VALID_UPLOAD |
                       GROAD_JOB_STATS_VALID_HW |
                       GROAD_JOB_STATS_VALID_C2H |
                       GROAD_JOB_STATS_VALID_TOTAL)) ==
        (GROAD_JOB_STATS_VALID_QUEUE |
         GROAD_JOB_STATS_VALID_DEPENDENCY |
         GROAD_JOB_STATS_VALID_UPLOAD |
         GROAD_JOB_STATS_VALID_HW |
         GROAD_JOB_STATS_VALID_C2H |
         GROAD_JOB_STATS_VALID_TOTAL);
    stats->hw_valid = (args.flags & GROAD_JOB_STATS_VALID_HW) != 0;
    stats->hw_split_valid =
        (args.flags & GROAD_JOB_STATS_VALID_HW_SPLIT) != 0;
    stats->hw_counters_valid =
        (args.flags & GROAD_JOB_STATS_VALID_HW_COUNTERS) != 0;
    stats->geometry_diagnostics_valid =
        (args.flags & GROAD_JOB_STATS_VALID_GEOMETRY) != 0;
    stats->fragment_probe_valid =
        (args.flags & GROAD_JOB_STATS_VALID_FRAGMENT) != 0;
    return 0;
}

int mygpu_drm_wait_target(struct mygpu_drm_device *device,
                          struct mygpu_drm_target *target,
                          unsigned timeout_ms,
                          uint64_t *wait_ns,
                          struct mygpu_drm_job_stats *stats)
{
    uint64_t start_ns = monotonic_ns();
    uint64_t deadline_ns;
    uint32_t first = 0;

    if (wait_ns) {
        *wait_ns = 0;
    }
    if (stats) {
        memset(stats, 0, sizeof(*stats));
    }
    if (!device || device->fd < 0 || !target || !target->syncobj) {
        return render_operation_failed(device, "validate-wait", EINVAL);
    }
    if (timeout_ms > (INT64_MAX - start_ns) / 1000000ull) {
        deadline_ns = INT64_MAX;
    } else {
        deadline_ns = start_ns + (uint64_t)timeout_ms * 1000000ull;
    }
    if (drmSyncobjWait(device->fd, &target->syncobj, 1,
                       (int64_t)deadline_ns,
                       DRM_SYNCOBJ_WAIT_FLAGS_WAIT_ALL |
                           DRM_SYNCOBJ_WAIT_FLAGS_WAIT_FOR_SUBMIT,
                       &first) != 0) {
        return render_operation_failed(device, "wait-syncobj", errno);
    }
    if (syncobj_fence_status(device->fd, target->syncobj) != 0) {
        return render_operation_failed(device, "fence-status", errno);
    }
    if (wait_ns) {
        *wait_ns = monotonic_ns() - start_ns;
    }
    if (stats && get_job_stats(device, target, stats) != 0) {
        return render_operation_failed(device, "query-job-stats", errno);
    }
    return 0;
}
