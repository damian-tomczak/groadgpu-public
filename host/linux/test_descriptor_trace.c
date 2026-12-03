#define _POSIX_C_SOURCE 200809L
#include "mygpu_descriptor_trace.h"
#include <drm/groad_drm.h>
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

_Static_assert(sizeof(struct drm_groad_exec) == 128, "EXEC ioctl ABI changed");
_Static_assert(sizeof(struct drm_groad_descriptor_trace) == 64, "GDES ABI changed");

int main(void)
{
    size_t size = GROAD_DESCRIPTOR_TRACE_SETUP_OFFSET + 256;
    unsigned char *data = calloc(1, size);
    struct drm_groad_descriptor_trace *h = (void *)data;
    char path[] = "/tmp/groad-descriptor-XXXXXX";
    int fd = mkstemp(path);
    unsigned char header[64];
    FILE *file;
    assert(data && fd >= 0);
    close(fd);
    *h = (struct drm_groad_descriptor_trace) {
        .magic = GROAD_DESCRIPTOR_TRACE_MAGIC, .version = 1, .header_size = 64,
        .flags = 15, .user_cookie = 0x12345678, .descriptor_count = 35,
        .primitive_count = 1, .setup_bytes = 256, .table_vram = 0xc1000000,
        .texture_vram = 0xc2000000, .raster_version = 0xf0099,
    };
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == 0);
    file = fopen(path, "rb");
    assert(file && fread(header, sizeof(header), 1, file) == 1);
    assert(!memcmp(header, "GDES\1\0\100\0", 8));
    assert(header[16] == 0x78 && header[17] == 0x56 && header[18] == 0x34 && header[19] == 0x12);
    assert(fseek(file, 0, SEEK_END) == 0 && ftell(file) == (long)size);
    fclose(file);
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie + 1) == -1);
    assert(errno == EPROTO);
    assert(mygpu_descriptor_trace_write(path, data, size - 1, h->user_cookie) == -1);
    assert(errno == EOVERFLOW);
    h->magic = 0;
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == -1);
    h->magic = GROAD_DESCRIPTOR_TRACE_MAGIC;
    h->descriptor_count = 4097;
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == -1);
    h->descriptor_count = 4096;
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == 0);
    h->setup_bytes = 0;
    h->flags = 3;
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == -1);
    h->result = -EIO;
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == 0);
    file = fopen(path, "rb");
    assert(file && fseek(file, 0, SEEK_END) == 0);
    assert(ftell(file) == GROAD_DESCRIPTOR_TRACE_SETUP_OFFSET);
    fclose(file);
    h->flags = 5; /* AFTER without BEFORE is not a valid capture sequence. */
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == -1);
    h->flags = 15;
    h->result = 0;
    h->primitive_count = 0;
    h->descriptor_count = 0;
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == 0);
    h->primitive_count = GROAD_GEOMETRY_TRACE_MAX_PRIMITIVES + 1;
    assert(mygpu_descriptor_trace_write(path, data, size, h->user_cookie) == -1);
    unlink(path);
    free(data);
    puts("PASS descriptor trace: ABI, export, cookie, bounds, partial/error and empty capture");
    return 0;
}
