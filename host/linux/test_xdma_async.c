#define _FILE_OFFSET_BITS 64
#define _POSIX_C_SOURCE 200809L

#include "mygpu.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int write_exact(int fd, uint64_t offset, const void *data, size_t size)
{
    const uint8_t *src = data;
    size_t done = 0;

    while (done < size) {
        ssize_t rc = pwrite(fd, src + done, size - done,
                            (off_t)(offset + done));

        if (rc < 0) {
            return -1;
        }
        done += (size_t)rc;
    }
    return 0;
}

static int read_exact(int fd, uint64_t offset, void *data, size_t size)
{
    uint8_t *dst = data;
    size_t done = 0;

    while (done < size) {
        ssize_t rc = pread(fd, dst + done, size - done,
                           (off_t)(offset + done));

        if (rc <= 0) {
            return -1;
        }
        done += (size_t)rc;
    }
    return 0;
}

int main(void)
{
    const uint64_t control = MYGPU_DEFAULT_SCENE_CONTROL_ADDR;
    char path[] = "/tmp/groad-xdma-async-XXXXXX";
    struct mygpu_hw_vertex vertices[3] = {
        {.x = 10, .y = 10, .z = 1},
        {.x = 100, .y = 10, .z = 1},
        {.x = 50, .y = 100, .z = 1},
    };
    struct mygpu_hw_primitive primitives[1] = {
        {.i0 = 0, .i1 = 1, .i2 = 2,
         .pipeline_state_low = (uint16_t)MYGPU_PIPELINE_STATE_DEFAULT,
         .color = 0xffffffffu,
         .flags = MYGPU_PIPELINE_STATE_DEFAULT & 0xffff0000u},
    };
    struct mygpu_hw_scene scene = {
        .clear_color = 0xff000000u,
        .indexed_draw = true,
        .vertex_count = 3,
        .triangle_count = 1,
        .vertex_capacity = 3,
        .primitive_capacity = 1,
        .vertices = vertices,
        .primitives = primitives,
    };
    struct mygpu_xdma_render_fence fence = {0};
    struct mygpu_xdma_render_stats stats = {0};
    struct mygpu_xdma xdma = {0};
    uint32_t magic = 0x47505535u;
    uint32_t version = MYGPU_RASTER_COMMAND_ONLY_VERSION;
    uint32_t status_beat[4] = {0, 7, 0, 0};
    uint32_t command_magic = 0;
    int fd = -1;
    int result = 1;

    fd = mkstemp(path);
    if (fd < 0 || ftruncate(fd, (off_t)MYGPU_TEXTURE_BUFFER_LIMIT_ADDR_1) != 0 ||
        write_exact(fd, control + 0x50u, &magic, sizeof(magic)) != 0 ||
        write_exact(fd, control + 0x90u, &version, sizeof(version)) != 0 ||
        write_exact(fd, control + 0x60u, status_beat,
                    sizeof(status_beat)) != 0) {
        perror("prepare sparse XDMA image");
        goto out;
    }

    xdma.base_dev = path;
    xdma.c2h_dev = path;
    xdma.h2c_dev = path;
    xdma.quiet = true;
    if (mygpu_xdma_submit_scene_to_ddr(
            &xdma, control, MYGPU_DEFAULT_FRAME_ADDR_1, &scene, 100, true,
            1, &fence) != 0) {
        perror("async submit");
        goto out;
    }
    if (!fence.active ||
        read_exact(fd, MYGPU_COMMAND_BUFFER_ADDR_1, &command_magic,
                   sizeof(command_magic)) != 0 ||
        command_magic != MYGPU_CMD_MAGIC) {
        fprintf(stderr, "second command slot was not populated correctly\n");
        goto out;
    }

    status_beat[1] = 8;
    status_beat[2] = 125000;
    if (write_exact(fd, control + 0x60u, status_beat,
                    sizeof(status_beat)) != 0 ||
        mygpu_xdma_wait_render(&xdma, &fence, &stats) != 0) {
        perror("async fence wait");
        goto out;
    }
    if (fence.active || stats.seq_before != 7 || stats.seq_after != 8 ||
        stats.hw_cycles != 125000) {
        fprintf(stderr, "unexpected async fence result\n");
        goto out;
    }

    printf("PASS async XDMA submit/fence slot=1 cmd=0x%llx seq=%u->%u\n",
           (unsigned long long)MYGPU_COMMAND_BUFFER_ADDR_1,
           stats.seq_before, stats.seq_after);
    result = 0;

out:
    if (fd >= 0) {
        close(fd);
    }
    unlink(path);
    return result;
}
