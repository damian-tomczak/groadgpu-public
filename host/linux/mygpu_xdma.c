#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64

#include "mygpu.h"
#include "mygpu_cmd.h"
#include "groad_raster_caps.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#define MYGPU_HW_TIMING_RASTER_VERSION 0x000c0000u
#define MYGPU_SPLIT_CLOCK_RASTER_VERSION 0x000e0000u
#define MYGPU_FURY_CLOCK_RASTER_VERSION 0x000f0000u
#define MYGPU_LEGACY_RASTER_CLOCK_HZ 250000000ull
#define MYGPU_SPLIT_RASTER_CLOCK_HZ 125000000ull
#define MYGPU_FURY_RASTER_CLOCK_HZ 400000000ull
#define MYGPU_FNV1A64_OFFSET 1469598103934665603ull
#define MYGPU_FNV1A64_PRIME 1099511628211ull
#define MYGPU_TEXTURE_TILE_WIDTH 4u
#define MYGPU_TEXTURE_TILE_HEIGHT 4u
#define MYGPU_TEXTURE_ARGB_TILE_BYTES 64u
#define MYGPU_TEXTURE_INDEX_TILE_BYTES 16u
#define MYGPU_TEXTURE_PALETTE_BYTES 1024u
#define MYGPU_TEXTURE_DESCRIPTOR_BYTES 16u

_Static_assert(sizeof(struct mygpu_screen_vertex) == 16,
               "screen vertex ABI must stay 16 bytes");
_Static_assert(sizeof(struct mygpu_setup_primitive) == 32,
               "setup primitive ABI must stay 32 bytes");
_Static_assert(sizeof(struct mygpu_indexed_primitive) == 16,
               "indexed primitive ABI must stay 16 bytes");
_Static_assert(sizeof(struct mygpu_model_vertex) == 32,
               "model vertex ABI must stay 32 bytes");
_Static_assert(offsetof(struct mygpu_model_vertex, u_q17_15) == 12,
               "model U coordinate ABI offset changed");
_Static_assert(offsetof(struct mygpu_model_vertex, v_q17_15) == 16,
               "model V coordinate ABI offset changed");
_Static_assert(offsetof(struct mygpu_model_vertex, color) == 20,
               "model color ABI offset changed");
_Static_assert(offsetof(struct mygpu_model_vertex, flags) == 24,
               "model flags ABI offset changed");
_Static_assert(sizeof(struct mygpu_draw_arrays) == 112,
               "draw packet ABI must stay 112 bytes");

static int validate_pipeline_state(uint32_t state)
{
    uint32_t blend_mode =
        (state & MYGPU_PIPELINE_BLEND_MODE_MASK) >>
        MYGPU_PIPELINE_BLEND_MODE_SHIFT;

    if ((state & ~MYGPU_PIPELINE_STATE_VALID_MASK) != 0u ||
        blend_mode > MYGPU_BLEND_MODE_DST_COLOR) {
        errno = EINVAL;
        return -1;
    }
    return 0;
}

static int make_dev_path(char *dst, size_t dst_size,
                         const char *base_dev, const char *suffix)
{
    int n = snprintf(dst, dst_size, "%s%s", base_dev, suffix);

    if (n < 0 || (size_t)n >= dst_size) {
        errno = ENAMETOOLONG;
        return -1;
    }
    return 0;
}

static int get_h2c_path(const struct mygpu_xdma *xdma,
                        char *path_buf, size_t path_buf_size,
                        const char **path_out)
{
    const char *path;

    if (!xdma || !path_out) {
        errno = EINVAL;
        return -1;
    }

    path = xdma->h2c_dev;
    if (!path) {
        if (make_dev_path(path_buf, path_buf_size,
                          xdma->base_dev ? xdma->base_dev : "/dev/xdma0",
                          "_h2c_0") != 0) {
            perror("H2C path");
            return -1;
        }
        path = path_buf;
    }

    *path_out = path;
    return 0;
}

static int get_c2h_path(const struct mygpu_xdma *xdma,
                        char *path_buf, size_t path_buf_size,
                        const char **path_out)
{
    const char *path;

    if (!xdma || !path_out) {
        errno = EINVAL;
        return -1;
    }

    path = xdma->c2h_dev;
    if (!path) {
        if (make_dev_path(path_buf, path_buf_size,
                          xdma->base_dev ? xdma->base_dev : "/dev/xdma0",
                          "_c2h_0") != 0) {
            perror("C2H path");
            return -1;
        }
        path = path_buf;
    }

    *path_out = path;
    return 0;
}

static void put_u16_le(uint8_t *dst, uint16_t value)
{
    dst[0] = (uint8_t)(value & 0xffu);
    dst[1] = (uint8_t)((value >> 8) & 0xffu);
}

static void put_u32_le(uint8_t *dst, uint32_t value)
{
    dst[0] = (uint8_t)(value & 0xffu);
    dst[1] = (uint8_t)((value >> 8) & 0xffu);
    dst[2] = (uint8_t)((value >> 16) & 0xffu);
    dst[3] = (uint8_t)((value >> 24) & 0xffu);
}

static void put_s32_le(uint8_t *dst, int32_t value)
{
    put_u32_le(dst, (uint32_t)value);
}

static int texture_tiled_4x4_layout(uint32_t width, uint32_t height,
                                    uint32_t format,
                                    uint32_t *stride_out,
                                    size_t *size_out)
{
    uint64_t tiles_x;
    uint64_t tiles_y;
    uint64_t stride;
    uint64_t size;
    uint32_t tile_bytes;

    if (width == 0 || height == 0 || !stride_out || !size_out ||
        (format != MYGPU_TEXTURE_ARGB8888_TILED_4X4 &&
         format != MYGPU_TEXTURE_INDEX8_TILED_4X4)) {
        errno = EINVAL;
        return -1;
    }
    tile_bytes = format == MYGPU_TEXTURE_INDEX8_TILED_4X4 ?
        MYGPU_TEXTURE_INDEX_TILE_BYTES : MYGPU_TEXTURE_ARGB_TILE_BYTES;

    tiles_x = ((uint64_t)width + MYGPU_TEXTURE_TILE_WIDTH - 1u) /
              MYGPU_TEXTURE_TILE_WIDTH;
    tiles_y = ((uint64_t)height + MYGPU_TEXTURE_TILE_HEIGHT - 1u) /
              MYGPU_TEXTURE_TILE_HEIGHT;
    stride = tiles_x * tile_bytes;
    size = stride * tiles_y;
    if (stride > UINT32_MAX || size > SIZE_MAX ||
        size > MYGPU_TEXTURE_BUFFER_CAPACITY) {
        errno = EFBIG;
        return -1;
    }

    *stride_out = (uint32_t)stride;
    *size_out = (size_t)size;
    return 0;
}

static void pack_texture_tiled_4x4(uint8_t *dst,
                                   const uint32_t *src,
                                   uint32_t width, uint32_t height,
                                   uint32_t tile_row_stride)
{
    memset(dst, 0, (size_t)tile_row_stride *
                   ((height + MYGPU_TEXTURE_TILE_HEIGHT - 1u) /
                    MYGPU_TEXTURE_TILE_HEIGHT));

    for (uint32_t y = 0; y < height; ++y) {
        for (uint32_t x = 0; x < width; ++x) {
            size_t offset =
                (size_t)(y / MYGPU_TEXTURE_TILE_HEIGHT) * tile_row_stride +
                (size_t)(x / MYGPU_TEXTURE_TILE_WIDTH) *
                    MYGPU_TEXTURE_ARGB_TILE_BYTES +
                (size_t)(y % MYGPU_TEXTURE_TILE_HEIGHT) *
                    MYGPU_TEXTURE_TILE_WIDTH * sizeof(uint32_t) +
                (size_t)(x % MYGPU_TEXTURE_TILE_WIDTH) * sizeof(uint32_t);

            put_u32_le(dst + offset, src[(size_t)y * width + x]);
        }
    }
}

static void pack_texture_index8_tiled_4x4(
    uint8_t *dst, const uint8_t *src, uint32_t width, uint32_t height,
    uint32_t tile_row_stride)
{
    memset(dst, 0, (size_t)tile_row_stride *
                   ((height + MYGPU_TEXTURE_TILE_HEIGHT - 1u) /
                    MYGPU_TEXTURE_TILE_HEIGHT));

    for (uint32_t y = 0; y < height; ++y) {
        for (uint32_t x = 0; x < width; ++x) {
            size_t offset =
                (size_t)(y / MYGPU_TEXTURE_TILE_HEIGHT) * tile_row_stride +
                (size_t)(x / MYGPU_TEXTURE_TILE_WIDTH) *
                    MYGPU_TEXTURE_INDEX_TILE_BYTES +
                (size_t)(y % MYGPU_TEXTURE_TILE_HEIGHT) *
                    MYGPU_TEXTURE_TILE_WIDTH +
                (size_t)(x % MYGPU_TEXTURE_TILE_WIDTH);

            dst[offset] = src[(size_t)y * width + x];
        }
    }
}

static void pack_texture_palette(uint8_t *dst, const uint32_t *palette)
{
    for (uint32_t index = 0; index < 256u; ++index) {
        put_u32_le(dst + (size_t)index * sizeof(uint32_t), palette[index]);
    }
}

struct texture_mip_chain_layout {
    uint32_t level_count;
    uint32_t storage_level_count;
    uint32_t base_stride;
    size_t total_size;
    bool smallest_first;
    uint32_t widths[MYGPU_TEXTURE_MAX_MIP_LEVELS];
    uint32_t heights[MYGPU_TEXTURE_MAX_MIP_LEVELS];
    uint32_t strides[MYGPU_TEXTURE_MAX_MIP_LEVELS];
    size_t offsets[MYGPU_TEXTURE_MAX_MIP_LEVELS];
    size_t sizes[MYGPU_TEXTURE_MAX_MIP_LEVELS];
};

static int texture_mip_chain_layout(uint32_t width, uint32_t height,
                                    uint32_t requested_level_count,
                                    uint32_t format,
                                    bool smallest_first,
                                    struct texture_mip_chain_layout *layout)
{
    uint32_t level = 0;
    size_t total = 0;

    if (!layout || width == 0 || height == 0 || requested_level_count == 0 ||
        requested_level_count > MYGPU_TEXTURE_MAX_MIP_LEVELS) {
        errno = EINVAL;
        return -1;
    }
    memset(layout, 0, sizeof(*layout));

    for (;;) {
        uint32_t stride;
        size_t size;

        if (level >= MYGPU_TEXTURE_MAX_MIP_LEVELS ||
            texture_tiled_4x4_layout(width, height, format,
                                     &stride, &size) != 0 ||
            size > (size_t)MYGPU_TEXTURE_BUFFER_CAPACITY - total) {
            errno = EFBIG;
            return -1;
        }
        layout->widths[level] = width;
        layout->heights[level] = height;
        layout->strides[level] = stride;
        layout->sizes[level] = size;
        total += size;
        level++;

        if ((!smallest_first && level == requested_level_count) ||
            (width == 1 && height == 1)) {
            break;
        }
        width = width > 1 ? width / 2u : 1u;
        height = height > 1 ? height / 2u : 1u;
    }

    layout->storage_level_count = level;
    layout->level_count = requested_level_count < level ?
        requested_level_count : level;
    layout->smallest_first = smallest_first;
    total = 0;
    if (smallest_first) {
        for (uint32_t reverse = level; reverse > 0; --reverse) {
            uint32_t current = reverse - 1u;

            layout->offsets[current] = total;
            total += layout->sizes[current];
        }
    } else {
        for (uint32_t current = 0; current < level; ++current) {
            layout->offsets[current] = total;
            total += layout->sizes[current];
        }
    }
    layout->base_stride = layout->strides[0];
    layout->total_size = total;
    return 0;
}

static int build_next_texture_mip(const uint32_t *src,
                                  uint32_t src_width,
                                  uint32_t src_height,
                                  uint32_t **dst_out,
                                  uint32_t dst_width,
                                  uint32_t dst_height)
{
    uint32_t *dst;

    if (!src || !dst_out || src_width == 0 || src_height == 0 ||
        dst_width == 0 || dst_height == 0 ||
        (size_t)dst_width > SIZE_MAX / dst_height / sizeof(*dst)) {
        errno = EINVAL;
        return -1;
    }
    dst = malloc((size_t)dst_width * dst_height * sizeof(*dst));
    if (!dst) {
        errno = ENOMEM;
        return -1;
    }

    for (uint32_t y = 0; y < dst_height; ++y) {
        uint32_t y0 = (uint32_t)(((uint64_t)y * src_height) / dst_height);
        uint32_t y1 = (uint32_t)(((uint64_t)(y + 1u) * src_height) /
                                 dst_height);

        if (y1 <= y0) {
            y1 = y0 + 1u;
        }
        for (uint32_t x = 0; x < dst_width; ++x) {
            uint32_t x0 = (uint32_t)(((uint64_t)x * src_width) / dst_width);
            uint32_t x1 = (uint32_t)(((uint64_t)(x + 1u) * src_width) /
                                     dst_width);
            uint32_t sums[4] = {0};
            uint32_t count = 0;

            if (x1 <= x0) {
                x1 = x0 + 1u;
            }
            for (uint32_t sy = y0; sy < y1; ++sy) {
                for (uint32_t sx = x0; sx < x1; ++sx) {
                    uint32_t texel = src[(size_t)sy * src_width + sx];

                    sums[0] += (texel >> 24) & 0xffu;
                    sums[1] += (texel >> 16) & 0xffu;
                    sums[2] += (texel >> 8) & 0xffu;
                    sums[3] += texel & 0xffu;
                    count++;
                }
            }
            dst[(size_t)y * dst_width + x] =
                (((sums[0] + count / 2u) / count) << 24) |
                (((sums[1] + count / 2u) / count) << 16) |
                (((sums[2] + count / 2u) / count) << 8) |
                ((sums[3] + count / 2u) / count);
        }
    }

    *dst_out = dst;
    return 0;
}

static int resize_texture_argb_nearest(const uint32_t *src,
                                       uint32_t src_width,
                                       uint32_t src_height,
                                       uint32_t **dst_out,
                                       uint32_t dst_width,
                                       uint32_t dst_height)
{
    uint32_t *dst;

    if (!src || !dst_out || !src_width || !src_height ||
        !dst_width || !dst_height ||
        (size_t)dst_width > SIZE_MAX / dst_height / sizeof(*dst)) {
        errno = EINVAL;
        return -1;
    }
    dst = malloc((size_t)dst_width * dst_height * sizeof(*dst));
    if (!dst) {
        return -1;
    }

    for (uint32_t y = 0; y < dst_height; ++y) {
        uint32_t src_y = (uint32_t)((((uint64_t)y * 2u + 1u) *
                                     src_height) /
                                    ((uint64_t)dst_height * 2u));

        if (src_y >= src_height) {
            src_y = src_height - 1u;
        }
        for (uint32_t x = 0; x < dst_width; ++x) {
            uint32_t src_x = (uint32_t)((((uint64_t)x * 2u + 1u) *
                                         src_width) /
                                        ((uint64_t)dst_width * 2u));

            if (src_x >= src_width) {
                src_x = src_width - 1u;
            }
            dst[(size_t)y * dst_width + x] =
                src[(size_t)src_y * src_width + src_x];
        }
    }

    *dst_out = dst;
    return 0;
}

static int resize_texture_index8_nearest(const uint8_t *src,
                                         uint32_t src_width,
                                         uint32_t src_height,
                                         uint8_t **dst_out,
                                         uint32_t dst_width,
                                         uint32_t dst_height)
{
    uint8_t *dst;

    if (!src || !dst_out || !src_width || !src_height ||
        !dst_width || !dst_height ||
        (size_t)dst_width > SIZE_MAX / dst_height) {
        errno = EINVAL;
        return -1;
    }
    dst = malloc((size_t)dst_width * dst_height);
    if (!dst) {
        return -1;
    }

    for (uint32_t y = 0; y < dst_height; ++y) {
        uint32_t src_y = (uint32_t)((((uint64_t)y * 2u + 1u) *
                                     src_height) /
                                    ((uint64_t)dst_height * 2u));

        if (src_y >= src_height) {
            src_y = src_height - 1u;
        }
        for (uint32_t x = 0; x < dst_width; ++x) {
            uint32_t src_x = (uint32_t)((((uint64_t)x * 2u + 1u) *
                                         src_width) /
                                        ((uint64_t)dst_width * 2u));

            if (src_x >= src_width) {
                src_x = src_width - 1u;
            }
            dst[(size_t)y * dst_width + x] =
                src[(size_t)src_y * src_width + src_x];
        }
    }

    *dst_out = dst;
    return 0;
}

static int pack_texture_mip_chain(
    uint8_t *dst, const uint32_t *base_pixels,
    const uint32_t *const *level_pixels,
    const uint8_t *base_indices,
    const uint8_t *const *level_indices,
    uint32_t format,
    const struct texture_mip_chain_layout *layout)
{
    const uint32_t *current = base_pixels;
    const uint8_t *current_indices = base_indices;
    uint32_t *owned = NULL;
    uint8_t *owned_indices = NULL;

    if (!dst || !layout || layout->level_count == 0 ||
        (format == MYGPU_TEXTURE_ARGB8888_TILED_4X4 && !base_pixels) ||
        (format == MYGPU_TEXTURE_INDEX8_TILED_4X4 && !base_indices) ||
        (format != MYGPU_TEXTURE_ARGB8888_TILED_4X4 &&
         format != MYGPU_TEXTURE_INDEX8_TILED_4X4)) {
        errno = EINVAL;
        return -1;
    }

    for (uint32_t level = 0; level < layout->level_count; ++level) {
        uint32_t *next = NULL;
        uint8_t *next_indices = NULL;

        const uint32_t *source = level_pixels && level_pixels[level] ?
            level_pixels[level] : current;
        const uint8_t *index_source = level_indices && level_indices[level] ?
            level_indices[level] : current_indices;

        if ((format == MYGPU_TEXTURE_ARGB8888_TILED_4X4 && !source) ||
            (format == MYGPU_TEXTURE_INDEX8_TILED_4X4 && !index_source)) {
            free(owned);
            free(owned_indices);
            errno = EINVAL;
            return -1;
        }
        if (format == MYGPU_TEXTURE_INDEX8_TILED_4X4) {
            pack_texture_index8_tiled_4x4(
                dst + layout->offsets[level], index_source,
                layout->widths[level], layout->heights[level],
                layout->strides[level]);
        } else {
            pack_texture_tiled_4x4(
                dst + layout->offsets[level], source,
                layout->widths[level], layout->heights[level],
                layout->strides[level]);
        }
        if (level + 1u == layout->level_count) {
            break;
        }
        if (format == MYGPU_TEXTURE_ARGB8888_TILED_4X4 &&
            (!level_pixels || !level_pixels[level + 1u])) {
            if (build_next_texture_mip(source, layout->widths[level],
                                       layout->heights[level], &next,
                                       layout->widths[level + 1u],
                                       layout->heights[level + 1u]) != 0) {
                free(owned);
                free(owned_indices);
                return -1;
            }
        } else if (format == MYGPU_TEXTURE_INDEX8_TILED_4X4 &&
                   (!level_indices || !level_indices[level + 1u])) {
            if (resize_texture_index8_nearest(
                    index_source, layout->widths[level],
                    layout->heights[level], &next_indices,
                    layout->widths[level + 1u],
                    layout->heights[level + 1u]) != 0) {
                free(owned);
                free(owned_indices);
                return -1;
            }
        }
        free(owned);
        free(owned_indices);
        owned = next;
        owned_indices = next_indices;
        current = level_pixels && level_pixels[level + 1u] ?
            level_pixels[level + 1u] : owned;
        current_indices = level_indices && level_indices[level + 1u] ?
            level_indices[level + 1u] : owned_indices;
    }

    free(owned);
    free(owned_indices);
    return 0;
}

static void put_u64_le(uint8_t *dst, uint64_t value)
{
    put_u32_le(dst + 0, (uint32_t)(value & 0xffffffffu));
    put_u32_le(dst + 4, (uint32_t)(value >> 32));
}

struct cmd_builder {
    uint8_t data[512];
    size_t used;
    uint32_t command_count;
};

struct upload_cache {
    bool primitive_valid;
    bool command_valid;
    bool texture_valid;
    char h2c_path[256];
    uint64_t primitive_hash;
    uint64_t command_hash;
    uint32_t primitive_count;
    uint32_t vertex_count;
    uint64_t texture_signature;
    size_t texture_bytes;
    uint32_t texture_count;
    size_t command_size;
};

static struct upload_cache command_upload_caches[MYGPU_SUBMISSION_SLOT_COUNT];

struct submission_addresses {
    uint64_t command;
    uint64_t vertex;
    uint64_t primitive;
    uint64_t texture_descriptor;
    uint64_t texture;
};

static int get_submission_addresses(unsigned slot,
                                    struct submission_addresses *out)
{
    static const struct submission_addresses addresses[] = {
        {
            .command = MYGPU_DEFAULT_COMMAND_BUFFER_ADDR,
            .vertex = MYGPU_DEFAULT_VERTEX_BUFFER_ADDR,
            .primitive = MYGPU_DEFAULT_PRIMITIVE_BUFFER_ADDR,
            .texture_descriptor = MYGPU_DEFAULT_TEXTURE_DESCRIPTOR_ADDR,
            .texture = MYGPU_DEFAULT_TEXTURE_BUFFER_ADDR,
        },
        {
            .command = MYGPU_COMMAND_BUFFER_ADDR_1,
            .vertex = MYGPU_VERTEX_BUFFER_ADDR_1,
            .primitive = MYGPU_PRIMITIVE_BUFFER_ADDR_1,
            .texture_descriptor = MYGPU_TEXTURE_DESCRIPTOR_ADDR_1,
            .texture = MYGPU_TEXTURE_BUFFER_ADDR_1,
        },
    };

    if (!out || slot >= MYGPU_SUBMISSION_SLOT_COUNT) {
        errno = EINVAL;
        return -1;
    }
    *out = addresses[slot];
    return 0;
}

static int cmd_reserve(struct cmd_builder *builder, uint32_t type,
                       uint32_t size_bytes, uint8_t **out)
{
    uint8_t *cmd;

    if (!builder || !out || size_bytes < 8u || (size_bytes & 15u) != 0u ||
        builder->used + size_bytes > sizeof(builder->data)) {
        errno = ENOSPC;
        return -1;
    }

    cmd = builder->data + builder->used;
    memset(cmd, 0, size_bytes);
    put_u32_le(cmd + 0, type);
    put_u32_le(cmd + 4, size_bytes);
    builder->used += size_bytes;
    builder->command_count++;
    *out = cmd;
    return 0;
}

static int build_stage1_command_buffer(uint8_t *out, size_t out_size,
                                       size_t *used_out,
                                       uint64_t framebuffer_addr,
                                       bool add_present_target,
                                       uint32_t clear_color,
                                       uint64_t vertex_addr,
                                       uint32_t vertex_count,
                                       uint64_t primitive_addr,
                                       uint32_t triangle_count,
                                       bool model_space,
                                       uint32_t draw_count,
                                       bool texture_enabled,
                                       uint64_t texture_descriptor_addr,
                                       uint32_t texture_count,
                                       uint32_t texture_generation)
{
    struct cmd_builder builder = {0};
    uint8_t *cmd;
    uint32_t index_count;

    if (!out || !used_out || out_size < sizeof(builder.data)) {
        errno = EINVAL;
        return -1;
    }
    if (triangle_count > UINT32_MAX / 3u) {
        errno = EOVERFLOW;
        return -1;
    }
    index_count = triangle_count * 3u;

    builder.used = sizeof(struct mygpu_cmd_buffer_header);

    if (cmd_reserve(&builder, MYGPU_CMD_CLEAR_COLOR, 16, &cmd) != 0) {
        return -1;
    }
    put_u32_le(cmd + 8, clear_color);

    if (cmd_reserve(&builder, MYGPU_CMD_SET_FRAMEBUFFER, 32, &cmd) != 0) {
        return -1;
    }
    put_u64_le(cmd + 8, framebuffer_addr);
    put_u32_le(cmd + 16, MYGPU_DEFAULT_WIDTH);
    put_u32_le(cmd + 20, MYGPU_DEFAULT_HEIGHT);
    put_u32_le(cmd + 24, MYGPU_DEFAULT_WIDTH * 4u);

    if (add_present_target) {
        if (cmd_reserve(&builder, MYGPU_CMD_SET_PRESENT_TARGET, 32,
                        &cmd) != 0) {
            return -1;
        }
        put_u32_le(cmd + 16, MYGPU_DEFAULT_WIDTH);
        put_u32_le(cmd + 20, MYGPU_DEFAULT_HEIGHT);
        put_u32_le(cmd + 24, MYGPU_DEFAULT_WIDTH * 4u);
    }

    if (cmd_reserve(&builder, MYGPU_CMD_BIND_VERTEX_BUFFER, 32, &cmd) != 0) {
        return -1;
    }
    put_u64_le(cmd + 8, vertex_addr);
    put_u32_le(cmd + 16, model_space ?
               sizeof(struct mygpu_model_vertex) :
               sizeof(struct mygpu_screen_vertex));
    put_u32_le(cmd + 20, vertex_count);
    put_u32_le(cmd + 24, model_space ? MYGPU_VERTEX_MODEL_XYZ_Q16_16 :
                                      MYGPU_VERTEX_SCREEN_XYZI32);

    if (cmd_reserve(&builder, MYGPU_CMD_BIND_INDEX_BUFFER, 32, &cmd) != 0) {
        return -1;
    }
    put_u64_le(cmd + 8, primitive_addr);
    put_u32_le(cmd + 16, model_space ? draw_count : index_count);
    put_u32_le(cmd + 20, model_space ? MYGPU_INDEX_DRAW_ARRAYS_V1 :
                                      MYGPU_INDEX_TRI16_COLOR32);

    if (texture_enabled) {
        if (cmd_reserve(&builder, MYGPU_CMD_BIND_TEXTURE_TABLE, 32,
                        &cmd) != 0) {
            return -1;
        }
        put_u64_le(cmd + 8, texture_descriptor_addr);
        put_u32_le(cmd + 16, texture_count);
        put_u32_le(cmd + 20, MYGPU_TEXTURE_DESCRIPTOR_BYTES);
        put_u32_le(cmd + 24, texture_generation);
        put_u32_le(cmd + 28, MYGPU_TEXTURE_DESCRIPTOR_V1);
    }

    if (cmd_reserve(&builder, MYGPU_CMD_DRAW_INDEXED, 32, &cmd) != 0) {
        return -1;
    }
    put_u32_le(cmd + 8, 0);
    put_u32_le(cmd + 12, index_count);
    put_s32_le(cmd + 16, 0);

    if (cmd_reserve(&builder, MYGPU_CMD_END, 16, &cmd) != 0) {
        return -1;
    }

    put_u32_le(builder.data + 0, MYGPU_CMD_MAGIC);
    put_u32_le(builder.data + 4, MYGPU_CMD_ABI_VERSION);
    put_u32_le(builder.data + 8, (uint32_t)builder.used);
    put_u32_le(builder.data + 12, builder.command_count);

    memcpy(out, builder.data, builder.used);
    *used_out = builder.used;
    return 0;
}

static uint32_t get_u32_le(const uint8_t *src)
{
    return (uint32_t)src[0] |
        ((uint32_t)src[1] << 8) |
        ((uint32_t)src[2] << 16) |
        ((uint32_t)src[3] << 24);
}

static uint64_t get_u64_le(const uint8_t *src)
{
    return (uint64_t)get_u32_le(src) |
        ((uint64_t)get_u32_le(src + 4) << 32);
}

static uint64_t monotonic_ns(void)
{
    struct timespec ts;

    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static uint64_t raster_clock_hz_for_version(uint32_t version)
{
    if (version >= MYGPU_FURY_CLOCK_RASTER_VERSION) {
        return MYGPU_FURY_RASTER_CLOCK_HZ;
    }
    if (version >= MYGPU_SPLIT_CLOCK_RASTER_VERSION) {
        return MYGPU_SPLIT_RASTER_CLOCK_HZ;
    }
    return MYGPU_LEGACY_RASTER_CLOCK_HZ;
}

static bool raster_uses_fury_texture_layout(uint32_t version)
{
    return (version >> 16) == 0x000fu &&
        (version & 0xffffu) >= MYGPU_RASTER_FURY_TEXTURE_LAYOUT_REVISION;
}

static bool raster_uses_fury_geometry_only(uint32_t version)
{
    return (version >> 16) == 0x000fu &&
        (version & 0xffffu) >= MYGPU_RASTER_FURY_GEOMETRY_ONLY_REVISION;
}

static uint64_t raster_cycles_to_ns(uint64_t cycles, uint64_t clock_hz)
{
    return (cycles * 1000000000ull + (clock_hz / 2ull)) / clock_hz;
}

static bool xdma_should_log(const struct mygpu_xdma *xdma, bool log_once,
                            bool logged)
{
    return xdma && !xdma->quiet && (!log_once || !logged);
}

static void sleep_1ms(void)
{
    struct timespec ts = {
        .tv_sec = 0,
        .tv_nsec = 1000000L,
    };

    while (nanosleep(&ts, &ts) != 0 && errno == EINTR) {
    }
}

static ssize_t full_pread(int fd, void *buf, size_t size, uint64_t offset)
{
    uint8_t *p = buf;
    size_t done = 0;

    while (done < size) {
        ssize_t n = pread(fd, p + done, size - done, (off_t)(offset + done));
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        if (n == 0) {
            errno = EIO;
            return -1;
        }
        done += (size_t)n;
    }

    return (ssize_t)done;
}

static ssize_t full_pwrite(int fd, const void *buf, size_t size,
                           uint64_t offset)
{
    const uint8_t *p = buf;
    size_t done = 0;

    while (done < size) {
        ssize_t n = pwrite(fd, p + done, size - done, (off_t)(offset + done));
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        if (n == 0) {
            errno = EIO;
            return -1;
        }
        done += (size_t)n;
    }

    return (ssize_t)done;
}

int mygpu_xdma_read_frame_timed(const struct mygpu_xdma *xdma,
                                uint64_t axi_addr, void *dst, size_t bytes,
                                bool log_once,
                                struct mygpu_xdma_read_stats *stats)
{
    char path_buf[256];
    const char *path;
    uint64_t total_start_ns;
    uint64_t open_start_ns;
    uint64_t transfer_start_ns;
    uint64_t close_start_ns;
    struct mygpu_xdma_read_stats local_stats = {0};
    static bool logged;
    int fd;

    if (stats) {
        memset(stats, 0, sizeof(*stats));
    }

    if (!xdma || !dst || bytes == 0) {
        errno = EINVAL;
        return -1;
    }

    if (get_c2h_path(xdma, path_buf, sizeof(path_buf), &path) != 0) {
        return -1;
    }

    if (xdma_should_log(xdma, log_once, logged)) {
        printf("XDMA C2H read: path=%s axi=0x%llx bytes=%zu\n",
               path, (unsigned long long)axi_addr, bytes);
        fflush(stdout);
    }

    total_start_ns = monotonic_ns();
    open_start_ns = total_start_ns;
    fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        perror(path);
        return -1;
    }
    local_stats.open_ns = monotonic_ns() - open_start_ns;

    transfer_start_ns = monotonic_ns();
    if (full_pread(fd, dst, bytes, axi_addr) < 0) {
        perror("XDMA C2H read");
        close(fd);
        return -1;
    }
    local_stats.transfer_ns = monotonic_ns() - transfer_start_ns;

    close_start_ns = monotonic_ns();
    close(fd);
    local_stats.close_ns = monotonic_ns() - close_start_ns;
    local_stats.total_ns = monotonic_ns() - total_start_ns;
    local_stats.bytes = bytes;

    if (stats) {
        *stats = local_stats;
    }

    if (xdma_should_log(xdma, log_once, logged)) {
        printf("XDMA C2H read complete: total=%.3f ms transfer=%.3f ms\n",
               (double)local_stats.total_ns / 1000000.0,
               (double)local_stats.transfer_ns / 1000000.0);
        fflush(stdout);
        logged = true;
    }

    return 0;
}

int mygpu_xdma_read_frame(const struct mygpu_xdma *xdma, uint64_t axi_addr,
                          void *dst, size_t bytes, bool log_once)
{
    return mygpu_xdma_read_frame_timed(xdma, axi_addr, dst, bytes,
                                       log_once, NULL);
}

static int xdma_read_beat(const struct mygpu_xdma *xdma, uint64_t axi_addr,
                          uint8_t payload[16])
{
    char path_buf[256];
    const char *path;
    int fd;

    if (!xdma || !payload) {
        errno = EINVAL;
        return -1;
    }

    if (get_c2h_path(xdma, path_buf, sizeof(path_buf), &path) != 0) {
        return -1;
    }

    fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        perror(path);
        return -1;
    }

    if (full_pread(fd, payload, 16u, axi_addr) < 0) {
        perror("XDMA C2H read_beat");
        close(fd);
        return -1;
    }
    close(fd);

    return 0;
}

static int xdma_read_u32(const struct mygpu_xdma *xdma, uint64_t axi_addr,
                         uint32_t *out)
{
    uint8_t payload[16] = {0};

    if (!out) {
        errno = EINVAL;
        return -1;
    }

    if (xdma_read_beat(xdma, axi_addr, payload) != 0) {
        return -1;
    }

    *out = get_u32_le(payload);
    return 0;
}

int mygpu_xdma_read_raster_debug_counters(
    const struct mygpu_xdma *xdma, uint64_t control_addr,
    struct mygpu_raster_debug_counters *out)
{
    if (!out) {
        errno = EINVAL;
        return -1;
    }
    memset(out, 0, sizeof(*out));

    if (xdma_read_u32(xdma, control_addr + 0x90u, &out->version) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x100u,
                      &out->lane0_jobs) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x110u,
                      &out->lane1_jobs) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x120u,
                      &out->lane0_done) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x130u,
                      &out->lane1_done) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x140u,
                      &out->arb_lane0_grants) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x150u,
                      &out->arb_lane1_grants) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x160u,
                      &out->tile_list_overflows) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x170u,
                      &out->scheduler_max_outstanding) != 0) {
        return -1;
    }

    out->lane_count = 2;
    if (out->version >= MYGPU_RASTER_DEBUG_LANE4_VERSION) {
        out->lane_count = 4;
        if (xdma_read_u32(xdma, control_addr + 0x180u,
                          &out->lane2_jobs) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x190u,
                          &out->lane3_jobs) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x1a0u,
                          &out->lane2_done) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x1b0u,
                          &out->lane3_done) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x1c0u,
                          &out->arb_lane2_grants) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x1d0u,
                          &out->arb_lane3_grants) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x1e0u,
                          &out->lane_count) != 0) {
            return -1;
        }
    }

    if (out->version >= MYGPU_RASTER_PERF_COUNTERS_VERSION) {
        if (xdma_read_u32(xdma, control_addr + 0x200u,
                          &out->lane0_busy_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x210u,
                          &out->lane1_busy_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x220u,
                          &out->lane0_wait_tile_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x230u,
                          &out->lane1_wait_tile_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x240u,
                          &out->lane0_raster_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x250u,
                          &out->lane1_raster_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x260u,
                          &out->lane0_writer_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x270u,
                          &out->lane1_writer_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x280u,
                          &out->lane0_aw_stall_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x290u,
                          &out->lane1_aw_stall_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x2a0u,
                          &out->lane0_w_stall_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x2b0u,
                          &out->lane1_w_stall_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x2c0u,
                          &out->arb_wait_cycles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x2d0u,
                          &out->tiles_processed) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x2e0u,
                          &out->empty_tiles) != 0 ||
            xdma_read_u32(xdma, control_addr + 0x2f0u,
                          &out->nonempty_tiles) != 0) {
            return -1;
        }
    }

    if (out->version >= MYGPU_RASTER_STREAM_LANE_STATS_VERSION) {
        uint8_t lane_wait_beat[16] = {0};

        if (xdma_read_beat(xdma, control_addr + 0x3f0u,
                           lane_wait_beat) != 0) {
            return -1;
        }
        out->lane0_wait_writeback_cycles = get_u32_le(lane_wait_beat + 0);
        out->lane1_wait_writeback_cycles = get_u32_le(lane_wait_beat + 4);
    }

    if (out->version >= MYGPU_RASTER_STREAM_LANE4_STATS_VERSION) {
        uint8_t beat0[16] = {0};
        uint8_t beat1[16] = {0};
        uint8_t beat2[16] = {0};
        uint8_t beat3[16] = {0};
        uint8_t beat4[16] = {0};

        if (xdma_read_beat(xdma, control_addr + 0x480u, beat0) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x490u, beat1) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x4a0u, beat2) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x4b0u, beat3) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x4c0u, beat4) != 0) {
            return -1;
        }

        out->lane2_busy_cycles = get_u32_le(beat0 + 0);
        out->lane3_busy_cycles = get_u32_le(beat0 + 4);
        out->lane2_wait_tile_cycles = get_u32_le(beat0 + 8);
        out->lane3_wait_tile_cycles = get_u32_le(beat0 + 12);
        out->lane2_wait_writeback_cycles = get_u32_le(beat1 + 0);
        out->lane3_wait_writeback_cycles = get_u32_le(beat1 + 4);
        out->lane2_raster_cycles = get_u32_le(beat2 + 8);
        out->lane3_raster_cycles = get_u32_le(beat2 + 12);
        out->lane2_writer_cycles = get_u32_le(beat3 + 0);
        out->lane3_writer_cycles = get_u32_le(beat3 + 4);
        out->lane2_aw_stall_cycles = get_u32_le(beat3 + 8);
        out->lane3_aw_stall_cycles = get_u32_le(beat3 + 12);
        out->lane2_w_stall_cycles = get_u32_le(beat4 + 0);
        out->lane3_w_stall_cycles = get_u32_le(beat4 + 4);
    }

    if (out->version >= MYGPU_RASTER_TEXTURE_PERSISTENT_CACHE_VERSION) {
        uint8_t texture_beat[16] = {0};

        if (xdma_read_beat(xdma, control_addr + 0x4d0u,
                           texture_beat) != 0) {
            return -1;
        }
        out->texture_cache_hits = get_u32_le(texture_beat + 0);
        out->texture_cache_misses = get_u32_le(texture_beat + 4);
        out->texture_cache_fills = get_u32_le(texture_beat + 8);
        out->texture_cache_flushes = get_u32_le(texture_beat + 12);
    }

    if (out->version >= MYGPU_RASTER_TEXTURE_HIERARCHY_VERSION) {
        uint8_t texture_l2_beat[16] = {0};

        if (xdma_read_beat(xdma, control_addr + 0x4e0u,
                           texture_l2_beat) != 0) {
            return -1;
        }
        out->texture_l2_hits = get_u32_le(texture_l2_beat + 0);
        out->texture_l2_misses = get_u32_le(texture_l2_beat + 4);
        out->texture_l2_fills = get_u32_le(texture_l2_beat + 8);
        out->texture_l2_flushes = get_u32_le(texture_l2_beat + 12);
    }

    if (out->version >= MYGPU_RASTER_TEXTURE_NONBLOCKING_L2_VERSION) {
        uint8_t texture_l2_parallel_beat[16] = {0};

        if (xdma_read_beat(xdma, control_addr + 0x4f0u,
                           texture_l2_parallel_beat) != 0) {
            return -1;
        }
        out->texture_l2_mem_reads =
            get_u32_le(texture_l2_parallel_beat + 0);
        out->texture_l2_bank_stalls =
            get_u32_le(texture_l2_parallel_beat + 4);
        out->texture_l2_max_outstanding =
            get_u32_le(texture_l2_parallel_beat + 8);
        out->texture_l2_parallel_cycles =
            get_u32_le(texture_l2_parallel_beat + 12);
    }

    if (out->version >= MYGPU_RASTER_SHARED_SETUP_CACHE_VERSION) {
        uint8_t setup_cache_beat[16] = {0};

        if (xdma_read_beat(xdma, control_addr + 0x5c0u,
                           setup_cache_beat) != 0) {
            return -1;
        }
        out->setup_cache_hits = get_u32_le(setup_cache_beat + 0);
        out->setup_cache_misses = get_u32_le(setup_cache_beat + 4);
        out->setup_cache_fills = get_u32_le(setup_cache_beat + 8);
        out->setup_cache_coalesced =
            get_u32_le(setup_cache_beat + 12);
    }

    if (out->version >= MYGPU_RASTER_STALL_COUNTERS_VERSION) {
        uint8_t stall_beat0[16] = {0};
        uint8_t stall_beat1[16] = {0};

        if (xdma_read_beat(xdma, control_addr + 0x5d0u,
                           stall_beat0) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x5e0u,
                           stall_beat1) != 0) {
            return -1;
        }
        out->perspective_requests = get_u32_le(stall_beat0 + 0);
        out->perspective_req_stall_cycles =
            get_u32_le(stall_beat0 + 4);
        out->perspective_rsp_wait_cycles =
            get_u32_le(stall_beat0 + 8);
        out->texture_requests = get_u32_le(stall_beat0 + 12);
        out->texture_req_stall_cycles = get_u32_le(stall_beat1 + 0);
        out->texture_rsp_wait_cycles = get_u32_le(stall_beat1 + 4);
        out->setup_req_stall_cycles = get_u32_le(stall_beat1 + 8);
        out->setup_rsp_wait_cycles = get_u32_le(stall_beat1 + 12);
    }

    if (out->version >= MYGPU_RASTER_GEOMETRY_DIAGNOSTICS_VERSION) {
        uint8_t geometry_beat0[16] = {0};
        uint8_t geometry_beat1[16] = {0};

        if (xdma_read_beat(xdma, control_addr + 0x500u,
                           geometry_beat0) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x510u,
                           geometry_beat1) != 0) {
            return -1;
        }
        out->clip_coord_saturations = get_u32_le(geometry_beat0 + 0);
        out->uv_saturations = get_u32_le(geometry_beat0 + 4);
        out->clip_distance_overflows = get_u32_le(geometry_beat0 + 8);
        out->clip_attribute_overflows = get_u32_le(geometry_beat0 + 12);
        out->clip_intersections = get_u32_le(geometry_beat1 + 0);
        out->clipped_primitives = get_u32_le(geometry_beat1 + 4);
        out->varying_saturations = get_u32_le(geometry_beat1 + 8);
    }

    return 0;
}

static int xdma_read_raster_phase_counters(
    const struct mygpu_xdma *xdma, uint64_t control_addr,
    struct mygpu_raster_phase_counters *out)
{
    uint8_t beat0[16] = {0};
    uint8_t beat1[16] = {0};
    uint8_t beat2[16] = {0};
    uint8_t beat3[16] = {0};

    if (!out) {
        errno = EINVAL;
        return -1;
    }
    memset(out, 0, sizeof(*out));

    if (xdma_read_beat(xdma, control_addr + 0x300u, beat0) != 0 ||
        xdma_read_beat(xdma, control_addr + 0x310u, beat1) != 0 ||
        xdma_read_beat(xdma, control_addr + 0x320u, beat2) != 0 ||
        xdma_read_beat(xdma, control_addr + 0x330u, beat3) != 0) {
        return -1;
    }

    out->command_fetch_cycles = get_u32_le(beat0 + 0);
    out->vertex_fetch_cycles = get_u32_le(beat0 + 4);
    out->primitive_fetch_cycles = get_u32_le(beat0 + 8);
    out->input_fetch_cycles = get_u32_le(beat0 + 12);
    out->setup_cycles = get_u32_le(beat1 + 0);
    out->bin_cycles = get_u32_le(beat1 + 4);
    out->clear_cycles = get_u32_le(beat1 + 8);
    out->tile_fetch_cycles = get_u32_le(beat1 + 12);
    out->raster_cycles = get_u32_le(beat2 + 0);
    out->write_cycles = get_u32_le(beat2 + 4);
    out->axi_read_stall_cycles = get_u32_le(beat2 + 8);
    out->axi_write_stall_cycles = get_u32_le(beat2 + 12);
    out->renderer_mode = get_u32_le(beat3 + 0);

    return 0;
}

static int xdma_read_raster_stream_debug(
    const struct mygpu_xdma *xdma, uint64_t control_addr, uint32_t version,
    struct mygpu_raster_stream_debug *out)
{
    uint8_t beat0[16] = {0};
    uint8_t beat1[16] = {0};
    uint8_t beat2[16] = {0};
    uint8_t beat3[16] = {0};
    uint8_t beat4[16] = {0};
    uint8_t beat5[16] = {0};
    uint8_t beat6[16] = {0};
    uint8_t beat7[16] = {0};
    uint8_t beat8[16] = {0};
    uint8_t beat9[16] = {0};
    uint8_t beat10[16] = {0};
    uint8_t beat11[16] = {0};
    uint8_t beat12[16] = {0};
    uint8_t beat13[16] = {0};
    uint8_t beat14[16] = {0};
    uint8_t beat15[16] = {0};
    uint8_t beat16[16] = {0};
    uint8_t beat17[16] = {0};
    uint8_t beat18[16] = {0};
    uint8_t beat19[16] = {0};
    uint8_t beat20[16] = {0};
    uint8_t beat21[16] = {0};
    uint8_t beat22[16] = {0};
    uint8_t beat23[16] = {0};
    uint8_t beat24[16] = {0};
    uint8_t beat25[16] = {0};
    uint8_t beat26[16] = {0};
    uint8_t beat27[16] = {0};
    uint8_t beat28[16] = {0};
    uint8_t beat29[16] = {0};
    uint8_t beat30[16] = {0};

    if (!out) {
        errno = EINVAL;
        return -1;
    }
    memset(out, 0, sizeof(*out));

    if (xdma_read_beat(xdma, control_addr + 0x340u, beat0) != 0 ||
        xdma_read_beat(xdma, control_addr + 0x350u, beat1) != 0 ||
        xdma_read_beat(xdma, control_addr + 0x360u, beat2) != 0) {
        return -1;
    }

    out->error_code = get_u32_le(beat0 + 0);
    out->error_state = get_u32_le(beat0 + 4);
    out->error_tri_index = get_u32_le(beat0 + 8);
    out->error_tile_index = get_u32_le(beat0 + 12);
    out->error_iter_tile_index = get_u32_le(beat1 + 0);
    out->error_list_pos = get_u32_le(beat1 + 4);
    out->error_tile_list_end = get_u32_le(beat1 + 8);
    out->error_tile_count = get_u32_le(beat1 + 12);
    out->error_tile_offset = get_u32_le(beat2 + 0);
    out->error_tile_cursor = get_u32_le(beat2 + 4);
    out->error_prefix_sum = get_u32_le(beat2 + 8);
    out->error_axi_resp = get_u32_le(beat2 + 12);

    if (version >= MYGPU_RASTER_STREAM_DEBUG_EXTRA_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x370u, beat3) != 0) {
            return -1;
        }

        out->error_list_word = get_u32_le(beat3 + 0);
        out->error_list_read_addr = get_u32_le(beat3 + 4);
        out->error_setup_read_addr = get_u32_le(beat3 + 8);
        out->error_triangle_count = get_u32_le(beat3 + 12);
    }

    if (version >= MYGPU_RASTER_STREAM_DEBUG_WRITES_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x380u, beat4) != 0) {
            return -1;
        }

        out->tile_list_write_count = get_u32_le(beat4 + 0);
        out->error_tile_list_write_count = get_u32_le(beat4 + 4);
        out->last_tile_list_write_addr = get_u32_le(beat4 + 8);
        out->last_tile_list_write_word = get_u32_le(beat4 + 12);
    }

    if (version >= MYGPU_RASTER_STREAM_DEBUG_TILE_STATS_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x390u, beat5) != 0) {
            return -1;
        }

        out->small_tile_count = get_u32_le(beat5 + 0);
        out->small_tile_entries = get_u32_le(beat5 + 4);
        out->ddr_tile_flush_count = get_u32_le(beat5 + 8);
        out->ddr_tile_fetch_count = get_u32_le(beat5 + 12);
    }

    if (version >= MYGPU_RASTER_STREAM_DEBUG_TILE_HIST_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x3a0u, beat6) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x3b0u, beat7) != 0) {
            return -1;
        }

        out->tile_hist_le4 = get_u32_le(beat6 + 0);
        out->tile_hist_5_8 = get_u32_le(beat6 + 4);
        out->tile_hist_9_16 = get_u32_le(beat6 + 8);
        out->tile_hist_17_32 = get_u32_le(beat6 + 12);
        out->tile_hist_gt32 = get_u32_le(beat7 + 0);
        out->nonempty_tile_count = get_u32_le(beat7 + 4);
        out->tile_entry_total = get_u32_le(beat7 + 8);
    }

    if (version >= MYGPU_RASTER_STREAM_TILE_PAGE_LIST_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x3c0u, beat8) != 0) {
            return -1;
        }

        out->page_write_count = get_u32_le(beat8 + 0);
        out->page_alloc_count = get_u32_le(beat8 + 4);
        out->page_full_count = get_u32_le(beat8 + 8);
        out->page_partial_count = get_u32_le(beat8 + 12);
    }

    if (version >= MYGPU_RASTER_STREAM_LANE_STATS_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x3d0u, beat9) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x3e0u, beat10) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x3f0u, beat11) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x400u, beat12) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x410u, beat13) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x420u, beat14) != 0) {
            return -1;
        }

        out->lane0_tiles = get_u32_le(beat9 + 0);
        out->lane1_tiles = get_u32_le(beat9 + 4);
        out->lane0_done = get_u32_le(beat9 + 8);
        out->lane1_done = get_u32_le(beat9 + 12);
        out->lane0_busy_cycles = get_u32_le(beat10 + 0);
        out->lane1_busy_cycles = get_u32_le(beat10 + 4);
        out->lane0_wait_tile_fetch_cycles = get_u32_le(beat10 + 8);
        out->lane1_wait_tile_fetch_cycles = get_u32_le(beat10 + 12);
        out->lane0_wait_writeback_cycles = get_u32_le(beat11 + 0);
        out->lane1_wait_writeback_cycles = get_u32_le(beat11 + 4);
        out->rd_arb_lane0_grants = get_u32_le(beat11 + 8);
        out->rd_arb_lane1_grants = get_u32_le(beat11 + 12);
        out->wr_arb_lane0_grants = get_u32_le(beat12 + 0);
        out->wr_arb_lane1_grants = get_u32_le(beat12 + 4);
        out->lane0_raster_cycles = get_u32_le(beat12 + 8);
        out->lane1_raster_cycles = get_u32_le(beat12 + 12);
        out->lane0_writer_cycles = get_u32_le(beat13 + 0);
        out->lane1_writer_cycles = get_u32_le(beat13 + 4);
        out->lane0_aw_stall_cycles = get_u32_le(beat13 + 8);
        out->lane1_aw_stall_cycles = get_u32_le(beat13 + 12);
        out->lane0_w_stall_cycles = get_u32_le(beat14 + 0);
        out->lane1_w_stall_cycles = get_u32_le(beat14 + 4);
        out->arb_wait_cycles = get_u32_le(beat14 + 8);
        out->scheduler_max_outstanding = get_u32_le(beat14 + 12);
    }

    if (version >= MYGPU_RASTER_STREAM_EMPTY_TILE_SKIP_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x430u, beat15) != 0) {
            return -1;
        }

        out->lane0_skipped_write_tiles = get_u32_le(beat15 + 0);
        out->lane1_skipped_write_tiles = get_u32_le(beat15 + 4);
        out->fb_clear_bursts = get_u32_le(beat15 + 8);
        out->fb_clear_beats = get_u32_le(beat15 + 12);
    }

    if (version >= MYGPU_RASTER_STREAM_FRONTEND_PREFETCH_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x440u, beat16) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x450u, beat17) != 0) {
            return -1;
        }

        out->frontend_prefetch_requests = get_u32_le(beat16 + 0);
        out->frontend_prefetch_hits = get_u32_le(beat16 + 4);
        out->frontend_prefetch_misses = get_u32_le(beat16 + 8);
        out->frontend_prefetch_completions = get_u32_le(beat16 + 12);
        out->frontend_prefetch_busy_cycles = get_u32_le(beat17 + 0);
        out->frontend_prefetch_wait_cycles = get_u32_le(beat17 + 4);
        out->frontend_prefetch_ar_stall_cycles = get_u32_le(beat17 + 8);
        out->frontend_prefetch_r_stall_cycles = get_u32_le(beat17 + 12);
    }

    if (version >= MYGPU_RASTER_STREAM_VERTEX_CACHE_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x460u, beat18) != 0) {
            return -1;
        }

        out->frontend_vertex_cache_hits = get_u32_le(beat18 + 0);
        out->frontend_vertex_cache_misses = get_u32_le(beat18 + 4);
    }

    if (version >= MYGPU_RASTER_STREAM_LANE4_STATS_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x470u, beat19) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x480u, beat20) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x490u, beat21) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x4a0u, beat22) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x4b0u, beat23) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x4c0u, beat24) != 0) {
            return -1;
        }

        out->lane2_tiles = get_u32_le(beat19 + 0);
        out->lane3_tiles = get_u32_le(beat19 + 4);
        out->lane2_done = get_u32_le(beat19 + 8);
        out->lane3_done = get_u32_le(beat19 + 12);
        out->lane2_busy_cycles = get_u32_le(beat20 + 0);
        out->lane3_busy_cycles = get_u32_le(beat20 + 4);
        out->lane2_wait_tile_fetch_cycles = get_u32_le(beat20 + 8);
        out->lane3_wait_tile_fetch_cycles = get_u32_le(beat20 + 12);
        out->lane2_wait_writeback_cycles = get_u32_le(beat21 + 0);
        out->lane3_wait_writeback_cycles = get_u32_le(beat21 + 4);
        out->rd_arb_lane2_grants = get_u32_le(beat21 + 8);
        out->rd_arb_lane3_grants = get_u32_le(beat21 + 12);
        out->wr_arb_lane2_grants = get_u32_le(beat22 + 0);
        out->wr_arb_lane3_grants = get_u32_le(beat22 + 4);
        out->lane2_raster_cycles = get_u32_le(beat22 + 8);
        out->lane3_raster_cycles = get_u32_le(beat22 + 12);
        out->lane2_writer_cycles = get_u32_le(beat23 + 0);
        out->lane3_writer_cycles = get_u32_le(beat23 + 4);
        out->lane2_aw_stall_cycles = get_u32_le(beat23 + 8);
        out->lane3_aw_stall_cycles = get_u32_le(beat23 + 12);
        out->lane2_w_stall_cycles = get_u32_le(beat24 + 0);
        out->lane3_w_stall_cycles = get_u32_le(beat24 + 4);
        out->lane2_skipped_write_tiles = get_u32_le(beat24 + 8);
        out->lane3_skipped_write_tiles = get_u32_le(beat24 + 12);
    }

    if (version >= MYGPU_RASTER_TILE_PREFETCH_STATS_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x5f0u, beat25) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x600u, beat26) != 0) {
            return -1;
        }

        out->tile_prefetch_current_hits = get_u32_le(beat25 + 0);
        out->tile_prefetch_next_hits = get_u32_le(beat25 + 4);
        out->tile_prefetch_requests = get_u32_le(beat25 + 8);
        out->tile_prefetch_completions = get_u32_le(beat25 + 12);
        out->tile_prefetch_wait_cycles = get_u32_le(beat26 + 0);
    }

    if (version >= MYGPU_RASTER_GEOMETRY_PERF_VERSION) {
        if (xdma_read_beat(xdma, control_addr + 0x610u, beat27) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x620u, beat28) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x630u, beat29) != 0 ||
            xdma_read_beat(xdma, control_addr + 0x640u, beat30) != 0) {
            return -1;
        }

        out->geometry_total_cycles = get_u32_le(beat27 + 0);
        out->geometry_vertex_read_cycles = get_u32_le(beat27 + 4);
        out->geometry_transform_cycles = get_u32_le(beat27 + 8);
        out->geometry_vertex_write_cycles = get_u32_le(beat27 + 12);
        out->geometry_primitive_read_cycles = get_u32_le(beat28 + 0);
        out->geometry_clip_cycles = get_u32_le(beat28 + 4);
        out->geometry_primitive_write_cycles = get_u32_le(beat28 + 8);
        out->geometry_axi_read_wait_cycles = get_u32_le(beat28 + 12);
        out->geometry_axi_write_wait_cycles = get_u32_le(beat29 + 0);
        out->geometry_vertex_cache_hits = get_u32_le(beat29 + 4);
        out->geometry_vertex_cache_misses = get_u32_le(beat29 + 8);
        out->geometry_axi_read_bursts = get_u32_le(beat29 + 12);
        out->geometry_axi_write_bursts = get_u32_le(beat30 + 0);
    }

    return 0;
}

static int xdma_read_render_status(const struct mygpu_xdma *xdma,
                                   uint64_t control_addr,
                                   bool use_combined_status,
                                   uint32_t *status,
                                   uint32_t *seq,
                                   uint64_t *hw_cycles)
{
    uint8_t payload[16] = {0};

    if (!status || !seq || !hw_cycles) {
        errno = EINVAL;
        return -1;
    }

    *hw_cycles = 0;
    if (use_combined_status) {
        if (xdma_read_beat(xdma, control_addr + 0x60u, payload) != 0) {
            return -1;
        }
        *status = get_u32_le(payload + 0);
        *seq = get_u32_le(payload + 4);
        *hw_cycles = get_u64_le(payload + 8);
        return 0;
    }

    if (xdma_read_u32(xdma, control_addr + 0x60u, status) != 0 ||
        xdma_read_u32(xdma, control_addr + 0x70u, seq) != 0) {
        return -1;
    }
    return 0;
}

static int xdma_write_u32(const struct mygpu_xdma *xdma, uint64_t axi_addr,
                          uint32_t value)
{
    char path_buf[256];
    const char *path;
    uint8_t payload[16] = {0};
    int fd;

    if (!xdma) {
        errno = EINVAL;
        return -1;
    }

    if (get_h2c_path(xdma, path_buf, sizeof(path_buf), &path) != 0) {
        return -1;
    }

    put_u32_le(payload, value);
    fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        perror(path);
        return -1;
    }

    if (full_pwrite(fd, payload, sizeof(payload), axi_addr) < 0) {
        perror("XDMA H2C write_u32");
        close(fd);
        return -1;
    }
    close(fd);
    return 0;
}

static void log_rasterizer_debug(const struct mygpu_xdma *xdma,
                                 uint64_t control_addr)
{
    uint32_t mode = 0;
    uint32_t version = 0;
    uint32_t cmd_lo = 0;
    uint32_t cmd_hi = 0;
    uint32_t cmd_size = 0;
    uint32_t debug = 0;

    if (xdma_read_u32(xdma, control_addr + 0x90u, &version) != 0 ||
        xdma_read_u32(xdma, control_addr + 0xa0u, &mode) != 0 ||
        xdma_read_u32(xdma, control_addr + 0xc0u, &cmd_lo) != 0 ||
        xdma_read_u32(xdma, control_addr + 0xd0u, &cmd_hi) != 0 ||
        xdma_read_u32(xdma, control_addr + 0xe0u, &cmd_size) != 0 ||
        xdma_read_u32(xdma, control_addr + 0xf0u, &debug) != 0) {
        return;
    }

    fprintf(stderr,
            "Rasterizer debug: version=0x%08x mode=0x%08x "
            "cmd=0x%08x%08x size=%u "
            "debug=0x%08x state=%u indexed=%u command=%u "
            "arvalid=%u arready=%u rready=%u rvalid=%u\n",
            version, mode, cmd_hi, cmd_lo, cmd_size, debug,
            debug & 0x3fu, (debug >> 6) & 1u, (debug >> 7) & 1u,
            (debug >> 8) & 1u, (debug >> 9) & 1u,
            (debug >> 10) & 1u, (debug >> 11) & 1u);

    if (version >= MYGPU_RASTER_PHASE_COUNTERS_VERSION) {
        struct mygpu_raster_phase_counters phases;

        if (xdma_read_raster_phase_counters(xdma, control_addr,
                                            &phases) == 0) {
            fprintf(stderr,
                    "Rasterizer phases: renderer=%u cmd=%u vfetch=%u "
                    "pfetch=%u input=%u setup=%u bin=%u clear=%u "
                    "tile_fetch=%u raster=%u write=%u rd_stall=%u "
                    "wr_stall=%u\n",
                    phases.renderer_mode,
                    phases.command_fetch_cycles,
                    phases.vertex_fetch_cycles,
                    phases.primitive_fetch_cycles,
                    phases.input_fetch_cycles,
                    phases.setup_cycles,
                    phases.bin_cycles,
                    phases.clear_cycles,
                    phases.tile_fetch_cycles,
                    phases.raster_cycles,
                    phases.write_cycles,
                    phases.axi_read_stall_cycles,
                    phases.axi_write_stall_cycles);
        }
    }

    if (version >= MYGPU_RASTER_STREAM_DEBUG_VERSION) {
        struct mygpu_raster_stream_debug stream;

        if (xdma_read_raster_stream_debug(xdma, control_addr, version,
                                          &stream) == 0) {
            fprintf(stderr,
                    "Rasterizer stream error: code=%u state=%u tri=%u "
                    "tile=%u iter_tile=%u list=%u end=%u count=%u "
                    "offset=%u cursor=%u prefix=%u resp=0x%08x "
                    "axi_resp=%u rvalid=%u bvalid=%u writer_now=%u "
                    "writer_seen=%u\n",
                    stream.error_code,
                    stream.error_state,
                    stream.error_tri_index,
                    stream.error_tile_index,
                    stream.error_iter_tile_index,
                    stream.error_list_pos,
                    stream.error_tile_list_end,
                    stream.error_tile_count,
                    stream.error_tile_offset,
                    stream.error_tile_cursor,
                    stream.error_prefix_sum,
                    stream.error_axi_resp,
                    stream.error_axi_resp & 3u,
                    (stream.error_axi_resp >> 2) & 1u,
                    (stream.error_axi_resp >> 3) & 1u,
                    (stream.error_axi_resp >> 4) & 1u,
                    (stream.error_axi_resp >> 5) & 1u);

            if (version >= MYGPU_RASTER_STREAM_DEBUG_EXTRA_VERSION) {
                fprintf(stderr,
                        "Rasterizer stream extra: list_word=0x%08x "
                        "list_addr=0x%08x setup_addr=0x%08x "
                        "triangle_count=%u\n",
                        stream.error_list_word,
                        stream.error_list_read_addr,
                        stream.error_setup_read_addr,
                        stream.error_triangle_count);
            }

            if (version >= MYGPU_RASTER_STREAM_DEBUG_WRITES_VERSION) {
                fprintf(stderr,
                        "Rasterizer stream writes: write_count=%u "
                        "error_write_count=%u last_addr=0x%08x "
                        "last_word=0x%08x\n",
                        stream.tile_list_write_count,
                        stream.error_tile_list_write_count,
                        stream.last_tile_list_write_addr,
                        stream.last_tile_list_write_word);
            }

            if (version >= MYGPU_RASTER_STREAM_DEBUG_TILE_STATS_VERSION) {
                fprintf(stderr,
                        "Rasterizer stream tile stats: small_tiles=%u "
                        "small_entries=%u ddr_flushes=%u ddr_fetches=%u\n",
                        stream.small_tile_count,
                        stream.small_tile_entries,
                        stream.ddr_tile_flush_count,
                        stream.ddr_tile_fetch_count);
            }

            if (version >= MYGPU_RASTER_STREAM_DEBUG_TILE_HIST_VERSION) {
                fprintf(stderr,
                        "Rasterizer stream tile histogram: nonempty=%u "
                        "entries=%u le4=%u 5_8=%u 9_16=%u 17_32=%u "
                        "gt32=%u\n",
                        stream.nonempty_tile_count,
                        stream.tile_entry_total,
                        stream.tile_hist_le4,
                        stream.tile_hist_5_8,
                        stream.tile_hist_9_16,
                        stream.tile_hist_17_32,
                        stream.tile_hist_gt32);
            }

            if (version >= MYGPU_RASTER_STREAM_TILE_PAGE_LIST_VERSION) {
                fprintf(stderr,
                        "Rasterizer stream pages: writes=%u alloc=%u "
                        "full=%u partial=%u\n",
                        stream.page_write_count,
                        stream.page_alloc_count,
                        stream.page_full_count,
                        stream.page_partial_count);
            }

            if (version >= MYGPU_RASTER_STREAM_LANE_STATS_VERSION) {
                if (version >= MYGPU_RASTER_STREAM_LANE4_STATS_VERSION) {
                    fprintf(stderr,
                            "Rasterizer stream lanes: tiles=%u/%u/%u/%u "
                            "done=%u/%u/%u/%u busy=%u/%u/%u/%u "
                            "raster=%u/%u/%u/%u writer=%u/%u/%u/%u\n",
                            stream.lane0_tiles,
                            stream.lane1_tiles,
                            stream.lane2_tiles,
                            stream.lane3_tiles,
                            stream.lane0_done,
                            stream.lane1_done,
                            stream.lane2_done,
                            stream.lane3_done,
                            stream.lane0_busy_cycles,
                            stream.lane1_busy_cycles,
                            stream.lane2_busy_cycles,
                            stream.lane3_busy_cycles,
                            stream.lane0_raster_cycles,
                            stream.lane1_raster_cycles,
                            stream.lane2_raster_cycles,
                            stream.lane3_raster_cycles,
                            stream.lane0_writer_cycles,
                            stream.lane1_writer_cycles,
                            stream.lane2_writer_cycles,
                            stream.lane3_writer_cycles);
                    fprintf(stderr,
                            "Rasterizer stream waits: fetch=%u/%u/%u/%u "
                            "writeback=%u/%u/%u/%u aw=%u/%u/%u/%u "
                            "w=%u/%u/%u/%u\n",
                            stream.lane0_wait_tile_fetch_cycles,
                            stream.lane1_wait_tile_fetch_cycles,
                            stream.lane2_wait_tile_fetch_cycles,
                            stream.lane3_wait_tile_fetch_cycles,
                            stream.lane0_wait_writeback_cycles,
                            stream.lane1_wait_writeback_cycles,
                            stream.lane2_wait_writeback_cycles,
                            stream.lane3_wait_writeback_cycles,
                            stream.lane0_aw_stall_cycles,
                            stream.lane1_aw_stall_cycles,
                            stream.lane2_aw_stall_cycles,
                            stream.lane3_aw_stall_cycles,
                            stream.lane0_w_stall_cycles,
                            stream.lane1_w_stall_cycles,
                            stream.lane2_w_stall_cycles,
                            stream.lane3_w_stall_cycles);
                    fprintf(stderr,
                            "Rasterizer stream arbiters: rd=%u/%u/%u/%u "
                            "wr=%u/%u/%u/%u arb_wait=%u sched_max=%u\n",
                            stream.rd_arb_lane0_grants,
                            stream.rd_arb_lane1_grants,
                            stream.rd_arb_lane2_grants,
                            stream.rd_arb_lane3_grants,
                            stream.wr_arb_lane0_grants,
                            stream.wr_arb_lane1_grants,
                            stream.wr_arb_lane2_grants,
                            stream.wr_arb_lane3_grants,
                            stream.arb_wait_cycles,
                            stream.scheduler_max_outstanding);
                } else {
                    fprintf(stderr,
                            "Rasterizer stream lanes: lane0_tiles=%u "
                            "lane1_tiles=%u lane0_done=%u lane1_done=%u "
                            "lane0_busy=%u lane1_busy=%u lane0_raster=%u "
                            "lane1_raster=%u lane0_writer=%u "
                            "lane1_writer=%u\n",
                            stream.lane0_tiles,
                            stream.lane1_tiles,
                            stream.lane0_done,
                            stream.lane1_done,
                            stream.lane0_busy_cycles,
                            stream.lane1_busy_cycles,
                            stream.lane0_raster_cycles,
                            stream.lane1_raster_cycles,
                            stream.lane0_writer_cycles,
                            stream.lane1_writer_cycles);
                    fprintf(stderr,
                            "Rasterizer stream waits: lane0_fetch=%u "
                            "lane1_fetch=%u lane0_writeback=%u "
                            "lane1_writeback=%u lane0_aw=%u lane1_aw=%u "
                            "lane0_w=%u lane1_w=%u\n",
                            stream.lane0_wait_tile_fetch_cycles,
                            stream.lane1_wait_tile_fetch_cycles,
                            stream.lane0_wait_writeback_cycles,
                            stream.lane1_wait_writeback_cycles,
                            stream.lane0_aw_stall_cycles,
                            stream.lane1_aw_stall_cycles,
                            stream.lane0_w_stall_cycles,
                            stream.lane1_w_stall_cycles);
                    fprintf(stderr,
                            "Rasterizer stream arbiters: rd0=%u rd1=%u "
                            "wr0=%u wr1=%u arb_wait=%u sched_max=%u\n",
                            stream.rd_arb_lane0_grants,
                            stream.rd_arb_lane1_grants,
                            stream.wr_arb_lane0_grants,
                            stream.wr_arb_lane1_grants,
                            stream.arb_wait_cycles,
                            stream.scheduler_max_outstanding);
                }
            }

            if (version >= MYGPU_RASTER_STREAM_EMPTY_TILE_SKIP_VERSION) {
                if (version >= MYGPU_RASTER_STREAM_LANE4_STATS_VERSION) {
                    fprintf(stderr,
                            "Rasterizer stream write skip: lanes=%u/%u/%u/%u "
                            "fb_clear_bursts=%u fb_clear_beats=%u\n",
                            stream.lane0_skipped_write_tiles,
                            stream.lane1_skipped_write_tiles,
                            stream.lane2_skipped_write_tiles,
                            stream.lane3_skipped_write_tiles,
                            stream.fb_clear_bursts,
                            stream.fb_clear_beats);
                } else {
                    fprintf(stderr,
                            "Rasterizer stream write skip: lane0_skip=%u "
                            "lane1_skip=%u fb_clear_bursts=%u "
                            "fb_clear_beats=%u\n",
                            stream.lane0_skipped_write_tiles,
                            stream.lane1_skipped_write_tiles,
                            stream.fb_clear_bursts,
                            stream.fb_clear_beats);
                }
            }

            if (version >= MYGPU_RASTER_STREAM_FRONTEND_PREFETCH_VERSION) {
                fprintf(stderr,
                        "Rasterizer stream frontend: pf_req=%u pf_hit=%u "
                        "pf_miss=%u pf_done=%u pf_busy=%u pf_wait=%u "
                        "pf_ar_stall=%u pf_r_stall=%u\n",
                        stream.frontend_prefetch_requests,
                        stream.frontend_prefetch_hits,
                        stream.frontend_prefetch_misses,
                        stream.frontend_prefetch_completions,
                        stream.frontend_prefetch_busy_cycles,
                        stream.frontend_prefetch_wait_cycles,
                        stream.frontend_prefetch_ar_stall_cycles,
                        stream.frontend_prefetch_r_stall_cycles);
            }

            if (version >= MYGPU_RASTER_STREAM_VERTEX_CACHE_VERSION) {
                fprintf(stderr,
                        "Rasterizer stream vertex cache: hit=%u miss=%u\n",
                        stream.frontend_vertex_cache_hits,
                        stream.frontend_vertex_cache_misses);
            }
        }
    }
}

static void log_raster_fault_syndrome(uint32_t status)
{
    static const char *const source_names[] = {
        "none", "control", "command", "geometry", "raster", "present",
        "state"
    };
    uint32_t source = (status >> 27) & 0xfu;
    const char *source_name = source <
        sizeof(source_names) / sizeof(source_names[0]) ?
        source_names[source] : "unknown";

    if ((status & 0x80000000u) == 0) {
        fprintf(stderr,
                "Rasterizer fault has no hardware syndrome: status=0x%08x\n",
                status);
        return;
    }

    fprintf(stderr,
            "Rasterizer fault syndrome: source=%u(%s) code=%u unit_state=%u "
            "axi_resp=%u render_state=%u flags=0x%x\n",
            source, source_name,
            (status >> 22) & 0x1fu,
            (status >> 15) & 0x7fu,
            (status >> 13) & 0x3u,
            (status >> 7) & 0x3fu,
            (status >> 4) & 0x7u);
}

int mygpu_xdma_write_u8(const struct mygpu_xdma *xdma, uint64_t axi_addr,
                        uint8_t value, bool log_once)
{
    char path_buf[256];
    const char *path;
    uint8_t payload[16] = {0};
    static bool logged;
    int fd;

    if (!xdma) {
        errno = EINVAL;
        return -1;
    }

    if (get_h2c_path(xdma, path_buf, sizeof(path_buf), &path) != 0) {
        return -1;
    }

    payload[0] = value;
    if (xdma_should_log(xdma, log_once, logged)) {
        printf("XDMA H2C write_u8: path=%s axi=0x%llx value=%u\n",
               path, (unsigned long long)axi_addr, (unsigned)value);
        fflush(stdout);
    }

    fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        perror(path);
        return -1;
    }

    if (full_pwrite(fd, payload, sizeof(payload), axi_addr) < 0) {
        perror("XDMA H2C write_u8");
        close(fd);
        return -1;
    }
    close(fd);
    logged = true;
    return 0;
}

static int validate_scene_primitive(const struct mygpu_hw_scene *scene,
                                    uint32_t index)
{
    const struct mygpu_hw_primitive *prim;

    if (!scene || !scene->vertices || !scene->primitives ||
        index >= scene->triangle_count ||
        index >= scene->primitive_capacity ||
        scene->vertex_count > scene->vertex_capacity) {
        errno = EINVAL;
        return -1;
    }

    prim = &scene->primitives[index];
    if (prim->i0 >= scene->vertex_count ||
        prim->i1 >= scene->vertex_count ||
        prim->i2 >= scene->vertex_count ||
        validate_pipeline_state(
            (uint32_t)prim->pipeline_state_low |
            (prim->flags & 0xffff0000u)) != 0) {
        errno = EINVAL;
        return -1;
    }
    return 0;
}

static uint64_t hash_bytes(uint64_t hash, const void *data, size_t size)
{
    const uint8_t *bytes = data;

    for (size_t i = 0; i < size; ++i) {
        hash ^= bytes[i];
        hash *= MYGPU_FNV1A64_PRIME;
    }
    return hash;
}

static void pack_stage1_vertex(uint8_t *dst,
                               const struct mygpu_hw_vertex *vertex,
                               unsigned render_scale)
{
    memset(dst, 0, sizeof(struct mygpu_screen_vertex));
    put_u16_le(dst + 0, (uint16_t)(vertex->x / (int)render_scale));
    put_u16_le(dst + 2, (uint16_t)(vertex->y / (int)render_scale));
    put_s32_le(dst + 4, vertex->z);
    put_u16_le(dst + 8, vertex->u);
    put_u16_le(dst + 10, vertex->v);
}

static void pack_stage1_primitive(uint8_t *dst,
                                  const struct mygpu_hw_primitive *prim,
                                  bool texture_enabled)
{
    uint32_t flags = prim->flags & 0xffff0000u;

    if (texture_enabled) {
        flags |= prim->flags & (MYGPU_PRIMITIVE_FLAG_TEXTURE0 |
                                MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK);
    }

    memset(dst, 0, sizeof(struct mygpu_indexed_primitive));
    put_u16_le(dst + 0, prim->i0);
    put_u16_le(dst + 2, prim->i1);
    put_u16_le(dst + 4, prim->i2);
    put_u16_le(dst + 6, prim->pipeline_state_low);
    put_u32_le(dst + 8, prim->color);
    put_u32_le(dst + 12, flags);
}

static void pack_model_vertex(uint8_t *dst,
                              const struct mygpu_hw_model_vertex *vertex)
{
    memset(dst, 0, sizeof(struct mygpu_model_vertex));
    put_s32_le(dst + 0, vertex->x_q16_16);
    put_s32_le(dst + 4, vertex->y_q16_16);
    put_s32_le(dst + 8, vertex->z_q16_16);
    put_s32_le(dst + 12, vertex->u_q17_15);
    put_s32_le(dst + 16, vertex->v_q17_15);
    put_u32_le(dst + 20, vertex->color);
    put_u32_le(dst + 24, vertex->flags);
}

static void pack_draw_arrays(uint8_t *dst,
                             const struct mygpu_hw_draw *draw,
                             unsigned render_scale)
{
    memset(dst, 0, sizeof(struct mygpu_draw_arrays));
    put_u32_le(dst + 0, draw->first_vertex);
    put_u32_le(dst + 4, draw->vertex_count);
    put_u32_le(dst + 8, draw->topology);
    put_u32_le(dst + 12, draw->pipeline_state);
    for (unsigned i = 0; i < 16u; ++i) {
        put_s32_le(dst + 16u + i * 4u, draw->mvp_q16_16[i]);
    }
    put_s32_le(dst + 80, draw->viewport_x / (int32_t)render_scale);
    put_s32_le(dst + 84, draw->viewport_y / (int32_t)render_scale);
    put_s32_le(dst + 88, draw->viewport_width / (int32_t)render_scale);
    put_s32_le(dst + 92, draw->viewport_height / (int32_t)render_scale);
    put_s32_le(dst + 96, draw->depth_range_near_q16_16);
    put_s32_le(dst + 100, draw->depth_range_far_q16_16);
}

static int validate_model_scene(const struct mygpu_hw_scene *scene)
{
    uint64_t triangle_count = 0;
    uint64_t output_vertex_count = 0;

    if (!scene->model_vertices || !scene->draws || !scene->vertex_count ||
        !scene->draw_count ||
        scene->vertex_count > scene->model_vertex_capacity ||
        scene->draw_count > scene->draw_capacity) {
        errno = EINVAL;
        return -1;
    }

    for (uint32_t i = 0; i < scene->vertex_count; ++i) {
        uint32_t flags = scene->model_vertices[i].flags;
        uint32_t descriptor =
            (flags & MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK) >>
            MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;

        if (flags & ~(MYGPU_PRIMITIVE_FLAG_TEXTURE0 |
                      MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK) ||
            ((flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) &&
             (!scene->texture_enabled ||
              descriptor >= scene->texture_resource_count))) {
            errno = EINVAL;
            return -1;
        }
    }

    for (uint32_t i = 0; i < scene->draw_count; ++i) {
        const struct mygpu_hw_draw *draw = &scene->draws[i];
        uint32_t count;

        if (draw->first_vertex > scene->vertex_count ||
            draw->vertex_count > scene->vertex_count - draw->first_vertex ||
            draw->viewport_width <= 0 || draw->viewport_height <= 0 ||
            draw->depth_range_near_q16_16 < 0 ||
            draw->depth_range_near_q16_16 > 65536 ||
            draw->depth_range_far_q16_16 < 0 ||
            draw->depth_range_far_q16_16 > 65536 ||
            validate_pipeline_state(draw->pipeline_state) != 0) {
            errno = EINVAL;
            return -1;
        }
        switch (draw->topology) {
        case MYGPU_DRAW_TRIANGLES:
            count = draw->vertex_count / 3u;
            break;
        case MYGPU_DRAW_QUADS:
            count = (draw->vertex_count / 4u) * 2u;
            break;
        case MYGPU_DRAW_TRIANGLE_STRIP:
        case MYGPU_DRAW_TRIANGLE_FAN:
        case MYGPU_DRAW_POLYGON:
            count = draw->vertex_count >= 3u ?
                draw->vertex_count - 2u : 0u;
            break;
        default:
            errno = EINVAL;
            return -1;
        }
        triangle_count += count;
        output_vertex_count += draw->vertex_count;
        if (triangle_count > UINT32_MAX / 3u ||
            output_vertex_count > 65536u) {
            errno = EOVERFLOW;
            return -1;
        }
    }

    if ((uint32_t)triangle_count != scene->triangle_count) {
        errno = EINVAL;
        return -1;
    }
    return 0;
}

static void reset_upload_cache_if_path_changed(struct upload_cache *cache,
                                               const char *path)
{
    if (strncmp(cache->h2c_path, path, sizeof(cache->h2c_path)) == 0) {
        return;
    }

    memset(cache, 0, sizeof(*cache));
    snprintf(cache->h2c_path, sizeof(cache->h2c_path), "%s", path);
}

#if 0
static int mygpu_xdma_upload_command_scene(const struct mygpu_xdma *xdma,
                                           uint64_t framebuffer_addr,
                                           const struct mygpu_hw_scene *scene,
                                           bool log_once,
                                           uint64_t *cmd_addr_out,
                                           uint32_t *cmd_size_out)
{
    char path_buf[256];
    const char *path;
    uint8_t command_buffer[512];
    size_t command_size;
    uint8_t *vertex_buffer = NULL;
    uint8_t *primitive_buffer = NULL;
    uint8_t *texture_buffer = NULL;
    size_t vertex_bytes;
    size_t primitive_bytes;
    size_t texture_bytes = 0;
    uint32_t texture_stride = 0;
    struct texture_mip_chain_layout texture_layout = {0};
    uint64_t command_hash;
    uint64_t primitive_hash = MYGPU_FNV1A64_OFFSET;
    uint32_t count;
    uint32_t vertex_count;
    bool upload_primitives;
    bool upload_command;
    bool upload_texture = false;
    static bool logged;
    int fd;

    if (!xdma || !scene || !cmd_addr_out || !cmd_size_out) {
        errno = EINVAL;
        return -1;
    }

    count = scene->triangle_count;
    vertex_count = scene->vertex_count;
    if (!scene->vertices || !scene->primitives ||
        scene->vertex_count > scene->vertex_capacity ||
        scene->triangle_count > scene->primitive_capacity) {
        errno = EINVAL;
        return -1;
    }

    if (count == 0 || vertex_count == 0) {
        errno = EINVAL;
        return -1;
    }
    if (scene->texture_enabled &&
        (!scene->texture_pixels || scene->texture_width == 0 ||
         scene->texture_height == 0 ||
         scene->texture_generation == 0 ||
         scene->texture_width > MYGPU_TEXTURE_MAX_DIMENSION ||
         scene->texture_height > MYGPU_TEXTURE_MAX_DIMENSION)) {
        errno = EINVAL;
        return -1;
    }
    if (scene->texture_enabled &&
        texture_mip_chain_layout(scene->texture_width,
                                 scene->texture_height,
                                 scene->texture_mip_level_count ?
                                     scene->texture_mip_level_count :
                                     MYGPU_TEXTURE_MAX_MIP_LEVELS,
                                 MYGPU_TEXTURE_ARGB8888_TILED_4X4,
                                 false,
                                 &texture_layout) != 0) {
        return -1;
    }
    if (scene->texture_enabled) {
        texture_stride = texture_layout.base_stride;
        texture_bytes = texture_layout.total_size;
    }
    vertex_bytes = (size_t)vertex_count * sizeof(struct mygpu_screen_vertex);
    primitive_bytes = (size_t)count * sizeof(struct mygpu_indexed_primitive);

    if (build_stage1_command_buffer(command_buffer, sizeof(command_buffer),
                                    &command_size, framebuffer_addr, false,
                                    scene->clear_color,
                                    MYGPU_DEFAULT_VERTEX_BUFFER_ADDR,
                                    vertex_count,
                                    MYGPU_DEFAULT_PRIMITIVE_BUFFER_ADDR,
                                    count, scene->texture_enabled,
                                    MYGPU_DEFAULT_TEXTURE_BUFFER_ADDR,
                                    scene->texture_width,
                                    scene->texture_height,
                                    texture_stride,
                                    scene->texture_generation,
                                    texture_layout.level_count) != 0) {
        return -1;
    }

    if (get_h2c_path(xdma, path_buf, sizeof(path_buf), &path) != 0) {
        return -1;
    }
    reset_upload_cache_if_path_changed(path);

    if (scene->texture_enabled) {
        upload_texture = !command_upload_cache.texture_valid ||
            command_upload_cache.texture_generation !=
                scene->texture_generation ||
            command_upload_cache.texture_width != scene->texture_width ||
            command_upload_cache.texture_height != scene->texture_height;
    }

    vertex_buffer = malloc(vertex_bytes);
    primitive_buffer = malloc(primitive_bytes);
    if (upload_texture) {
        texture_buffer = malloc(texture_bytes);
    }
    if (!vertex_buffer || !primitive_buffer ||
        (upload_texture && !texture_buffer)) {
        free(vertex_buffer);
        free(primitive_buffer);
        free(texture_buffer);
        errno = ENOMEM;
        return -1;
    }

    if (upload_texture) {
        if (pack_texture_mip_chain(texture_buffer, scene->texture_pixels,
                                   scene->texture_mip_pixels,
                                   NULL, NULL,
                                   MYGPU_TEXTURE_ARGB8888_TILED_4X4,
                                   &texture_layout) != 0) {
            free(vertex_buffer);
            free(primitive_buffer);
            free(texture_buffer);
            return -1;
        }
    }

    for (uint32_t i = 0; i < vertex_count; ++i) {
        pack_stage1_vertex(vertex_buffer +
                           (size_t)i * sizeof(struct mygpu_screen_vertex),
                           &scene->vertices[i], 1u);
    }

    for (uint32_t i = 0; i < count; ++i) {
        uint8_t *dst = primitive_buffer +
            (size_t)i * sizeof(struct mygpu_indexed_primitive);

        if (validate_scene_primitive(scene, i) != 0) {
            free(vertex_buffer);
            free(primitive_buffer);
            free(texture_buffer);
            return -1;
        }
        pack_stage1_primitive(dst, &scene->primitives[i],
                              scene->texture_enabled);
        primitive_hash = hash_bytes(primitive_hash, dst,
                                    sizeof(struct mygpu_indexed_primitive));
    }
    command_hash = hash_bytes(MYGPU_FNV1A64_OFFSET, command_buffer,
                              command_size);

    upload_primitives =
        !command_upload_cache.primitive_valid ||
        command_upload_cache.primitive_hash != primitive_hash ||
        command_upload_cache.primitive_count != count;
    upload_command =
        !command_upload_cache.command_valid ||
        command_upload_cache.command_hash != command_hash ||
        command_upload_cache.command_size != command_size ||
        command_upload_cache.vertex_count != vertex_count ||
        command_upload_cache.primitive_count != count;

    if (xdma_should_log(xdma, log_once, logged)) {
        printf("XDMA command upload: path=%s cmd=0x%llx bytes=%zu vertex=0x%llx primitive=0x%llx texture=0x%llx texture_bytes=%zu texture_stride=%u texture_mips=%u texture_generation=%u texture_format=TILED_4X4 format=TRI16_COLOR32 flags=0x%x vertices=%u triangles=%u vertex_bytes=%zu primitive_bytes=%zu primitive_cached=%u texture_cached=%u command_cached=%u\n",
               path, (unsigned long long)MYGPU_DEFAULT_COMMAND_BUFFER_ADDR,
               command_size,
               (unsigned long long)MYGPU_DEFAULT_VERTEX_BUFFER_ADDR,
               (unsigned long long)MYGPU_DEFAULT_PRIMITIVE_BUFFER_ADDR,
               (unsigned long long)(scene->texture_enabled ?
                   MYGPU_DEFAULT_TEXTURE_BUFFER_ADDR : 0ull),
               texture_bytes,
               texture_stride,
               texture_layout.level_count,
               scene->texture_generation,
               scene->texture_enabled ? MYGPU_PRIMITIVE_FLAG_TEXTURE0 : 0u,
               vertex_count, count, vertex_bytes, primitive_bytes,
               upload_primitives ? 0u : 1u,
               upload_texture ? 0u : 1u,
               upload_command ? 0u : 1u);
        fflush(stdout);
    }

    fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        perror(path);
        free(vertex_buffer);
        free(primitive_buffer);
        free(texture_buffer);
        return -1;
    }

    if (full_pwrite(fd, vertex_buffer, vertex_bytes,
                    MYGPU_DEFAULT_VERTEX_BUFFER_ADDR) < 0) {
        perror("XDMA command vertex buffer write");
        close(fd);
        free(vertex_buffer);
        free(primitive_buffer);
        free(texture_buffer);
        return -1;
    }

    if (upload_texture) {
        if (full_pwrite(fd, texture_buffer, texture_bytes,
                        MYGPU_DEFAULT_TEXTURE_BUFFER_ADDR) < 0) {
            perror("XDMA command texture buffer write");
            close(fd);
            free(vertex_buffer);
            free(primitive_buffer);
            free(texture_buffer);
            return -1;
        }
    }

    if (upload_primitives) {
        if (full_pwrite(fd, primitive_buffer, primitive_bytes,
                        MYGPU_DEFAULT_PRIMITIVE_BUFFER_ADDR) < 0) {
            perror("XDMA command primitive buffer write");
            close(fd);
            free(vertex_buffer);
            free(primitive_buffer);
            free(texture_buffer);
            return -1;
        }
    }

    if (upload_command) {
        if (full_pwrite(fd, command_buffer, command_size,
                        MYGPU_DEFAULT_COMMAND_BUFFER_ADDR) < 0) {
            perror("XDMA command buffer write");
            close(fd);
            free(vertex_buffer);
            free(primitive_buffer);
            free(texture_buffer);
            return -1;
        }
    }

    close(fd);
    free(vertex_buffer);
    free(primitive_buffer);
    free(texture_buffer);

    if (upload_primitives) {
        command_upload_cache.primitive_valid = true;
        command_upload_cache.primitive_hash = primitive_hash;
        command_upload_cache.primitive_count = count;
    }
    if (upload_texture) {
        command_upload_cache.texture_valid = true;
        command_upload_cache.texture_generation =
            scene->texture_generation;
        command_upload_cache.texture_width = scene->texture_width;
        command_upload_cache.texture_height = scene->texture_height;
    }
    if (upload_command) {
        command_upload_cache.command_valid = true;
        command_upload_cache.command_hash = command_hash;
        command_upload_cache.command_size = command_size;
        command_upload_cache.vertex_count = vertex_count;
        command_upload_cache.primitive_count = count;
    }

    logged = true;
    *cmd_addr_out = MYGPU_DEFAULT_COMMAND_BUFFER_ADDR;
    *cmd_size_out = (uint32_t)command_size;
    return 0;
}
#endif

struct scene_texture_layout {
    struct texture_mip_chain_layout mip;
    uint32_t format;
    uint32_t source_width;
    uint32_t source_height;
    uint32_t storage_width;
    uint32_t storage_height;
    size_t heap_offset;
    size_t data_offset;
    size_t resource_size;
    bool normalized_to_pot;
};

#define MYGPU_FURY_TEXTURE_MAX_DIMENSION 2048u

static int fury_texture_storage_dimension(uint32_t source,
                                          uint32_t *storage_out)
{
    uint32_t storage = 1u;

    if (!source || !storage_out ||
        source > MYGPU_FURY_TEXTURE_MAX_DIMENSION) {
        errno = EINVAL;
        return -1;
    }
    while (storage < source) {
        storage <<= 1;
    }
    *storage_out = storage;
    return 0;
}

static int texture_filter_code(uint32_t filter, uint8_t *code_out)
{
    uint8_t code;

    switch (filter) {
    case MYGPU_NEAREST:
        code = MYGPU_TEXTURE_FILTER_NEAREST;
        break;
    case MYGPU_LINEAR:
        code = MYGPU_TEXTURE_FILTER_LINEAR;
        break;
    case MYGPU_NEAREST_MIPMAP_NEAREST:
        code = MYGPU_TEXTURE_FILTER_NEAREST_MIPMAP_NEAREST;
        break;
    case MYGPU_LINEAR_MIPMAP_NEAREST:
        code = MYGPU_TEXTURE_FILTER_LINEAR_MIPMAP_NEAREST;
        break;
    case MYGPU_NEAREST_MIPMAP_LINEAR:
        code = MYGPU_TEXTURE_FILTER_NEAREST_MIPMAP_NEAREST;
        break;
    case MYGPU_LINEAR_MIPMAP_LINEAR:
        code = MYGPU_TEXTURE_FILTER_LINEAR_MIPMAP_NEAREST;
        break;
    default:
        errno = EINVAL;
        return -1;
    }
    *code_out = code;
    return 0;
}

static int texture_wrap_code(uint32_t wrap, uint8_t *code_out)
{
    switch (wrap) {
    case MYGPU_REPEAT:
        *code_out = 0;
        return 0;
    case MYGPU_CLAMP:
    case MYGPU_CLAMP_TO_EDGE:
        *code_out = 1;
        return 0;
    default:
        errno = EINVAL;
        return -1;
    }
}

static int prepare_scene_texture_layouts(
    const struct mygpu_hw_scene *scene,
    struct scene_texture_layout *layouts,
    bool fury_texture_layout,
    size_t *texture_bytes_out, uint64_t *signature_out)
{
    size_t texture_bytes = 0;
    uint64_t signature = MYGPU_FNV1A64_OFFSET;

    if (!scene || !layouts || !texture_bytes_out || !signature_out ||
        scene->texture_resource_count == 0 ||
        scene->texture_resource_count > MYGPU_TEXTURE_OBJECT_LIMIT) {
        errno = EINVAL;
        return -1;
    }

    signature = hash_bytes(signature, &scene->texture_table_generation,
                           sizeof(scene->texture_table_generation));
    signature = hash_bytes(signature, &scene->texture_resource_count,
                           sizeof(scene->texture_resource_count));
    for (uint32_t i = 0; i < scene->texture_resource_count; ++i) {
        const struct mygpu_hw_texture_resource *resource =
            &scene->texture_resources[i];
        size_t aligned_offset = (texture_bytes + 63u) & ~(size_t)63u;
        uint32_t format = resource->format ? resource->format :
            MYGPU_TEXTURE_ARGB8888_TILED_4X4;
        bool indexed = format == MYGPU_TEXTURE_INDEX8_TILED_4X4;
        uint32_t storage_width = resource->width;
        uint32_t storage_height = resource->height;

        if (!resource->mip_pixels[0] || resource->width == 0 ||
            resource->height == 0 || resource->generation == 0 ||
            (format != MYGPU_TEXTURE_ARGB8888_TILED_4X4 &&
             format != MYGPU_TEXTURE_INDEX8_TILED_4X4) ||
            (indexed && (!resource->palette || !resource->mip_indices[0] ||
                         resource->palette_key == 0)) ||
            resource->width > MYGPU_TEXTURE_MAX_DIMENSION ||
            resource->height > MYGPU_TEXTURE_MAX_DIMENSION ||
            resource->mip_level_count == 0 ||
            resource->mip_level_count > MYGPU_TEXTURE_MAX_MIP_LEVELS) {
            errno = EINVAL;
            return -1;
        }
        if (fury_texture_layout &&
            (fury_texture_storage_dimension(resource->width,
                                             &storage_width) != 0 ||
             fury_texture_storage_dimension(resource->height,
                                             &storage_height) != 0)) {
            return -1;
        }
        if (texture_mip_chain_layout(storage_width, storage_height,
                                     resource->mip_level_count, format,
                                     fury_texture_layout,
                                     &layouts[i].mip) != 0) {
            return -1;
        }
        layouts[i].format = format;
        layouts[i].source_width = resource->width;
        layouts[i].source_height = resource->height;
        layouts[i].storage_width = storage_width;
        layouts[i].storage_height = storage_height;
        layouts[i].normalized_to_pot =
            storage_width != resource->width ||
            storage_height != resource->height;
        layouts[i].data_offset = indexed ? MYGPU_TEXTURE_PALETTE_BYTES : 0u;
        if (layouts[i].mip.total_size > SIZE_MAX - layouts[i].data_offset) {
            errno = EFBIG;
            return -1;
        }
        layouts[i].resource_size =
            layouts[i].data_offset + layouts[i].mip.total_size;
        if (aligned_offset > MYGPU_TEXTURE_BUFFER_CAPACITY ||
            layouts[i].resource_size >
                MYGPU_TEXTURE_BUFFER_CAPACITY - aligned_offset) {
            errno = ENOSPC;
            return -1;
        }
        layouts[i].heap_offset = aligned_offset;
        texture_bytes = aligned_offset + layouts[i].resource_size;

        signature = hash_bytes(signature, &resource->object_name,
                               sizeof(resource->object_name));
        signature = hash_bytes(signature, &resource->generation,
                               sizeof(resource->generation));
        signature = hash_bytes(signature, &format, sizeof(format));
        signature = hash_bytes(signature, &resource->palette_key,
                               sizeof(resource->palette_key));
        signature = hash_bytes(signature, &resource->width,
                               sizeof(resource->width));
        signature = hash_bytes(signature, &resource->height,
                               sizeof(resource->height));
        signature = hash_bytes(signature, &resource->mip_level_count,
                               sizeof(resource->mip_level_count));
        signature = hash_bytes(signature, &resource->min_filter,
                               sizeof(resource->min_filter));
        signature = hash_bytes(signature, &resource->mag_filter,
                               sizeof(resource->mag_filter));
        signature = hash_bytes(signature, &resource->wrap_s,
                               sizeof(resource->wrap_s));
        signature = hash_bytes(signature, &resource->wrap_t,
                               sizeof(resource->wrap_t));
    }
    *texture_bytes_out = texture_bytes;
    *signature_out = signature;
    return 0;
}

static int pack_texture_descriptor(
    uint8_t *dst, const struct mygpu_hw_texture_resource *resource,
    const struct scene_texture_layout *layout, uint64_t texture_addr)
{
    uint8_t min_filter;
    uint8_t wrap_s;
    uint8_t wrap_t;
    uint8_t flags;
    uint16_t format_generation;

    if (texture_filter_code(resource->min_filter, &min_filter) != 0 ||
        texture_wrap_code(resource->wrap_s, &wrap_s) != 0 ||
        texture_wrap_code(resource->wrap_t, &wrap_t) != 0 ||
        (resource->mag_filter != MYGPU_NEAREST &&
         resource->mag_filter != MYGPU_LINEAR)) {
        return -1;
    }
    flags = min_filter |
        (resource->mag_filter == MYGPU_LINEAR ? 1u << 3 : 0u) |
        (wrap_s << 4) | (wrap_t << 6);
    memset(dst, 0, MYGPU_TEXTURE_DESCRIPTOR_BYTES);
    put_u64_le(dst, texture_addr + layout->heap_offset);
    put_u16_le(dst + 8, (uint16_t)layout->storage_width);
    put_u16_le(dst + 10, (uint16_t)layout->storage_height);
    dst[12] = (uint8_t)layout->mip.level_count;
    dst[13] = flags;
    format_generation = layout->format ==
            MYGPU_TEXTURE_INDEX8_TILED_4X4 ?
        (uint16_t)(0x8000u | (resource->palette_key & 0x7fffu)) :
        (uint16_t)(resource->generation & 0x7fffu);
    put_u16_le(dst + 14, format_generation);
    return 0;
}

static int pack_scene_texture_mip_chain(
    uint8_t *dst, const struct mygpu_hw_texture_resource *resource,
    const struct scene_texture_layout *layout)
{
    uint32_t *normalized_pixels = NULL;
    uint8_t *normalized_indices = NULL;
    int ret;

    if (!layout->normalized_to_pot) {
        return pack_texture_mip_chain(
            dst, resource->mip_pixels[0], resource->mip_pixels,
            resource->mip_indices[0], resource->mip_indices,
            layout->format, &layout->mip);
    }

    if (layout->format == MYGPU_TEXTURE_INDEX8_TILED_4X4) {
        ret = resize_texture_index8_nearest(
            resource->mip_indices[0], layout->source_width,
            layout->source_height, &normalized_indices,
            layout->storage_width, layout->storage_height);
        if (ret == 0) {
            ret = pack_texture_mip_chain(
                dst, resource->mip_pixels[0], NULL,
                normalized_indices, NULL, layout->format, &layout->mip);
        }
    } else {
        ret = resize_texture_argb_nearest(
            resource->mip_pixels[0], layout->source_width,
            layout->source_height, &normalized_pixels,
            layout->storage_width, layout->storage_height);
        if (ret == 0) {
            ret = pack_texture_mip_chain(
                dst, normalized_pixels, NULL, NULL, NULL,
                layout->format, &layout->mip);
        }
    }

    free(normalized_pixels);
    free(normalized_indices);
    return ret;
}

void mygpu_submission_blob_destroy(struct mygpu_submission_blob *submission)
{
    if (!submission) {
        return;
    }
    if (!submission->texture_storage_borrowed) {
        free(submission->texture_data);
        free(submission->texture_descriptors);
    }
    free(submission->indices);
    free(submission->vertices);
    memset(submission, 0, sizeof(*submission));
}

void mygpu_submission_texture_cache_destroy(
    struct mygpu_submission_texture_cache *cache)
{
    if (!cache) {
        return;
    }
    free(cache->data);
    free(cache->descriptors);
    memset(cache, 0, sizeof(*cache));
}

static int mygpu_build_relocatable_submission_scaled_layout(
    const struct mygpu_hw_scene *scene, unsigned render_scale,
    bool fury_texture_layout, bool fury_geometry_only,
    struct mygpu_submission_texture_cache *texture_cache,
    struct mygpu_submission_blob *submission)
{
    struct scene_texture_layout *texture_layouts = NULL;
    size_t texture_bytes = 0;
    uint64_t texture_signature = 0;
    int rc = -1;

    if (!scene || !submission ||
        (render_scale != 1u && render_scale != 2u) ||
        !scene->indexed_draw ||
        scene->vertex_count == 0 || scene->triangle_count == 0 ||
        (scene->texture_enabled &&
         (!scene->texture_resources || scene->texture_resource_count == 0 ||
          scene->texture_table_generation == 0))) {
        errno = EINVAL;
        return -1;
    }
    if (fury_geometry_only && !scene->model_space) {
        errno = EOPNOTSUPP;
        return -1;
    }
    if (scene->model_space) {
        if (validate_model_scene(scene) != 0) {
            return -1;
        }
    } else if (!scene->vertices || !scene->primitives ||
               scene->vertex_count > scene->vertex_capacity ||
               scene->triangle_count > scene->primitive_capacity) {
        errno = EINVAL;
        return -1;
    }

    memset(submission, 0, sizeof(*submission));
    submission->vertex_size = (size_t)scene->vertex_count *
        (scene->model_space ? sizeof(struct mygpu_model_vertex) :
                              sizeof(struct mygpu_screen_vertex));
    submission->index_size = scene->model_space ?
        (size_t)scene->draw_count * sizeof(struct mygpu_draw_arrays) :
        (size_t)scene->triangle_count *
            sizeof(struct mygpu_indexed_primitive);

    if (scene->texture_enabled) {
        texture_layouts = calloc(scene->texture_resource_count,
                                 sizeof(*texture_layouts));
        if (!texture_layouts ||
            prepare_scene_texture_layouts(scene, texture_layouts,
                                          fury_texture_layout,
                                          &texture_bytes,
                                          &texture_signature) != 0) {
            goto out;
        }
        submission->texture_descriptor_size =
            (size_t)scene->texture_resource_count *
            MYGPU_TEXTURE_DESCRIPTOR_BYTES;
        submission->texture_size = texture_bytes;
        submission->texture_signature = texture_signature;
        if (texture_cache && texture_cache->valid &&
            texture_cache->fury_layout == fury_texture_layout &&
            texture_cache->signature == texture_signature &&
            texture_cache->descriptor_size ==
                submission->texture_descriptor_size &&
            texture_cache->data_size == submission->texture_size) {
            submission->texture_descriptors = texture_cache->descriptors;
            submission->texture_data = texture_cache->data;
            submission->texture_cache_hit = true;
            submission->texture_storage_borrowed = true;
        }
    }

    submission->vertices = malloc(submission->vertex_size);
    submission->indices = malloc(submission->index_size);
    if (submission->texture_descriptor_size &&
        !submission->texture_cache_hit) {
        submission->texture_descriptors =
            malloc(submission->texture_descriptor_size);
        submission->texture_data = calloc(1, submission->texture_size);
    }
    if (!submission->vertices || !submission->indices ||
        (submission->texture_descriptor_size &&
         (!submission->texture_descriptors || !submission->texture_data))) {
        errno = ENOMEM;
        goto out;
    }

    if (build_stage1_command_buffer(
            submission->command, sizeof(submission->command),
            &submission->command_size, 0, true, scene->clear_color, 0,
            scene->vertex_count, 0, scene->triangle_count,
            scene->model_space, scene->draw_count,
            scene->texture_enabled, 0, scene->texture_resource_count,
            scene->texture_table_generation) != 0) {
        goto out;
    }

    if (scene->model_space) {
        for (uint32_t i = 0; i < scene->vertex_count; ++i) {
            pack_model_vertex(
                submission->vertices +
                    (size_t)i * sizeof(struct mygpu_model_vertex),
                &scene->model_vertices[i]);
        }
        for (uint32_t i = 0; i < scene->draw_count; ++i) {
            pack_draw_arrays(
                submission->indices +
                    (size_t)i * sizeof(struct mygpu_draw_arrays),
                &scene->draws[i], render_scale);
        }
    } else {
        for (uint32_t i = 0; i < scene->vertex_count; ++i) {
            pack_stage1_vertex(submission->vertices +
                               (size_t)i * sizeof(struct mygpu_screen_vertex),
                               &scene->vertices[i], render_scale);
        }
        for (uint32_t i = 0; i < scene->triangle_count; ++i) {
            const struct mygpu_hw_primitive *primitive =
                &scene->primitives[i];
            uint32_t descriptor_index =
                (primitive->flags &
                 MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK) >>
                MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;

            if (validate_scene_primitive(scene, i) != 0 ||
                ((primitive->flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) &&
                 (!scene->texture_enabled ||
                  descriptor_index >= scene->texture_resource_count))) {
                errno = EINVAL;
                goto out;
            }
            pack_stage1_primitive(
                submission->indices +
                    (size_t)i * sizeof(struct mygpu_indexed_primitive),
                primitive, scene->texture_enabled);
        }
    }

    if (!submission->texture_cache_hit) {
        for (uint32_t i = 0; i < scene->texture_resource_count; ++i) {
            const struct mygpu_hw_texture_resource *resource =
                &scene->texture_resources[i];
            uint8_t *resource_data = submission->texture_data +
                texture_layouts[i].heap_offset;

            if (texture_layouts[i].format ==
                MYGPU_TEXTURE_INDEX8_TILED_4X4) {
                pack_texture_palette(resource_data, resource->palette);
            }

            if (pack_texture_descriptor(
                    submission->texture_descriptors +
                        (size_t)i * MYGPU_TEXTURE_DESCRIPTOR_BYTES,
                    resource, &texture_layouts[i], 0) != 0 ||
                pack_scene_texture_mip_chain(
                    resource_data + texture_layouts[i].data_offset,
                    resource, &texture_layouts[i]) != 0) {
                goto out;
            }
        }
    }

    if (texture_cache && submission->texture_descriptor_size &&
        !submission->texture_cache_hit) {
        mygpu_submission_texture_cache_destroy(texture_cache);
        texture_cache->descriptors = submission->texture_descriptors;
        texture_cache->descriptor_size =
            submission->texture_descriptor_size;
        texture_cache->data = submission->texture_data;
        texture_cache->data_size = submission->texture_size;
        texture_cache->signature = texture_signature;
        texture_cache->fury_layout = fury_texture_layout;
        texture_cache->valid = true;
        submission->texture_storage_borrowed = true;
    }

    rc = 0;
out:
    free(texture_layouts);
    if (rc != 0) {
        mygpu_submission_blob_destroy(submission);
    }
    return rc;
}

int mygpu_build_relocatable_submission_scaled(
    const struct mygpu_hw_scene *scene, unsigned render_scale,
    struct mygpu_submission_blob *submission)
{
    return mygpu_build_relocatable_submission_scaled_layout(
        scene, render_scale, false, false, NULL, submission);
}

int mygpu_build_relocatable_submission_scaled_for_version(
    const struct mygpu_hw_scene *scene, unsigned render_scale,
    uint32_t raster_version, struct mygpu_submission_blob *submission)
{
    return mygpu_build_relocatable_submission_scaled_layout(
        scene, render_scale,
        raster_uses_fury_texture_layout(raster_version),
        raster_uses_fury_geometry_only(raster_version), NULL, submission);
}

int mygpu_build_relocatable_submission_scaled_for_version_cached(
    const struct mygpu_hw_scene *scene, unsigned render_scale,
    uint32_t raster_version,
    struct mygpu_submission_texture_cache *texture_cache,
    struct mygpu_submission_blob *submission)
{
    return mygpu_build_relocatable_submission_scaled_layout(
        scene, render_scale,
        raster_uses_fury_texture_layout(raster_version),
        raster_uses_fury_geometry_only(raster_version), texture_cache,
        submission);
}

int mygpu_build_relocatable_submission(
    const struct mygpu_hw_scene *scene,
    struct mygpu_submission_blob *submission)
{
    return mygpu_build_relocatable_submission_scaled_layout(
        scene, 1u, false, false, NULL, submission);
}

static int mygpu_xdma_upload_command_scene(const struct mygpu_xdma *xdma,
                                           uint64_t framebuffer_addr,
                                           const struct mygpu_hw_scene *scene,
                                           bool log_once, unsigned slot,
                                           uint32_t raster_version,
                                           uint64_t *cmd_addr_out,
                                           uint32_t *cmd_size_out)
{
    char path_buf[256];
    const char *path;
    uint8_t command_buffer[512];
    size_t command_size;
    uint8_t *vertex_buffer = NULL;
    uint8_t *primitive_buffer = NULL;
    uint8_t *descriptor_buffer = NULL;
    uint8_t *texture_buffer = NULL;
    struct scene_texture_layout *texture_layouts = NULL;
    size_t vertex_bytes;
    size_t primitive_bytes;
    size_t descriptor_bytes = 0;
    size_t texture_bytes = 0;
    uint64_t texture_signature = 0;
    uint64_t command_hash;
    uint64_t primitive_hash = MYGPU_FNV1A64_OFFSET;
    uint32_t count;
    uint32_t vertex_count;
    bool upload_primitives;
    bool upload_command;
    bool upload_texture = false;
    struct submission_addresses addresses;
    struct upload_cache *cache;
    static bool logged;
    int fd = -1;
    int rc = -1;

    if (!xdma || !scene || !cmd_addr_out || !cmd_size_out ||
        get_submission_addresses(slot, &addresses) != 0) {
        errno = EINVAL;
        return -1;
    }
    if (raster_uses_fury_geometry_only(raster_version)) {
        errno = EOPNOTSUPP;
        return -1;
    }
    cache = &command_upload_caches[slot];
    count = scene->triangle_count;
    vertex_count = scene->vertex_count;
    if (!scene->vertices || !scene->primitives || count == 0 ||
        vertex_count == 0 || vertex_count > scene->vertex_capacity ||
        count > scene->primitive_capacity ||
        (scene->texture_enabled &&
         (!scene->texture_resources ||
          scene->texture_resource_count == 0 ||
          scene->texture_table_generation == 0))) {
        errno = EINVAL;
        return -1;
    }

    if (scene->texture_enabled) {
        texture_layouts = calloc(scene->texture_resource_count,
                                 sizeof(*texture_layouts));
        if (!texture_layouts ||
            prepare_scene_texture_layouts(scene, texture_layouts,
                                          raster_uses_fury_texture_layout(
                                              raster_version),
                                          &texture_bytes,
                                          &texture_signature) != 0) {
            goto out;
        }
        descriptor_bytes = (size_t)scene->texture_resource_count *
                           MYGPU_TEXTURE_DESCRIPTOR_BYTES;
    }

    vertex_bytes = (size_t)vertex_count * sizeof(struct mygpu_screen_vertex);
    primitive_bytes = (size_t)count * sizeof(struct mygpu_indexed_primitive);
    if (vertex_bytes > addresses.primitive - addresses.vertex ||
        primitive_bytes >
            addresses.texture_descriptor - addresses.primitive ||
        descriptor_bytes > addresses.texture -
                               addresses.texture_descriptor) {
        fprintf(stderr,
                "Scene does not fit DDR submission slot %u: "
                "vertex=%zu primitive=%zu descriptor=%zu bytes\n",
                slot, vertex_bytes, primitive_bytes, descriptor_bytes);
        errno = EFBIG;
        goto out;
    }
    if (build_stage1_command_buffer(
            command_buffer, sizeof(command_buffer), &command_size,
            framebuffer_addr, false, scene->clear_color,
            addresses.vertex, vertex_count,
            addresses.primitive, count,
            false, 0,
            scene->texture_enabled, addresses.texture_descriptor,
            scene->texture_resource_count,
            scene->texture_table_generation) != 0 ||
        get_h2c_path(xdma, path_buf, sizeof(path_buf), &path) != 0) {
        goto out;
    }
    reset_upload_cache_if_path_changed(cache, path);
    upload_texture = scene->texture_enabled &&
        (!cache->texture_valid ||
         cache->texture_signature != texture_signature ||
         cache->texture_bytes != texture_bytes ||
         cache->texture_count !=
             scene->texture_resource_count);

    vertex_buffer = malloc(vertex_bytes);
    primitive_buffer = malloc(primitive_bytes);
    if (upload_texture) {
        descriptor_buffer = malloc(descriptor_bytes);
        texture_buffer = malloc(texture_bytes);
    }
    if (!vertex_buffer || !primitive_buffer ||
        (upload_texture && (!descriptor_buffer || !texture_buffer))) {
        errno = ENOMEM;
        goto out;
    }

    if (upload_texture) {
        memset(texture_buffer, 0, texture_bytes);
        for (uint32_t i = 0; i < scene->texture_resource_count; ++i) {
            const struct mygpu_hw_texture_resource *resource =
                &scene->texture_resources[i];
            uint8_t *resource_data = texture_buffer +
                texture_layouts[i].heap_offset;

            if (texture_layouts[i].format ==
                MYGPU_TEXTURE_INDEX8_TILED_4X4) {
                pack_texture_palette(resource_data, resource->palette);
            }

            if (pack_texture_descriptor(
                    descriptor_buffer +
                        (size_t)i * MYGPU_TEXTURE_DESCRIPTOR_BYTES,
                    resource, &texture_layouts[i], addresses.texture) != 0 ||
                pack_texture_mip_chain(
                    resource_data + texture_layouts[i].data_offset,
                    resource->mip_pixels[0], resource->mip_pixels,
                    resource->mip_indices[0], resource->mip_indices,
                    texture_layouts[i].format,
                    &texture_layouts[i].mip) != 0) {
                goto out;
            }
        }
    }

    for (uint32_t i = 0; i < vertex_count; ++i) {
        pack_stage1_vertex(vertex_buffer +
                           (size_t)i * sizeof(struct mygpu_screen_vertex),
                           &scene->vertices[i], 1u);
    }
    for (uint32_t i = 0; i < count; ++i) {
        uint8_t *dst = primitive_buffer +
            (size_t)i * sizeof(struct mygpu_indexed_primitive);
        uint32_t descriptor_index =
            (scene->primitives[i].flags &
             MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK) >>
            MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;

        if (validate_scene_primitive(scene, i) != 0 ||
            ((scene->primitives[i].flags &
              MYGPU_PRIMITIVE_FLAG_TEXTURE0) &&
             descriptor_index >= scene->texture_resource_count)) {
            errno = EINVAL;
            goto out;
        }
        pack_stage1_primitive(dst, &scene->primitives[i],
                              scene->texture_enabled);
        primitive_hash = hash_bytes(primitive_hash, dst,
                                    sizeof(struct mygpu_indexed_primitive));
    }
    command_hash = hash_bytes(MYGPU_FNV1A64_OFFSET, command_buffer,
                              command_size);
    upload_primitives = !cache->primitive_valid ||
        cache->primitive_hash != primitive_hash ||
        cache->primitive_count != count;
    upload_command = !cache->command_valid ||
        cache->command_hash != command_hash ||
        cache->command_size != command_size ||
        cache->vertex_count != vertex_count ||
        cache->primitive_count != count;

    if (xdma_should_log(xdma, log_once, logged)) {
        printf("XDMA command upload: path=%s slot=%u cmd=0x%llx bytes=%zu vertex=0x%llx primitive=0x%llx texture_descriptors=0x%llx descriptor_count=%u descriptor_bytes=%zu texture_heap=0x%llx texture_bytes=%zu texture_generation=%u texture_format=TILED_4X4 format=TRI16_COLOR32 vertices=%u triangles=%u vertex_bytes=%zu primitive_bytes=%zu primitive_cached=%u texture_cached=%u command_cached=%u\n",
               path, slot, (unsigned long long)addresses.command,
               command_size,
               (unsigned long long)addresses.vertex,
               (unsigned long long)addresses.primitive,
               (unsigned long long)(scene->texture_enabled ?
                   addresses.texture_descriptor : 0ull),
               scene->texture_resource_count, descriptor_bytes,
               (unsigned long long)(scene->texture_enabled ?
                   addresses.texture : 0ull),
               texture_bytes, scene->texture_table_generation,
               vertex_count, count, vertex_bytes, primitive_bytes,
               upload_primitives ? 0u : 1u,
               upload_texture ? 0u : 1u,
               upload_command ? 0u : 1u);
        fflush(stdout);
    }

    fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        perror(path);
        goto out;
    }
    if (full_pwrite(fd, vertex_buffer, vertex_bytes,
                    addresses.vertex) < 0) {
        perror("XDMA command vertex buffer write");
        goto out;
    }
    if (upload_texture &&
        (full_pwrite(fd, descriptor_buffer, descriptor_bytes,
                     addresses.texture_descriptor) < 0 ||
         full_pwrite(fd, texture_buffer, texture_bytes,
                     addresses.texture) < 0)) {
        perror("XDMA native texture resource write");
        goto out;
    }
    if (upload_primitives &&
        full_pwrite(fd, primitive_buffer, primitive_bytes,
                    addresses.primitive) < 0) {
        perror("XDMA command primitive buffer write");
        goto out;
    }
    if (upload_command &&
        full_pwrite(fd, command_buffer, command_size,
                    addresses.command) < 0) {
        perror("XDMA command buffer write");
        goto out;
    }

    if (upload_primitives) {
        cache->primitive_valid = true;
        cache->primitive_hash = primitive_hash;
        cache->primitive_count = count;
    }
    if (upload_texture) {
        cache->texture_valid = true;
        cache->texture_signature = texture_signature;
        cache->texture_bytes = texture_bytes;
        cache->texture_count = scene->texture_resource_count;
    }
    if (upload_command) {
        cache->command_valid = true;
        cache->command_hash = command_hash;
        cache->command_size = command_size;
        cache->vertex_count = vertex_count;
        cache->primitive_count = count;
    }
    *cmd_addr_out = addresses.command;
    *cmd_size_out = (uint32_t)command_size;
    logged = true;
    rc = 0;

out:
    if (fd >= 0) {
        close(fd);
    }
    free(texture_layouts);
    free(texture_buffer);
    free(descriptor_buffer);
    free(primitive_buffer);
    free(vertex_buffer);
    return rc;
}

int mygpu_xdma_submit_scene_to_ddr(
    const struct mygpu_xdma *xdma, uint64_t control_addr,
    uint64_t target_addr, const struct mygpu_hw_scene *scene,
    unsigned timeout_ms, bool log_once, unsigned submission_slot,
    struct mygpu_xdma_render_fence *fence)
{
    uint64_t total_start_ns;
    uint64_t precheck_start_ns;
    uint64_t upload_start_ns;
    uint64_t start_start_ns;
    uint32_t magic;
    uint32_t version;
    uint32_t seq_before;
    uint32_t status = 0;
    uint64_t cmd_addr = 0;
    uint64_t hw_cycles = 0;
    uint32_t cmd_size = 0;
    bool use_hw_timing;
    static bool logged;

    if (!xdma || !scene || !fence ||
        submission_slot >= MYGPU_SUBMISSION_SLOT_COUNT) {
        errno = EINVAL;
        return -1;
    }
    memset(fence, 0, sizeof(*fence));
    if (!scene->indexed_draw) {
        fprintf(stderr,
                "Non-indexed scene upload is not supported; submit indexed "
                "scenes through the DDR command-buffer path.\n");
        errno = EINVAL;
        return -1;
    }

    if (timeout_ms == 0) {
        timeout_ms = MYGPU_DEFAULT_RENDER_TIMEOUT_MS;
    }

    total_start_ns = monotonic_ns();
    precheck_start_ns = total_start_ns;
    if (xdma_read_u32(xdma, control_addr + 0x50u, &magic) != 0) {
        return -1;
    }
    if (magic != 0x47505535u) {
        fprintf(stderr,
                "Unexpected rasterizer magic 0x%08x at AXI 0x%llx; "
                "is the new DDR-writer bitstream programmed?\n",
                magic, (unsigned long long)(control_addr + 0x50u));
        errno = EPROTO;
        return -1;
    }
    if (xdma_read_u32(xdma, control_addr + 0x90u, &version) != 0) {
        return -1;
    }
    if (version < MYGPU_RASTER_COMMAND_ONLY_VERSION) {
        fprintf(stderr,
                "Rasterizer version 0x%08x at AXI 0x%llx predates the "
                "command-buffer-only RTL; need >= 0x%08x.\n",
                version, (unsigned long long)(control_addr + 0x90u),
                MYGPU_RASTER_COMMAND_ONLY_VERSION);
        errno = EPROTO;
        return -1;
    }
    if (scene->texture_enabled &&
        version < MYGPU_RASTER_TEXTURE_MIP_LOD_VERSION) {
        fprintf(stderr,
                "Rasterizer version 0x%08x does not support DDR mip chains "
                "and automatic quad LOD; need >= 0x%08x.\n",
                version, MYGPU_RASTER_TEXTURE_MIP_LOD_VERSION);
        errno = EPROTO;
        return -1;
    }
    if (scene->model_space &&
        version < MYGPU_RASTER_SIGNED_TEXCOORD_VERSION) {
        fprintf(stderr,
                "Rasterizer version 0x%08x uses the old model vertex ABI; "
                "need >= 0x%08x for signed Q17.15 texture coordinates.\n",
                version, MYGPU_RASTER_SIGNED_TEXCOORD_VERSION);
        errno = EPROTO;
        return -1;
    }

    use_hw_timing = version >= MYGPU_HW_TIMING_RASTER_VERSION;
    if (use_hw_timing) {
        if (xdma_read_render_status(xdma, control_addr, true, &status,
                                    &seq_before, &hw_cycles) != 0) {
            return -1;
        }
    } else {
        if (xdma_read_u32(xdma, control_addr + 0x70u, &seq_before) != 0) {
            return -1;
        }
    }
    if ((status & 0x1u) != 0) {
        errno = EBUSY;
        return -1;
    }
    fence->stats.precheck_ns = monotonic_ns() - precheck_start_ns;
    fence->stats.version = version;
    fence->stats.seq_before = seq_before;
    fence->stats.hw_timing_valid = use_hw_timing;

    if (xdma_should_log(xdma, log_once, logged)) {
        printf("XDMA render submit: control=0x%llx target=0x%llx slot=%u timeout=%u ms seq=%u version=0x%08x\n",
               (unsigned long long)control_addr,
               (unsigned long long)target_addr, submission_slot, timeout_ms,
               seq_before, version);
        fflush(stdout);
        logged = true;
    }

    upload_start_ns = monotonic_ns();
    if (mygpu_xdma_upload_command_scene(xdma, target_addr, scene,
                                        log_once, submission_slot, version,
                                        &cmd_addr,
                                        &cmd_size) != 0) {
        return -1;
    }
    fence->stats.upload_ns = monotonic_ns() - upload_start_ns;

    start_start_ns = monotonic_ns();
    if (xdma_write_u32(xdma, control_addr + 0xa0u, 2u) != 0 ||
        xdma_write_u32(xdma, control_addr + 0xc0u,
                       (uint32_t)(cmd_addr & 0xffffffffu)) != 0 ||
        xdma_write_u32(xdma, control_addr + 0xd0u,
                       (uint32_t)(cmd_addr >> 32)) != 0 ||
        xdma_write_u32(xdma, control_addr + 0xe0u, cmd_size) != 0 ||
        xdma_write_u32(xdma, control_addr + 0x40u, 1u) != 0) {
        return -1;
    }
    fence->stats.start_ns = monotonic_ns() - start_start_ns;
    fence->control_addr = control_addr;
    fence->total_start_ns = total_start_ns;
    fence->render_start_ns = monotonic_ns();
    fence->timeout_ms = timeout_ms;
    fence->active = true;
    fence->log_once = log_once;
    return 0;
}

int mygpu_xdma_wait_render(const struct mygpu_xdma *xdma,
                           struct mygpu_xdma_render_fence *fence,
                           struct mygpu_xdma_render_stats *stats)
{
    struct mygpu_xdma_render_stats *local_stats;
    uint32_t seq_after = 0;
    uint32_t status = 0;
    uint64_t hw_cycles = 0;
    static bool logged;

    if (stats) {
        memset(stats, 0, sizeof(*stats));
    }
    if (!xdma || !fence || !fence->active) {
        errno = EINVAL;
        return -1;
    }
    local_stats = &fence->stats;

    for (;;) {
        uint64_t elapsed_ms;

        ++local_stats->poll_count;
        if (xdma_read_render_status(xdma, fence->control_addr,
                                    local_stats->hw_timing_valid,
                                    &status, &seq_after, &hw_cycles) != 0) {
            return -1;
        }

        if ((status & 0x4u) != 0) {
            fprintf(stderr, "Rasterizer reported error: status=0x%08x seq=%u\n",
                    status, seq_after);
            log_raster_fault_syndrome(status);
            log_rasterizer_debug(xdma, fence->control_addr);
            fence->active = false;
            errno = EIO;
            return -1;
        }

        if (seq_after != local_stats->seq_before && (status & 0x1u) == 0) {
            break;
        }

        elapsed_ms = (monotonic_ns() - fence->render_start_ns) / 1000000ull;
        if (elapsed_ms > fence->timeout_ms) {
            fprintf(stderr,
                    "Rasterizer timeout after %llu ms: status=0x%08x seq=%u -> %u\n",
                    (unsigned long long)elapsed_ms, status,
                    local_stats->seq_before, seq_after);
            log_rasterizer_debug(xdma, fence->control_addr);
            errno = ETIMEDOUT;
            return -1;
        }
        sleep_1ms();
    }
    local_stats->wait_ns = monotonic_ns() - fence->render_start_ns;
    local_stats->total_ns = monotonic_ns() - fence->total_start_ns;
    local_stats->status = status;
    local_stats->seq_after = seq_after;
    if (local_stats->hw_timing_valid) {
        uint64_t clock_hz = raster_clock_hz_for_version(local_stats->version);
        if (groad_has_clock_info(local_stats->version)) {
            uint8_t payload[16];
            uint32_t info[4];
            if (xdma_read_beat(xdma, fence->control_addr + GROAD_REG_CLOCK_INFO,
                               payload) != 0)
                return -1;
            for (unsigned i = 0; i < 4; ++i)
                info[i] = get_u32_le(payload + 4 * i);
            if (!groad_clock_info_valid(local_stats->version, info)) {
                errno = EPROTO;
                return -1;
            }
            clock_hz = info[0];
        }
        local_stats->hw_cycles = hw_cycles;
        local_stats->hw_ns = raster_cycles_to_ns(hw_cycles, clock_hz);
    }
    if (local_stats->version >= MYGPU_RASTER_PHASE_COUNTERS_VERSION &&
        xdma_read_raster_phase_counters(xdma, fence->control_addr,
                                        &local_stats->phases) == 0) {
        local_stats->phase_counters_valid = true;
    }
    if (local_stats->version >=
            MYGPU_RASTER_STREAM_DEBUG_TILE_STATS_VERSION &&
        xdma_read_raster_stream_debug(xdma, fence->control_addr,
                                      local_stats->version,
                                      &local_stats->stream_debug) == 0) {
        local_stats->stream_debug_valid = true;
    }

    if (stats) {
        *stats = *local_stats;
    }

    if (xdma_should_log(xdma, fence->log_once, logged)) {
        if (local_stats->hw_timing_valid) {
            printf("XDMA render complete: total=%.3f ms wait=%.3f ms hw=%.3f ms status=0x%08x seq=%u version=0x%08x\n",
                   (double)local_stats->total_ns / 1000000.0,
                   (double)local_stats->wait_ns / 1000000.0,
                   (double)local_stats->hw_ns / 1000000.0, status, seq_after,
                   local_stats->version);
        } else {
            printf("XDMA render complete: total=%.3f ms wait=%.3f ms status=0x%08x seq=%u version=0x%08x\n",
                   (double)local_stats->total_ns / 1000000.0,
                   (double)local_stats->wait_ns / 1000000.0, status,
                   seq_after, local_stats->version);
        }
        fflush(stdout);
        logged = true;
    }

    fence->active = false;
    return 0;
}

int mygpu_xdma_render_scene_to_ddr_timed(
    const struct mygpu_xdma *xdma, uint64_t control_addr,
    uint64_t target_addr, const struct mygpu_hw_scene *scene,
    unsigned timeout_ms, bool log_once,
    struct mygpu_xdma_render_stats *stats)
{
    struct mygpu_xdma_render_fence fence = {0};

    if (mygpu_xdma_submit_scene_to_ddr(
            xdma, control_addr, target_addr, scene, timeout_ms, log_once,
            0, &fence) != 0) {
        return -1;
    }
    return mygpu_xdma_wait_render(xdma, &fence, stats);
}

int mygpu_xdma_render_scene_to_ddr(const struct mygpu_xdma *xdma,
                                   uint64_t control_addr,
                                   uint64_t target_addr,
                                   const struct mygpu_hw_scene *scene,
                                   unsigned timeout_ms,
                                   bool log_once)
{
    return mygpu_xdma_render_scene_to_ddr_timed(xdma, control_addr,
                                               target_addr, scene,
                                               timeout_ms, log_once, NULL);
}
