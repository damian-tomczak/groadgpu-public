#define _DEFAULT_SOURCE
#include "mygpu_descriptor_trace.h"

#include <drm/groad_drm.h>
#include <endian.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

_Static_assert(sizeof(struct drm_groad_descriptor_trace) == 64,
               "GDES header size changed");

int mygpu_descriptor_trace_write(const char *path, const void *data,
                                 size_t size, uint64_t user_cookie)
{
    struct drm_groad_descriptor_trace h;
    FILE *file;
    size_t bytes;
    int saved_errno = 0;

    if (!path || !data || size < sizeof(h)) {
        errno = EINVAL;
        return -1;
    }
    memcpy(&h, data, sizeof(h));
    if (h.magic != GROAD_DESCRIPTOR_TRACE_MAGIC ||
        h.version != GROAD_DESCRIPTOR_TRACE_VERSION ||
        h.header_size != sizeof(h) || h.reserved ||
        !user_cookie || h.user_cookie != user_cookie ||
        h.flags & ~GROAD_DESCRIPTOR_TRACE_ALL ||
        !(h.flags & GROAD_DESCRIPTOR_TRACE_EXPECTED) || h.result > 0 ||
        (!h.result && h.flags != GROAD_DESCRIPTOR_TRACE_ALL) ||
        ((h.flags & GROAD_DESCRIPTOR_TRACE_AFTER) &&
         !(h.flags & GROAD_DESCRIPTOR_TRACE_BEFORE)) ||
        ((h.flags & GROAD_DESCRIPTOR_TRACE_SETUP) &&
         !(h.flags & GROAD_DESCRIPTOR_TRACE_AFTER)) ||
        h.descriptor_count > GROAD_DESCRIPTOR_TRACE_MAX_COUNT ||
        h.primitive_count > GROAD_GEOMETRY_TRACE_MAX_PRIMITIVES ||
        h.setup_bytes != ((h.flags & GROAD_DESCRIPTOR_TRACE_SETUP) ?
            h.primitive_count * GROAD_DESCRIPTOR_TRACE_SETUP_STRIDE : 0u)) {
        errno = EPROTO;
        return -1;
    }
    bytes = GROAD_DESCRIPTOR_TRACE_SETUP_OFFSET + (size_t)h.setup_bytes;
    if (size < bytes) {
        errno = EOVERFLOW;
        return -1;
    }
    h.magic = htole32(h.magic);
    h.version = htole16(h.version);
    h.header_size = htole16(h.header_size);
    h.flags = htole32(h.flags);
    h.result = (int32_t)htole32((uint32_t)h.result);
    h.user_cookie = htole64(h.user_cookie);
    h.table_vram = htole64(h.table_vram);
    h.texture_vram = htole64(h.texture_vram);
    h.descriptor_count = htole32(h.descriptor_count);
    h.primitive_count = htole32(h.primitive_count);
    h.setup_bytes = htole32(h.setup_bytes);
    h.raster_version = htole32(h.raster_version);
    file = fopen(path, "wb");
    if (!file)
        return -1;
    if (fwrite(&h, sizeof(h), 1, file) != 1 ||
        fwrite((const unsigned char *)data + sizeof(h),
               bytes - sizeof(h), 1, file) != 1)
        saved_errno = errno ? errno : EIO;
    if (fclose(file) != 0 && !saved_errno)
        saved_errno = errno;
    if (saved_errno) {
        errno = saved_errno;
        return -1;
    }
    return 0;
}
