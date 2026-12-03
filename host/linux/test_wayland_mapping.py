"""Exercise the real GBM allocation/remap functions with CPU-only stubs.

This checks mapping permissions and existing error/reuse behavior. It does not
execute a graphics driver or establish that a hardware artifact is repaired.
"""
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest


HERE = Path(__file__).resolve().parent


def function_source(source, name):
    start = re.search(r"^static int " + name + r"\(", source, re.MULTILINE)
    if start is None:
        raise ValueError("Function missing: " + name)
    opening = source.index("{", start.start())
    tokens = re.finditer(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|'
                         r'//[^\n]*|/\*.*?\*/|[{}]', source[opening:], re.DOTALL)
    depth = 0
    for token in tokens:
        if token.group() == "{":
            depth += 1
        elif token.group() == "}":
            depth -= 1
            if depth == 0:
                return source[start.start():opening + token.end()]
    raise ValueError("Unterminated function: " + name)


PRELUDE = r'''
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    GBM_BO_USE_RENDERING = 4,
    GBM_BO_USE_LINEAR = 16,
    GBM_BO_TRANSFER_READ = 1,
    GBM_BO_TRANSFER_WRITE = 2,
    GBM_BO_TRANSFER_READ_WRITE = 3,
    GBM_FORMAT_XRGB8888 = 0x34325258,
    DRM_FORMAT_XRGB8888 = 0x34325258
};
struct gbm_device { int unused; };
struct gbm_bo { int unused; };
struct zwp_linux_dmabuf_v1 { int unused; };
struct zwp_linux_buffer_params_v1 { int unused; };
struct wl_buffer { int unused; };
struct wayland_state {
    struct zwp_linux_dmabuf_v1 *dmabuf;
    int surface_width, surface_height;
};
struct mygpu_window_config { const char *drm_dev; };
struct mygpu_window { struct wayland_state wl; };
struct buffer {
    int drm_fd;
    struct gbm_device *gbm;
    struct gbm_bo *bo;
    void *map, *map_data, *client_handle;
    uint32_t stride;
    uint64_t modifier, size;
    struct wl_buffer *wl_buffer;
    bool external;
};
static struct gbm_device device;
static struct gbm_bo bo;
static struct zwp_linux_buffer_params_v1 mock_params;
static struct wl_buffer wl_buffer;
static const int buffer_listener = 0;
static unsigned char pixels[1280 * 720 * 4];
static int map_token;
static unsigned map_calls, create_calls;
static uint32_t observed_flags, allocation_flags[2], exported_stride, exported_offset;
static bool fallback, fail_map;

#define CHECK(value) do { if (!(value)) { \
    fprintf(stderr, "check failed at line %d: %s\n", __LINE__, #value); \
    return 1; } } while (0)

static int open_display_drm_node(const char *path)
{
    (void)path;
    return 9;
}
static struct gbm_device *gbm_create_device(int fd)
{
    (void)fd;
    return &device;
}
static struct gbm_bo *gbm_bo_create(struct gbm_device *d, uint32_t w,
                                    uint32_t h, uint32_t format, uint32_t flags)
{
    (void)d; (void)w; (void)h; (void)format;
    allocation_flags[create_calls++] = flags;
    return fallback && create_calls == 1 ? NULL : &bo;
}
static void *gbm_bo_map(struct gbm_bo *b, uint32_t x, uint32_t y,
                         uint32_t w, uint32_t h, uint32_t flags,
                         uint32_t *stride, void **mapping)
{
    (void)b; (void)x; (void)y; (void)w; (void)h;
    ++map_calls;
    observed_flags = flags;
    if (fail_map) {
        errno = ENOMEM;
        return NULL;
    }
    *stride = 5120;
    *mapping = &map_token;
    return pixels;
}
static uint64_t gbm_bo_get_modifier(struct gbm_bo *b)
{
    (void)b;
    return UINT64_C(0x100000000000002);
}
static inline uint32_t gbm_bo_get_stride(struct gbm_bo *b) { (void)b; return 8192; }
static inline uint32_t gbm_bo_get_offset(struct gbm_bo *b, int plane)
{ (void)b; (void)plane; return 128; }
static int gbm_bo_get_fd(struct gbm_bo *b) { (void)b; return 42; }
static int fake_close(int fd) { (void)fd; return 0; }
#define close fake_close
static struct zwp_linux_buffer_params_v1 *zwp_linux_dmabuf_v1_create_params(
    struct zwp_linux_dmabuf_v1 *d) { (void)d; return &mock_params; }
static void zwp_linux_buffer_params_v1_add(struct zwp_linux_buffer_params_v1 *p,
    int fd, uint32_t plane, uint32_t offset, uint32_t stride,
    uint32_t modifier_hi, uint32_t modifier_lo)
{
    (void)p; (void)fd; (void)plane;
    exported_stride = stride; exported_offset = offset;
    (void)modifier_hi; (void)modifier_lo;
}
static struct wl_buffer *zwp_linux_buffer_params_v1_create_immed(
    struct zwp_linux_buffer_params_v1 *p, int width, int height,
    uint32_t format, uint32_t flags)
{
    (void)p; (void)width; (void)height; (void)format; (void)flags;
    return &wl_buffer;
}
static void zwp_linux_buffer_params_v1_destroy(
    struct zwp_linux_buffer_params_v1 *p) { (void)p; }
static int wl_buffer_add_listener(struct wl_buffer *b, const int *listener,
                                  void *data)
{
    (void)b; (void)listener; (void)data;
    return 0;
}
'''

DRIVER = r'''
int main(int argc, char **argv)
{
    if (argc != 2) return 2;
    struct mygpu_window window = {.wl = {.surface_width = 1280, .surface_height = 720}};
    struct buffer buffer = {.bo = &bo};
    struct mygpu_window_config config = {.drm_dev = "MOCK-NO-DEVICE"};
    const int test = atoi(argv[1]);
    if (test == 0 || test == 1) {
        fallback = test == 1;
        CHECK(create_dmabuf_buffer(&window.wl, &config, 1280, 720, &buffer) == 0);
        CHECK(create_calls == (fallback ? 2u : 1u));
        CHECK(allocation_flags[0] == 20);
        CHECK(!fallback || allocation_flags[1] == 4);
        CHECK(map_calls == 1);
        CHECK(observed_flags == GBM_BO_TRANSFER_READ_WRITE);
        CHECK(buffer.map == pixels && buffer.stride == 5120);
    } else if (test == 2) {
        CHECK(map_buffer_for_write(&window, &buffer) == 0);
        CHECK(map_calls == 1);
        CHECK(observed_flags == GBM_BO_TRANSFER_READ_WRITE);
        CHECK(buffer.map == pixels && buffer.stride == 5120);
    } else if (test == 3) {
        buffer.map = pixels;
        CHECK(map_buffer_for_write(&window, &buffer) == 0);
        CHECK(map_calls == 0 && buffer.map == pixels);
    } else if (test == 4) {
        buffer.external = true;
        CHECK(map_buffer_for_write(&window, &buffer) == -1);
        CHECK(errno == EFAULT && map_calls == 0);
    } else if (test == 5) {
        fail_map = true;
        CHECK(map_buffer_for_write(&window, &buffer) == -1);
        CHECK(errno == ENOMEM && buffer.map == NULL && map_calls == 1);
    } else if (test == 6) {
        CHECK(create_dmabuf_buffer(&window.wl, &config, 1280, 720, &buffer) == 0);
        CHECK(buffer.stride == 5120);
        CHECK(exported_stride == 8192 && exported_offset == 128);
    } else return 2;
    return 0;
}
'''


class Mapping(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix="groad-wayland-map-")
        cls.addClassCleanup(cls.temporary.cleanup)
        directory = Path(cls.temporary.name)
        source = Path(os.environ.get("GROAD_WAYLAND_SOURCE", HERE / "mygpu_wayland.c")).read_text()
        fixture = directory / "mapping.c"
        compatibility = "\n".join(re.findall(
            r"^#ifndef GBM_BO_USE_LINEAR\n.*?^#endif\n", source, re.MULTILINE | re.DOTALL))
        fixture.write_text(PRELUDE + "\n" + compatibility + "\n" + "\n".join(function_source(source, name) for name in (
            "create_dmabuf_buffer", "map_buffer_for_write")) + "\n" + DRIVER)
        cls.binary = directory / "mapping"
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-O2",
                        "-Wall", "-Wextra", "-Wpedantic", "-Wconversion", "-Wshadow", "-Werror",
                        str(fixture), "-o", str(cls.binary)], check=True)

    def exercise(self, test):
        result = subprocess.run([str(self.binary), str(test)], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_initial_mapping_requests_read_write(self):
        self.exercise(0)

    def test_fallback_allocation_requests_read_write_mapping(self):
        self.exercise(1)

    def test_remapping_requests_read_write(self):
        self.exercise(2)

    def test_existing_mapping_is_reused(self):
        self.exercise(3)

    def test_external_mapping_is_not_remapped(self):
        self.exercise(4)

    def test_map_failure_preserves_error(self):
        self.exercise(5)

    def test_dmabuf_export_uses_bo_layout_instead_of_cpu_mapping(self):
        self.exercise(6)


if __name__ == "__main__":
    unittest.main()
