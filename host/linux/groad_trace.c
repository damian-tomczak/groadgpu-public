#define _POSIX_C_SOURCE 200809L

#include "groad_trace.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define GROAD_TRACE_MAGIC 0x43545247u /* "GRTC" in little endian */
#define GROAD_TRACE_VERSION 2u
#define GROAD_TRACE_ENDIAN 0x01020304u
#define GROAD_TRACE_HASH_OFFSET 14695981039346656037ull
#define GROAD_TRACE_HASH_PRIME 1099511628211ull

#define GROAD_TRACE_SCENE_INDEXED (1u << 0)
#define GROAD_TRACE_SCENE_MODEL_SPACE (1u << 1)
#define GROAD_TRACE_SCENE_TEXTURED (1u << 2)
#define GROAD_TRACE_SCENE_VALID_FLAGS                                      \
    (GROAD_TRACE_SCENE_INDEXED | GROAD_TRACE_SCENE_MODEL_SPACE |           \
     GROAD_TRACE_SCENE_TEXTURED)

struct groad_trace_file_header {
    uint32_t magic;
    uint32_t version;
    uint32_t header_size;
    uint32_t endian;
    uint32_t width;
    uint32_t height;
    uint32_t scene_flags;
    uint32_t clear_color;
    uint32_t vertex_count;
    uint32_t triangle_count;
    uint32_t draw_count;
    uint32_t texture_count;
    uint32_t texture_table_generation;
    uint32_t model_vertex_stride;
    uint32_t draw_stride;
    uint32_t texture_desc_stride;
    uint32_t command_abi_version;
    uint32_t reserved32;
    uint64_t body_bytes;
    uint64_t body_hash;
    uint64_t reserved[5];
};

struct groad_trace_texture_desc {
    uint32_t object_name;
    uint32_t generation;
    uint32_t width;
    uint32_t height;
    uint32_t mip_level_count;
    uint32_t min_filter;
    uint32_t mag_filter;
    uint32_t wrap_s;
    uint32_t wrap_t;
    uint32_t storage;
};

struct groad_trace_mip_desc {
    uint32_t width;
    uint32_t height;
    uint32_t byte_count;
    uint32_t reserved;
};

struct groad_trace {
    struct mygpu_hw_scene scene;
    struct groad_trace_info info;
};

struct groad_trace_io {
    FILE *file;
    uint64_t bytes;
    uint64_t hash;
};

_Static_assert(sizeof(struct groad_trace_file_header) == 128u,
               "gtrace header ABI changed");
_Static_assert(sizeof(struct groad_trace_texture_desc) == 40u,
               "gtrace texture descriptor ABI changed");
_Static_assert(sizeof(struct groad_trace_mip_desc) == 16u,
               "gtrace mip descriptor ABI changed");

static uint64_t trace_hash_bytes(uint64_t hash, const void *data, size_t size)
{
    const unsigned char *bytes = data;

    for (size_t i = 0; i < size; ++i) {
        hash ^= bytes[i];
        hash *= GROAD_TRACE_HASH_PRIME;
    }
    return hash;
}

static uint32_t next_mip_dimension(uint32_t value)
{
    return value > 1u ? value / 2u : 1u;
}

static uint64_t primitive_triangle_count(uint32_t topology,
                                         uint32_t vertex_count)
{
    switch (topology) {
    case MYGPU_DRAW_TRIANGLES:
        return vertex_count / 3u;
    case MYGPU_DRAW_QUADS:
        return (uint64_t)(vertex_count / 4u) * 2u;
    case MYGPU_DRAW_TRIANGLE_STRIP:
    case MYGPU_DRAW_TRIANGLE_FAN:
    case MYGPU_DRAW_POLYGON:
        return vertex_count >= 3u ? vertex_count - 2u : 0u;
    default:
        return UINT64_MAX;
    }
}

static int valid_texture_filter(uint32_t filter, bool magnification)
{
    if (filter == MYGPU_NEAREST || filter == MYGPU_LINEAR) {
        return 1;
    }
    return !magnification &&
        (filter == MYGPU_NEAREST_MIPMAP_NEAREST ||
         filter == MYGPU_LINEAR_MIPMAP_NEAREST ||
         filter == MYGPU_NEAREST_MIPMAP_LINEAR ||
         filter == MYGPU_LINEAR_MIPMAP_LINEAR);
}

static int valid_texture_wrap(uint32_t wrap)
{
    return wrap == MYGPU_CLAMP || wrap == MYGPU_REPEAT ||
           wrap == MYGPU_CLAMP_TO_EDGE;
}

static int validate_scene(const struct mygpu_hw_scene *scene)
{
    uint64_t triangle_count = 0;

    if (!scene || !scene->model_space || !scene->indexed_draw ||
        (scene->vertex_count != 0 && !scene->model_vertices) ||
        (scene->draw_count != 0 && !scene->draws) ||
        (scene->texture_resource_count != 0 && !scene->texture_resources) ||
        scene->texture_resource_count > MYGPU_TEXTURE_OBJECT_LIMIT) {
        errno = EINVAL;
        return -1;
    }

    for (uint32_t i = 0; i < scene->draw_count; ++i) {
        const struct mygpu_hw_draw *draw = &scene->draws[i];
        uint64_t end = (uint64_t)draw->first_vertex + draw->vertex_count;
        uint64_t draw_triangles =
            primitive_triangle_count(draw->topology, draw->vertex_count);

        if (end > scene->vertex_count || draw_triangles == UINT64_MAX ||
            UINT64_MAX - triangle_count < draw_triangles) {
            errno = EINVAL;
            return -1;
        }
        triangle_count += draw_triangles;
    }
    if (triangle_count != scene->triangle_count) {
        errno = EINVAL;
        return -1;
    }

    for (uint32_t i = 0; i < scene->vertex_count; ++i) {
        uint32_t flags = scene->model_vertices[i].flags;
        uint32_t resource_index;

        if (!(flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0)) {
            continue;
        }
        resource_index = (flags & MYGPU_PRIMITIVE_TEXTURE_SLOT_MASK) >>
                         MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;
        if (resource_index >= scene->texture_resource_count) {
            errno = EINVAL;
            return -1;
        }
    }

    for (uint32_t i = 0; i < scene->texture_resource_count; ++i) {
        const struct mygpu_hw_texture_resource *texture =
            &scene->texture_resources[i];
        uint32_t width = texture->width;
        uint32_t height = texture->height;
        uint32_t format = texture->format ? texture->format :
            MYGPU_TEXTURE_ARGB8888_TILED_4X4;

        if (width == 0 || height == 0 ||
            texture->mip_level_count == 0 ||
            texture->mip_level_count > MYGPU_TEXTURE_MAX_MIP_LEVELS ||
            !valid_texture_filter(texture->min_filter, false) ||
            !valid_texture_filter(texture->mag_filter, true) ||
            !valid_texture_wrap(texture->wrap_s) ||
            !valid_texture_wrap(texture->wrap_t) ||
            (format != MYGPU_TEXTURE_ARGB8888_TILED_4X4 &&
             format != MYGPU_TEXTURE_INDEX8_TILED_4X4) ||
            (format == MYGPU_TEXTURE_INDEX8_TILED_4X4 &&
             (!texture->palette || texture->palette_key == 0))) {
            errno = EINVAL;
            return -1;
        }
        for (uint32_t level = 0; level < texture->mip_level_count; ++level) {
            if (!texture->mip_pixels[level] ||
                (format == MYGPU_TEXTURE_INDEX8_TILED_4X4 &&
                 !texture->mip_indices[level]) ||
                (size_t)width > SIZE_MAX / height / sizeof(uint32_t)) {
                errno = EINVAL;
                return -1;
            }
            width = next_mip_dimension(width);
            height = next_mip_dimension(height);
        }
    }

    if (scene->texture_enabled != (scene->texture_resource_count != 0)) {
        errno = EINVAL;
        return -1;
    }
    return 0;
}

static int trace_write_body(struct groad_trace_io *io, const void *data,
                            size_t size)
{
    if (size == 0) {
        return 0;
    }
    if (!io || !io->file || !data || UINT64_MAX - io->bytes < size) {
        errno = EOVERFLOW;
        return -1;
    }
    if (fwrite(data, 1, size, io->file) != size) {
        if (errno == 0) {
            errno = EIO;
        }
        return -1;
    }
    io->hash = trace_hash_bytes(io->hash, data, size);
    io->bytes += size;
    return 0;
}

static int trace_read_body(struct groad_trace_io *io, void *data, size_t size)
{
    if (size == 0) {
        return 0;
    }
    if (!io || !io->file || !data || UINT64_MAX - io->bytes < size) {
        errno = EOVERFLOW;
        return -1;
    }
    if (fread(data, 1, size, io->file) != size) {
        errno = EPROTO;
        return -1;
    }
    io->hash = trace_hash_bytes(io->hash, data, size);
    io->bytes += size;
    return 0;
}

static uint32_t scene_flags(const struct mygpu_hw_scene *scene)
{
    uint32_t flags = 0;

    if (scene->indexed_draw) {
        flags |= GROAD_TRACE_SCENE_INDEXED;
    }
    if (scene->model_space) {
        flags |= GROAD_TRACE_SCENE_MODEL_SPACE;
    }
    if (scene->texture_enabled) {
        flags |= GROAD_TRACE_SCENE_TEXTURED;
    }
    return flags;
}

int groad_trace_save(const char *path, uint32_t width, uint32_t height,
                     const struct mygpu_hw_scene *scene)
{
    struct groad_trace_file_header header = {0};
    struct groad_trace_io io = {0};
    char *temporary_path = NULL;
    size_t temporary_size;
    int saved_errno = 0;
    int rc = -1;

    if (!path || path[0] == '\0' || width == 0 || height == 0 ||
        validate_scene(scene) != 0) {
        if (errno == 0) {
            errno = EINVAL;
        }
        return -1;
    }
    if (strlen(path) > SIZE_MAX - 48u) {
        errno = ENAMETOOLONG;
        return -1;
    }
    temporary_size = strlen(path) + 48u;
    temporary_path = malloc(temporary_size);
    if (!temporary_path) {
        return -1;
    }
    {
        int length = snprintf(temporary_path, temporary_size, "%s.tmp.%ld",
                              path, (long)getpid());

        if (length < 0 || (size_t)length >= temporary_size) {
            errno = ENAMETOOLONG;
            goto out;
        }
    }

    io.file = fopen(temporary_path, "wb+");
    if (!io.file) {
        goto out;
    }
    if (fwrite(&header, 1, sizeof(header), io.file) != sizeof(header)) {
        if (errno == 0) {
            errno = EIO;
        }
        goto out;
    }
    io.hash = GROAD_TRACE_HASH_OFFSET;

    if (trace_write_body(&io, scene->model_vertices,
                         (size_t)scene->vertex_count *
                             sizeof(*scene->model_vertices)) != 0 ||
        trace_write_body(&io, scene->draws,
                         (size_t)scene->draw_count *
                             sizeof(*scene->draws)) != 0) {
        goto out;
    }

    for (uint32_t i = 0; i < scene->texture_resource_count; ++i) {
        const struct mygpu_hw_texture_resource *texture =
            &scene->texture_resources[i];
        struct groad_trace_texture_desc descriptor = {
            .object_name = texture->object_name,
            .generation = texture->generation,
            .width = texture->width,
            .height = texture->height,
            .mip_level_count = texture->mip_level_count,
            .min_filter = texture->min_filter,
            .mag_filter = texture->mag_filter,
            .wrap_s = texture->wrap_s,
            .wrap_t = texture->wrap_t,
            .storage =
                ((texture->palette_key & 0xffffu) << 16) |
                ((texture->format ? texture->format :
                  MYGPU_TEXTURE_ARGB8888_TILED_4X4) & 0xffffu),
        };
        uint32_t format = descriptor.storage & 0xffffu;
        uint32_t mip_width = texture->width;
        uint32_t mip_height = texture->height;

        if (trace_write_body(&io, &descriptor, sizeof(descriptor)) != 0) {
            goto out;
        }
        if (format == MYGPU_TEXTURE_INDEX8_TILED_4X4 &&
            trace_write_body(&io, texture->palette,
                             256u * sizeof(uint32_t)) != 0) {
            goto out;
        }
        for (uint32_t level = 0; level < texture->mip_level_count; ++level) {
            size_t bytes = (size_t)mip_width * mip_height *
                (format == MYGPU_TEXTURE_INDEX8_TILED_4X4 ?
                    sizeof(uint8_t) : sizeof(uint32_t));
            struct groad_trace_mip_desc mip = {
                .width = mip_width,
                .height = mip_height,
                .byte_count = (uint32_t)bytes,
            };

            if (bytes > UINT32_MAX ||
                trace_write_body(&io, &mip, sizeof(mip)) != 0 ||
                trace_write_body(
                    &io,
                    format == MYGPU_TEXTURE_INDEX8_TILED_4X4 ?
                        (const void *)texture->mip_indices[level] :
                        (const void *)texture->mip_pixels[level],
                    bytes) != 0) {
                if (bytes > UINT32_MAX) {
                    errno = EFBIG;
                }
                goto out;
            }
            mip_width = next_mip_dimension(mip_width);
            mip_height = next_mip_dimension(mip_height);
        }
    }

    header.magic = GROAD_TRACE_MAGIC;
    header.version = GROAD_TRACE_VERSION;
    header.header_size = sizeof(header);
    header.endian = GROAD_TRACE_ENDIAN;
    header.width = width;
    header.height = height;
    header.scene_flags = scene_flags(scene);
    header.clear_color = scene->clear_color;
    header.vertex_count = scene->vertex_count;
    header.triangle_count = scene->triangle_count;
    header.draw_count = scene->draw_count;
    header.texture_count = scene->texture_resource_count;
    header.texture_table_generation = scene->texture_table_generation;
    header.model_vertex_stride = sizeof(*scene->model_vertices);
    header.draw_stride = sizeof(*scene->draws);
    header.texture_desc_stride = sizeof(struct groad_trace_texture_desc);
    header.command_abi_version = MYGPU_CMD_ABI_VERSION;
    header.body_bytes = io.bytes;
    header.body_hash = io.hash;

    if (fflush(io.file) != 0 || fseek(io.file, 0, SEEK_SET) != 0 ||
        fwrite(&header, 1, sizeof(header), io.file) != sizeof(header) ||
        fflush(io.file) != 0 || fsync(fileno(io.file)) != 0) {
        if (errno == 0) {
            errno = EIO;
        }
        goto out;
    }
    if (fclose(io.file) != 0) {
        io.file = NULL;
        goto out;
    }
    io.file = NULL;
    if (rename(temporary_path, path) != 0) {
        goto out;
    }
    rc = 0;

out:
    saved_errno = errno;
    if (io.file) {
        fclose(io.file);
    }
    if (rc != 0 && temporary_path) {
        unlink(temporary_path);
    }
    free(temporary_path);
    errno = saved_errno;
    return rc;
}

static void trace_release_scene_textures(struct mygpu_hw_scene *scene)
{
    if (!scene || !scene->texture_resources) {
        return;
    }
    for (uint32_t i = 0; i < scene->texture_resource_count; ++i) {
        struct mygpu_hw_texture_resource *texture =
            &scene->texture_resources[i];

        for (uint32_t level = 0;
             level < texture->mip_level_count &&
             level < MYGPU_TEXTURE_MAX_MIP_LEVELS;
             ++level) {
            free((void *)texture->mip_pixels[level]);
            texture->mip_pixels[level] = NULL;
            free((void *)texture->mip_indices[level]);
            texture->mip_indices[level] = NULL;
        }
        free((void *)texture->palette);
        texture->palette = NULL;
    }
}

void groad_trace_destroy(struct groad_trace *trace)
{
    if (!trace) {
        return;
    }
    trace_release_scene_textures(&trace->scene);
    mygpu_hw_scene_destroy(&trace->scene);
    free(trace);
}

int groad_trace_load(const char *path, struct groad_trace **out)
{
    struct groad_trace_file_header header;
    struct groad_trace_io io = {0};
    struct groad_trace *trace = NULL;
    struct stat st;
    uint32_t flags;
    int saved_errno;
    int rc = -1;

    if (!path || !out) {
        errno = EINVAL;
        return -1;
    }
    *out = NULL;
    if (stat(path, &st) != 0 || st.st_size < (off_t)sizeof(header)) {
        if (errno == 0) {
            errno = EPROTO;
        }
        return -1;
    }
    io.file = fopen(path, "rb");
    if (!io.file) {
        return -1;
    }
    if (fread(&header, 1, sizeof(header), io.file) != sizeof(header)) {
        errno = EPROTO;
        goto out;
    }
    if (header.magic != GROAD_TRACE_MAGIC ||
        header.version != GROAD_TRACE_VERSION ||
        header.header_size != sizeof(header) ||
        header.endian != GROAD_TRACE_ENDIAN ||
        header.width == 0 || header.height == 0 ||
        (header.scene_flags & ~GROAD_TRACE_SCENE_VALID_FLAGS) != 0 ||
        !(header.scene_flags & GROAD_TRACE_SCENE_INDEXED) ||
        !(header.scene_flags & GROAD_TRACE_SCENE_MODEL_SPACE) ||
        header.model_vertex_stride != sizeof(struct mygpu_hw_model_vertex) ||
        header.draw_stride != sizeof(struct mygpu_hw_draw) ||
        header.texture_desc_stride !=
            sizeof(struct groad_trace_texture_desc) ||
        header.command_abi_version != MYGPU_CMD_ABI_VERSION ||
        header.texture_count > MYGPU_TEXTURE_OBJECT_LIMIT ||
        header.body_bytes !=
            (uint64_t)st.st_size - sizeof(struct groad_trace_file_header)) {
        errno = EPROTO;
        goto out;
    }

    trace = calloc(1, sizeof(*trace));
    if (!trace) {
        goto out;
    }
    mygpu_hw_scene_init(&trace->scene);
    if (mygpu_hw_scene_reserve_model(&trace->scene, header.vertex_count,
                                     header.draw_count) != 0) {
        goto out;
    }
    trace->scene.clear_color = header.clear_color;
    trace->scene.indexed_draw = true;
    trace->scene.model_space = true;
    trace->scene.texture_enabled =
        (header.scene_flags & GROAD_TRACE_SCENE_TEXTURED) != 0;
    trace->scene.vertex_count = header.vertex_count;
    trace->scene.triangle_count = header.triangle_count;
    trace->scene.draw_count = header.draw_count;
    trace->scene.texture_table_generation =
        header.texture_table_generation;

    io.hash = GROAD_TRACE_HASH_OFFSET;
    if (trace_read_body(&io, trace->scene.model_vertices,
                        (size_t)header.vertex_count *
                            sizeof(*trace->scene.model_vertices)) != 0 ||
        trace_read_body(&io, trace->scene.draws,
                        (size_t)header.draw_count *
                            sizeof(*trace->scene.draws)) != 0) {
        goto out;
    }

    if (header.texture_count != 0) {
        trace->scene.texture_resources =
            calloc(header.texture_count,
                   sizeof(*trace->scene.texture_resources));
        if (!trace->scene.texture_resources) {
            goto out;
        }
        trace->scene.texture_resource_capacity = header.texture_count;
        trace->scene.texture_resource_count = header.texture_count;
    }

    for (uint32_t i = 0; i < header.texture_count; ++i) {
        struct groad_trace_texture_desc descriptor;
        struct mygpu_hw_texture_resource *texture =
            &trace->scene.texture_resources[i];
        uint32_t expected_width;
        uint32_t expected_height;

        if (trace_read_body(&io, &descriptor, sizeof(descriptor)) != 0 ||
            descriptor.width == 0 || descriptor.height == 0 ||
            descriptor.mip_level_count == 0 ||
            descriptor.mip_level_count > MYGPU_TEXTURE_MAX_MIP_LEVELS) {
            errno = EPROTO;
            goto out;
        }
        texture->object_name = descriptor.object_name;
        texture->generation = descriptor.generation;
        texture->width = descriptor.width;
        texture->height = descriptor.height;
        texture->mip_level_count = descriptor.mip_level_count;
        texture->min_filter = descriptor.min_filter;
        texture->mag_filter = descriptor.mag_filter;
        texture->wrap_s = descriptor.wrap_s;
        texture->wrap_t = descriptor.wrap_t;
        texture->format = descriptor.storage & 0xffffu;
        texture->palette_key = descriptor.storage >> 16;
        if (texture->format != MYGPU_TEXTURE_ARGB8888_TILED_4X4 &&
            texture->format != MYGPU_TEXTURE_INDEX8_TILED_4X4) {
            errno = EPROTO;
            goto out;
        }
        if (texture->format == MYGPU_TEXTURE_INDEX8_TILED_4X4) {
            uint32_t *palette = malloc(256u * sizeof(*palette));

            if (!palette || texture->palette_key == 0) {
                free(palette);
                errno = texture->palette_key == 0 ? EPROTO : ENOMEM;
                goto out;
            }
            texture->palette = palette;
            if (trace_read_body(&io, palette,
                                256u * sizeof(*palette)) != 0) {
                goto out;
            }
        }
        expected_width = descriptor.width;
        expected_height = descriptor.height;

        for (uint32_t level = 0; level < descriptor.mip_level_count; ++level) {
            struct groad_trace_mip_desc mip;
            size_t expected_bytes;
            void *pixels;

            if ((size_t)expected_width >
                SIZE_MAX / expected_height / sizeof(uint32_t)) {
                errno = EOVERFLOW;
                goto out;
            }
            expected_bytes = (size_t)expected_width * expected_height *
                (texture->format == MYGPU_TEXTURE_INDEX8_TILED_4X4 ?
                    sizeof(uint8_t) : sizeof(uint32_t));
            if (trace_read_body(&io, &mip, sizeof(mip)) != 0 ||
                mip.width != expected_width ||
                mip.height != expected_height ||
                mip.byte_count != expected_bytes) {
                errno = EPROTO;
                goto out;
            }
            pixels = malloc(expected_bytes);
            if (!pixels) {
                goto out;
            }
            if (texture->format == MYGPU_TEXTURE_INDEX8_TILED_4X4) {
                texture->mip_indices[level] = pixels;
            } else {
                texture->mip_pixels[level] = pixels;
            }
            if (trace_read_body(&io, pixels, expected_bytes) != 0) {
                goto out;
            }
            if (texture->format == MYGPU_TEXTURE_INDEX8_TILED_4X4) {
                uint32_t *expanded =
                    malloc((size_t)expected_width * expected_height *
                           sizeof(*expanded));

                if (!expanded) {
                    goto out;
                }
                texture->mip_pixels[level] = expanded;
                for (size_t texel = 0;
                     texel < (size_t)expected_width * expected_height;
                     ++texel) {
                    expanded[texel] = texture->palette[
                        ((const uint8_t *)pixels)[texel]];
                }
            }
            expected_width = next_mip_dimension(expected_width);
            expected_height = next_mip_dimension(expected_height);
        }
    }

    if (io.bytes != header.body_bytes || io.hash != header.body_hash ||
        fgetc(io.file) != EOF || validate_scene(&trace->scene) != 0) {
        errno = EPROTO;
        goto out;
    }

    flags = scene_flags(&trace->scene);
    if (flags != header.scene_flags) {
        errno = EPROTO;
        goto out;
    }
    trace->info.format_version = header.version;
    trace->info.command_abi_version = header.command_abi_version;
    trace->info.width = header.width;
    trace->info.height = header.height;
    trace->info.vertex_count = header.vertex_count;
    trace->info.triangle_count = header.triangle_count;
    trace->info.draw_count = header.draw_count;
    trace->info.texture_count = header.texture_count;
    trace->info.body_bytes = header.body_bytes;
    trace->info.body_hash = header.body_hash;
    *out = trace;
    trace = NULL;
    rc = 0;

out:
    saved_errno = errno;
    if (io.file) {
        fclose(io.file);
    }
    groad_trace_destroy(trace);
    errno = saved_errno;
    return rc;
}

int groad_trace_get_info(const struct groad_trace *trace,
                         struct groad_trace_info *info)
{
    if (!trace || !info) {
        errno = EINVAL;
        return -1;
    }
    *info = trace->info;
    return 0;
}

const struct mygpu_hw_scene *groad_trace_get_scene(
    const struct groad_trace *trace)
{
    return trace ? &trace->scene : NULL;
}

int groad_trace_get_scene_prefix(const struct groad_trace *trace,
                                 uint32_t draw_limit,
                                 struct mygpu_hw_scene *scene)
{
    uint64_t triangle_count = 0;
    uint32_t vertex_count = 0;

    if (!trace || !scene || draw_limit > trace->scene.draw_count) {
        errno = EINVAL;
        return -1;
    }

    *scene = trace->scene;
    scene->draw_count = draw_limit;
    for (uint32_t i = 0; i < draw_limit; ++i) {
        const struct mygpu_hw_draw *draw = &trace->scene.draws[i];
        uint32_t end = draw->first_vertex + draw->vertex_count;
        uint64_t draw_triangles =
            primitive_triangle_count(draw->topology, draw->vertex_count);

        if (end > vertex_count) {
            vertex_count = end;
        }
        triangle_count += draw_triangles;
    }
    scene->vertex_count = vertex_count;
    scene->triangle_count = (uint32_t)triangle_count;
    return 0;
}
