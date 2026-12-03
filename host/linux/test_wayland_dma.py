"""Exercise actual Wayland DMA acquisition and CPU-access ownership with pure peers."""
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest


def function_source(source, name):
    match = re.search(r"^(?:static )?(?:int|void|struct buffer \*)\s*" + name + r"\(", source, re.M)
    if match is None:
        raise ValueError(name)
    opening = source.index("{", match.start())
    depth = 0
    for token in re.finditer(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|//[^\n]*|/\*.*?\*/|[{}]', source[opening:], re.S):
        if token.group() == "{":
            depth += 1
        elif token.group() == "}":
            depth -= 1
            if depth == 0:
                return source[match.start():opening + token.end()]
    raise ValueError(name)


PRELUDE = r'''
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <linux/dma-buf.h>
#define WINDOW_BUFFER_COUNT 2u
struct mygpu_framebuffer {
    void *pixels; uint32_t stride; int width, height; void *handle;
};
struct buffer {
    int drm_fd, dma_buf_fd;
    void *gbm, *bo, *wl_buffer, *map, *map_data;
    uint32_t stride;
    uint64_t modifier, size;
    void *client_handle;
    bool external, busy, acquired, dma_acquired, cpu_reading, cpu_writing;
};
struct wayland_state {
    bool running, use_csd;
    void *titlebar_surface;
    int content_y, surface_width;
};
struct mygpu_window {
    struct wayland_state wl;
    struct buffer buffers[2], *draw_buffer;
    unsigned next_buffer;
    int content_width, content_height;
};
static unsigned char memory[2][1280 * 755 * 4];
static int tokens[2];
static uint64_t sync_flags[32], fail_flags;
static unsigned sync_count, submits, titlebars, flushes, closes;
static int closed_fd, eintr_once;
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"FAIL %d %s\n",__LINE__,#x); exit(1); } } while (0)
static int fake_ioctl(int fd, unsigned long command, struct dma_buf_sync *sync)
{
    CHECK(fd == 40 || fd == 41); CHECK(command == DMA_BUF_IOCTL_SYNC);
    if (eintr_once) { eintr_once = 0; errno = EINTR; return -1; }
    CHECK(sync_count < 32u); sync_flags[sync_count++] = sync->flags;
    if (sync->flags == fail_flags) { errno = EIO; return -1; }
    return 0;
}
#define ioctl fake_ioctl
static int dispatch_wayland(struct wayland_state *wl, int timeout)
{ (void)wl; (void)timeout; errno = EWOULDBLOCK; return -1; }
static void draw_csd_titlebar(void *map, uint32_t stride, int width)
{
    CHECK(map == memory[0] || map == memory[1]); CHECK(stride == 5120u && width == 1280);
    ++titlebars;
}
static void finish_buffer_writes(struct buffer *buffer)
{ CHECK(buffer->external); ++flushes; }
static void submit_buffer(struct mygpu_window *window, struct buffer *buffer)
{ CHECK(window->draw_buffer == NULL && buffer->busy && !buffer->acquired); ++submits; }
static void wl_buffer_destroy(void *buffer) { (void)buffer; }
static void gbm_bo_unmap(void *bo, void *mapping) { (void)bo; (void)mapping; CHECK(false); }
static void gbm_bo_destroy(void *bo) { (void)bo; CHECK(false); }
static void gbm_device_destroy(void *device) { (void)device; CHECK(false); }
static int fake_close(int fd) { closed_fd = fd; ++closes; return 0; }
#define close fake_close
'''

DRIVER = r'''
static struct mygpu_window window;
static void reset(void)
{
    memset(&window, 0, sizeof window);
    window.wl.running = true; window.wl.content_y = 35; window.wl.surface_width = 1280;
    window.content_width = 1280; window.content_height = 720;
    for (unsigned i = 0; i < 2; ++i) {
        window.buffers[i].external = true;
        window.buffers[i].dma_buf_fd = 40 + (int)i;
        window.buffers[i].drm_fd = -1;
        window.buffers[i].stride = 5120;
        window.buffers[i].map = memory[i];
        window.buffers[i].client_handle = &tokens[i];
    }
    sync_count = submits = titlebars = flushes = closes = 0;
    fail_flags = UINT64_MAX; closed_fd = -1; eintr_once = 0;
}
int main(void)
{
    struct mygpu_framebuffer frame = {0};
    reset();
    CHECK(mygpu_window_begin_dma_frame(NULL, &frame) == -1 && errno == EINVAL);
    window.buffers[0].busy = true;
    CHECK(!mygpu_window_begin_dma_frame(&window, &frame));
    CHECK(frame.handle == &tokens[1] && frame.pixels == memory[1] + 35 * 5120);
    CHECK(frame.width == 1280 && frame.height == 720 && frame.stride == 5120);
    CHECK(!sync_count && window.buffers[1].dma_acquired);
    CHECK(mygpu_window_frame_cpu_access(&window, &frame, false) == -1);
    eintr_once = 1;
    CHECK(!mygpu_window_frame_cpu_access(&window, &frame, true));
    CHECK(sync_count == 1 && sync_flags[0] == (DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ));
    CHECK(mygpu_window_frame_cpu_access(&window, &frame, true) == -1);
    CHECK(mygpu_window_submit_frame(&window, &frame) == -1 && !submits);
    CHECK(!mygpu_window_frame_cpu_access(&window, &frame, false));
    CHECK(sync_count == 2 && sync_flags[1] == (DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ));
    window.wl.use_csd = true;
    CHECK(!mygpu_window_submit_frame(&window, &frame));
    CHECK(submits == 1 && titlebars == 1 && flushes == 1);
    CHECK(sync_flags[2] == (DMA_BUF_SYNC_START | DMA_BUF_SYNC_WRITE));
    CHECK(sync_flags[3] == (DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE));
    CHECK(mygpu_window_begin_dma_frame(&window, &frame) == -1 && errno == EWOULDBLOCK);
    window.buffers[1].busy = false; /* compositor releases this same slot */
    CHECK(!mygpu_window_begin_dma_frame(&window, &frame));
    CHECK(frame.handle == &tokens[1]);
    errno = ETIMEDOUT; mygpu_window_cancel_frame(&window, &frame);
    CHECK(errno == ETIMEDOUT && !window.buffers[1].acquired && submits == 1);
    CHECK(!window.buffers[1].dma_acquired);
    reset(); window.buffers[0].external = false;
    CHECK(mygpu_window_begin_dma_frame(&window, &frame) == -1 && !window.buffers[0].acquired);
    reset(); CHECK(!mygpu_window_begin_dma_frame(&window, &frame));
    fail_flags = DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ;
    CHECK(mygpu_window_frame_cpu_access(&window, &frame, true) == -1);
    CHECK(!window.buffers[0].cpu_reading && !submits);
    mygpu_window_cancel_frame(&window, &frame);
    reset(); CHECK(!mygpu_window_begin_dma_frame(&window, &frame));
    CHECK(!mygpu_window_frame_cpu_access(&window, &frame, true));
    errno = EILSEQ; mygpu_window_cancel_frame(&window, &frame);
    CHECK(errno == EILSEQ && !window.buffers[0].cpu_reading && !window.buffers[0].acquired);
    CHECK(sync_flags[1] == (DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ));
    reset(); window.wl.use_csd = true;
    CHECK(!mygpu_window_begin_dma_frame(&window, &frame));
    fail_flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE;
    CHECK(mygpu_window_submit_frame(&window, &frame) == -1 && !submits);
    CHECK(window.buffers[0].cpu_writing && window.buffers[0].acquired);
    fail_flags = UINT64_MAX;
    mygpu_window_cancel_frame(&window, &frame);
    CHECK(!window.buffers[0].cpu_writing && !window.buffers[0].acquired);
    reset(); CHECK(!mygpu_window_begin_dma_frame(&window, &frame));
    CHECK(!mygpu_window_frame_cpu_access(&window, &frame, true));
    cleanup_buffer(&window.buffers[0]);
    CHECK(closes == 1 && closed_fd == 40 && sync_count == 2);
    CHECK(window.buffers[0].dma_buf_fd == -1 && !window.buffers[0].map);
    puts("PASS Wayland DMA targets, compositor release, CPU access, titlebar and cancellation");
    return 0;
}
'''


class WaylandDmaTests(unittest.TestCase):
    def test_dma_ownership_and_cpu_access(self):
        source = (Path(__file__).parent / "mygpu_wayland.c").read_text()
        names = ("buffer_cpu_sync", "find_available_buffer", "acquire_buffer",
                 "cleanup_buffer", "mygpu_window_begin_dma_frame", "frame_buffer",
                 "mygpu_window_frame_cpu_access", "mygpu_window_submit_frame",
                 "mygpu_window_cancel_frame")
        with tempfile.TemporaryDirectory(prefix="groad-wayland-dma-") as name:
            root = Path(name)
            fixture = root / "dma.c"
            fixture.write_text(PRELUDE + "\n" + "\n".join(function_source(source, item) for item in names) + "\n" + DRIVER)
            binary = root / "dma"
            subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-O2",
                            "-Wall", "-Wextra", "-Wpedantic", "-Wconversion", "-Wshadow", "-Werror",
                            str(fixture), "-o", str(binary)], check=True)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
