#include "mygpu_geometry_trace.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FNV64_OFFSET 1469598103934665603ull
#define FNV64_PRIME 1099511628211ull

struct mygpu_geometry_trace_writer {
    FILE *file;
    struct mygpu_geometry_trace_header header;
    uint64_t hash;
    int error;
};

_Static_assert(sizeof(struct mygpu_geometry_trace_header) == 64,
               "geometry trace header ABI");
_Static_assert(sizeof(struct mygpu_geometry_vertex) == 32,
               "geometry vertex ABI");
_Static_assert(sizeof(struct mygpu_geometry_primitive) == 16,
               "geometry primitive ABI");
_Static_assert(sizeof(struct mygpu_geometry_triangle) == 112,
               "geometry triangle ABI");

static uint64_t hash_bytes(uint64_t hash, const void *data, size_t size)
{
    const unsigned char *bytes = data;

    for (size_t i = 0; i < size; ++i) {
        hash ^= bytes[i];
        hash *= FNV64_PRIME;
    }
    return hash;
}

int mygpu_geometry_trace_writer_open(
    struct mygpu_geometry_trace_writer **writer_out, const char *path,
    enum mygpu_geometry_trace_backend backend, uint32_t width,
    uint32_t height, uint64_t user_cookie)
{
    return mygpu_geometry_trace_writer_open_scaled(
        writer_out, path, backend, width, height, 1u, user_cookie);
}

int mygpu_geometry_trace_writer_open_scaled(
    struct mygpu_geometry_trace_writer **writer_out, const char *path,
    enum mygpu_geometry_trace_backend backend, uint32_t width,
    uint32_t height, uint32_t render_scale, uint64_t user_cookie)
{
    struct mygpu_geometry_trace_writer *writer;

    if (!writer_out || !path || !path[0] || !width || !height ||
        (render_scale != 1u && render_scale != 2u) ||
        width % render_scale || height % render_scale ||
        (backend != MYGPU_GEOMETRY_TRACE_SOFTWARE &&
         backend != MYGPU_GEOMETRY_TRACE_FPGA)) {
        errno = EINVAL;
        return -1;
    }
    *writer_out = NULL;
    writer = calloc(1, sizeof(*writer));
    if (!writer) {
        return -1;
    }
    writer->file = fopen(path, "wb");
    if (!writer->file) {
        free(writer);
        return -1;
    }
    writer->header.magic = MYGPU_GEOMETRY_TRACE_MAGIC;
    writer->header.version = MYGPU_GEOMETRY_TRACE_VERSION;
    writer->header.header_size = sizeof(writer->header);
    writer->header.backend = backend;
    writer->header.record_size = sizeof(struct mygpu_geometry_triangle);
    writer->header.width = width;
    writer->header.height = height;
    writer->header.render_scale = render_scale;
    writer->header.render_width = width / render_scale;
    writer->header.render_height = height / render_scale;
    writer->header.user_cookie = user_cookie;
    writer->hash = FNV64_OFFSET;
    if (fwrite(&writer->header, sizeof(writer->header), 1, writer->file) != 1) {
        int saved_errno = errno ? errno : EIO;

        fclose(writer->file);
        free(writer);
        errno = saved_errno;
        return -1;
    }
    *writer_out = writer;
    return 0;
}

int mygpu_geometry_trace_writer_append(
    struct mygpu_geometry_trace_writer *writer,
    const struct mygpu_geometry_triangle *triangle)
{
    if (!writer || !writer->file || !triangle || writer->error ||
        writer->header.triangle_count == UINT32_MAX) {
        errno = writer && writer->error ? writer->error : EINVAL;
        return -1;
    }
    if (fwrite(triangle, sizeof(*triangle), 1, writer->file) != 1) {
        writer->error = errno ? errno : EIO;
        errno = writer->error;
        return -1;
    }
    writer->hash = hash_bytes(writer->hash, triangle, sizeof(*triangle));
    writer->header.triangle_count++;
    return 0;
}

int mygpu_geometry_trace_writer_close(
    struct mygpu_geometry_trace_writer *writer)
{
    int error;

    if (!writer) {
        errno = EINVAL;
        return -1;
    }
    error = writer->error;
    writer->header.payload_hash = writer->hash;
    if (!error && fseek(writer->file, 0, SEEK_SET) != 0) {
        error = errno ? errno : EIO;
    }
    if (!error &&
        fwrite(&writer->header, sizeof(writer->header), 1, writer->file) != 1) {
        error = errno ? errno : EIO;
    }
    if (!error && fflush(writer->file) != 0) {
        error = errno ? errno : EIO;
    }
    if (fclose(writer->file) != 0 && !error) {
        error = errno ? errno : EIO;
    }
    free(writer);
    if (error) {
        errno = error;
        return -1;
    }
    return 0;
}
