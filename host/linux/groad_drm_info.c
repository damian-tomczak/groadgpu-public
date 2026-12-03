#define _GNU_SOURCE

#include <drm/groad_drm.h>

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <xf86drm.h>

#define GROAD_DRIVER_NAME "groad"
#define RENDER_FIRST 128
#define RENDER_LAST 191

static int ioctl_retry(int fd, unsigned long request, void *arg)
{
    int rc;

    do {
        rc = drmIoctl(fd, request, arg);
    } while (rc < 0 && errno == EINTR);
    return rc;
}

static int get_param(int fd, uint32_t param, const char *name,
                     uint64_t *value)
{
    struct drm_groad_get_param args = {
        .param = param,
    };

    if (ioctl_retry(fd, DRM_IOCTL_GROAD_GET_PARAM, &args) != 0) {
        int error = errno;

        fprintf(stderr, "  %-18s ERROR errno=%d (%s)\n",
                name, error, strerror(error));
        errno = error;
        return -1;
    }
    *value = args.value;
    printf("  %-18s 0x%016" PRIx64 "\n", name, *value);
    return 0;
}

static bool driver_name_matches(const drmVersionPtr version)
{
    return version && version->name &&
           version->name_len == strlen(GROAD_DRIVER_NAME) &&
           memcmp(version->name, GROAD_DRIVER_NAME,
                  version->name_len) == 0;
}

static int probe_node(const char *path, bool report_open_error,
                      bool *is_groad_out)
{
    struct drm_groad_ctx_create create = {0};
    struct drm_groad_ctx_destroy destroy = {0};
    drmVersionPtr version;
    uint64_t uapi = 0;
    uint64_t capabilities = 0;
    uint64_t raster = 0;
    uint64_t width = 0;
    uint64_t height = 0;
    uint64_t vram_total = 0;
    uint64_t vram_available = 0;
    bool is_groad;
    int fd;
    int failed = 0;

    if (is_groad_out) {
        *is_groad_out = false;
    }

    fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        if (report_open_error || errno != ENOENT) {
            fprintf(stderr, "%s: open ERROR errno=%d (%s)\n",
                    path, errno, strerror(errno));
        }
        return report_open_error ? -1 : 1;
    }

    version = drmGetVersion(fd);
    if (!version) {
        fprintf(stderr, "%s: DRM version ERROR errno=%d (%s)\n",
                path, errno, strerror(errno));
        close(fd);
        return -1;
    }
    printf("%s: driver=%.*s version=%d.%d.%d\n",
           path, version->name_len, version->name,
           version->version_major, version->version_minor,
           version->version_patchlevel);
    is_groad = driver_name_matches(version);
    drmFreeVersion(version);
    if (!is_groad) {
        close(fd);
        return 1;
    }
    if (is_groad_out) {
        *is_groad_out = true;
    }

    failed |= get_param(fd, GROAD_PARAM_UAPI_VERSION,
                        "uapi", &uapi) != 0;
    failed |= get_param(fd, GROAD_PARAM_CAPABILITIES,
                        "capabilities", &capabilities) != 0;
    failed |= get_param(fd, GROAD_PARAM_RASTER_VERSION,
                        "raster_version", &raster) != 0;
    failed |= get_param(fd, GROAD_PARAM_MAX_WIDTH,
                        "max_width", &width) != 0;
    failed |= get_param(fd, GROAD_PARAM_MAX_HEIGHT,
                        "max_height", &height) != 0;
    failed |= get_param(fd, GROAD_PARAM_VRAM_TOTAL,
                        "vram_total", &vram_total) != 0;
    failed |= get_param(fd, GROAD_PARAM_VRAM_AVAILABLE,
                        "vram_available", &vram_available) != 0;

    if (!failed) {
        printf("  decoded_uapi       %" PRIu64 ".%" PRIu64 "\n",
               (uint64_t)(uapi >> 32),
               (uint64_t)(uapi & 0xffffffffull));
        printf("  decoded_vram       %" PRIu64 "/%" PRIu64
               " MiB free/total\n",
               vram_available >> 20, vram_total >> 20);
        if (ioctl_retry(fd, DRM_IOCTL_GROAD_CTX_CREATE, &create) != 0) {
            fprintf(stderr, "  create_context     ERROR errno=%d (%s)\n",
                    errno, strerror(errno));
            failed = 1;
        } else {
            printf("  create_context     id=%u OK\n", create.id);
            destroy.id = create.id;
            if (ioctl_retry(fd, DRM_IOCTL_GROAD_CTX_DESTROY,
                            &destroy) != 0) {
                fprintf(stderr,
                        "  destroy_context    ERROR errno=%d (%s)\n",
                        errno, strerror(errno));
                failed = 1;
            } else {
                printf("  destroy_context    OK\n");
            }
        }
    }

    close(fd);
    return failed ? -1 : 0;
}

int main(int argc, char **argv)
{
    char path[64];
    bool found_groad = false;
    bool groad_ok = false;
    int result;

    setvbuf(stdout, NULL, _IOLBF, 0);

    if (argc > 2) {
        fprintf(stderr, "Usage: %s [/dev/dri/renderD*]\n", argv[0]);
        return 2;
    }
    if (argc == 2) {
        result = probe_node(argv[1], true, NULL);
        return result == 0 ? 0 : 1;
    }

    for (int minor = RENDER_FIRST; minor <= RENDER_LAST; ++minor) {
        bool is_groad = false;

        snprintf(path, sizeof(path), "/dev/dri/renderD%d", minor);
        result = probe_node(path, false, &is_groad);
        if (is_groad) {
            found_groad = true;
            if (result == 0) {
                groad_ok = true;
            }
        }
    }
    if (!found_groad) {
        fprintf(stderr, "No DRM render node using driver '%s' found.\n",
                GROAD_DRIVER_NAME);
        return 1;
    }
    return groad_ok ? 0 : 1;
}
