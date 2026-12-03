#ifndef MYGPU_CMD_H
#define MYGPU_CMD_H

#include <stdint.h>

#define MYGPU_CMD_MAGIC 0x47504342u /* "GPCB" */
#define MYGPU_CMD_ABI_VERSION 0x00010009u
#ifndef MYGPU_TEXTURE_MAX_MIP_LEVELS
#define MYGPU_TEXTURE_MAX_MIP_LEVELS 16u
#endif

enum mygpu_cmd_type {
    MYGPU_CMD_END = 0,
    MYGPU_CMD_SET_FRAMEBUFFER = 1,
    MYGPU_CMD_CLEAR_COLOR = 2,
    MYGPU_CMD_BIND_VERTEX_BUFFER = 3,
    MYGPU_CMD_BIND_INDEX_BUFFER = 4,
    MYGPU_CMD_DRAW_INDEXED = 5,
    MYGPU_CMD_FENCE = 6,
    MYGPU_CMD_BIND_TEXTURE_TABLE = 7,
    MYGPU_CMD_SET_PRESENT_TARGET = 8,
};

enum mygpu_vertex_format {
    MYGPU_VERTEX_SCREEN_XYZI32 = 1,
    MYGPU_VERTEX_MODEL_XYZ_Q16_16 = 2,
};

enum mygpu_index_format {
    MYGPU_INDEX_U16 = 1,
    MYGPU_INDEX_U32 = 2,
    MYGPU_INDEX_SETUP_TRI32 = 3,
    MYGPU_INDEX_TRI16_COLOR32 = 4,
    MYGPU_INDEX_DRAW_ARRAYS_V1 = 5,
};

enum mygpu_draw_topology {
    MYGPU_DRAW_TRIANGLES = 0,
    MYGPU_DRAW_QUADS = 1,
    MYGPU_DRAW_TRIANGLE_STRIP = 2,
    MYGPU_DRAW_TRIANGLE_FAN = 3,
    MYGPU_DRAW_POLYGON = 4,
};

enum mygpu_texture_format {
    MYGPU_TEXTURE_ARGB8888_LINEAR = 1,
    MYGPU_TEXTURE_ARGB8888_TILED_4X4 = 2,
    MYGPU_TEXTURE_INDEX8_TILED_4X4 = 3,
};

enum mygpu_texture_descriptor_format {
    MYGPU_TEXTURE_DESCRIPTOR_V1 = 1,
};

enum mygpu_texture_filter_code {
    MYGPU_TEXTURE_FILTER_NEAREST = 0,
    MYGPU_TEXTURE_FILTER_LINEAR = 1,
    MYGPU_TEXTURE_FILTER_NEAREST_MIPMAP_NEAREST = 2,
    MYGPU_TEXTURE_FILTER_LINEAR_MIPMAP_NEAREST = 3,
    MYGPU_TEXTURE_FILTER_NEAREST_MIPMAP_LINEAR = 4,
    MYGPU_TEXTURE_FILTER_LINEAR_MIPMAP_LINEAR = 5,
};

#ifndef MYGPU_PRIMITIVE_FLAG_TEXTURE0
#define MYGPU_PRIMITIVE_FLAG_TEXTURE0 0x00000001u
#endif

#define MYGPU_PIPELINE_DEPTH_TEST_ENABLE (1u << 0)
#define MYGPU_PIPELINE_DEPTH_WRITE_ENABLE (1u << 1)
#define MYGPU_PIPELINE_ALPHA_TEST_ENABLE (1u << 2)
#define MYGPU_PIPELINE_BLEND_ENABLE (1u << 3)
#define MYGPU_PIPELINE_DEPTH_FUNC_SHIFT 4u
#define MYGPU_PIPELINE_DEPTH_FUNC_MASK (7u << MYGPU_PIPELINE_DEPTH_FUNC_SHIFT)
#define MYGPU_PIPELINE_ALPHA_FUNC_SHIFT 7u
#define MYGPU_PIPELINE_ALPHA_FUNC_MASK (7u << MYGPU_PIPELINE_ALPHA_FUNC_SHIFT)
#define MYGPU_PIPELINE_TEX_ENV_SHIFT 10u
#define MYGPU_PIPELINE_TEX_ENV_MASK (3u << MYGPU_PIPELINE_TEX_ENV_SHIFT)
#define MYGPU_PIPELINE_BLEND_MODE_SHIFT 12u
#define MYGPU_PIPELINE_BLEND_MODE_MASK (7u << MYGPU_PIPELINE_BLEND_MODE_SHIFT)
#define MYGPU_PIPELINE_ALPHA_REF_SHIFT 15u
#define MYGPU_PIPELINE_ALPHA_REF_MASK (0xffu << MYGPU_PIPELINE_ALPHA_REF_SHIFT)
#define MYGPU_PIPELINE_STATE_VALID_MASK 0x007fffffu
#define MYGPU_PIPELINE_STATE_DEFAULT                                      \
    (MYGPU_PIPELINE_DEPTH_TEST_ENABLE |                                  \
     MYGPU_PIPELINE_DEPTH_WRITE_ENABLE |                                 \
     (MYGPU_COMPARE_LESS << MYGPU_PIPELINE_DEPTH_FUNC_SHIFT) |           \
     (MYGPU_COMPARE_ALWAYS << MYGPU_PIPELINE_ALPHA_FUNC_SHIFT) |         \
     (MYGPU_TEX_ENV_MODULATE << MYGPU_PIPELINE_TEX_ENV_SHIFT) |          \
     (MYGPU_BLEND_MODE_SRC_ALPHA << MYGPU_PIPELINE_BLEND_MODE_SHIFT))

enum mygpu_pipeline_compare_code {
    MYGPU_COMPARE_NEVER = 0,
    MYGPU_COMPARE_LESS = 1,
    MYGPU_COMPARE_EQUAL = 2,
    MYGPU_COMPARE_LEQUAL = 3,
    MYGPU_COMPARE_GREATER = 4,
    MYGPU_COMPARE_NOTEQUAL = 5,
    MYGPU_COMPARE_GEQUAL = 6,
    MYGPU_COMPARE_ALWAYS = 7,
};

enum mygpu_pipeline_tex_env_code {
    MYGPU_TEX_ENV_REPLACE = 0,
    MYGPU_TEX_ENV_MODULATE = 1,
    MYGPU_TEX_ENV_DECAL = 2,
    MYGPU_TEX_ENV_BLEND = 3,
};

enum mygpu_pipeline_blend_mode {
    MYGPU_BLEND_MODE_SRC_ALPHA = 0,
    MYGPU_BLEND_MODE_ADD = 1,
    MYGPU_BLEND_MODE_LIGHTMAP = 2,
    MYGPU_BLEND_MODE_DST_COLOR = 3,
};

struct mygpu_cmd_header {
    uint32_t type;
    uint32_t size_bytes;
};

struct mygpu_cmd_buffer_header {
    uint32_t magic;
    uint32_t abi_version;
    uint32_t size_bytes;
    uint32_t command_count;
};

struct mygpu_cmd_set_framebuffer {
    struct mygpu_cmd_header header;
    uint64_t addr;
    uint32_t width;
    uint32_t height;
    uint32_t stride_bytes;
    uint32_t reserved;
};

struct mygpu_cmd_set_present_target {
    struct mygpu_cmd_header header;
    uint64_t addr;
    uint32_t width;
    uint32_t height;
    uint32_t stride_bytes;
    uint32_t reserved;
};

struct mygpu_cmd_clear_color {
    struct mygpu_cmd_header header;
    uint32_t xrgb8888;
    uint32_t reserved;
};

struct mygpu_cmd_bind_vertex_buffer {
    struct mygpu_cmd_header header;
    uint64_t addr;
    uint32_t stride_bytes;
    uint32_t vertex_count;
    uint32_t format;
    uint32_t reserved;
};

struct mygpu_cmd_bind_index_buffer {
    struct mygpu_cmd_header header;
    uint64_t addr;
    uint32_t index_count;
    uint32_t format;
};

struct mygpu_cmd_draw_indexed {
    struct mygpu_cmd_header header;
    uint32_t first_index;
    uint32_t index_count;
    int32_t base_vertex;
    uint32_t reserved;
};

struct mygpu_cmd_bind_texture_table {
    struct mygpu_cmd_header header;
    uint64_t addr;
    uint32_t descriptor_count;
    uint32_t descriptor_stride_bytes;
    uint32_t generation;
    uint32_t format;
};

struct mygpu_cmd_fence {
    struct mygpu_cmd_header header;
    uint64_t addr;
    uint32_t value;
    uint32_t reserved;
};

struct mygpu_cmd_end {
    struct mygpu_cmd_header header;
};

struct mygpu_screen_vertex {
    int16_t x;
    int16_t y;
    int32_t z;
    uint16_t u;
    uint16_t v;
    uint32_t reserved;
};

struct mygpu_model_vertex {
    int32_t x_q16_16;
    int32_t y_q16_16;
    int32_t z_q16_16;
    int32_t u_q17_15;
    int32_t v_q17_15;
    uint32_t color;
    uint32_t flags;
    uint32_t reserved;
};

struct mygpu_draw_arrays {
    uint32_t first_vertex;
    uint32_t vertex_count;
    uint32_t topology;
    uint32_t pipeline_state;
    int32_t mvp_q16_16[16];
    int32_t viewport_x;
    int32_t viewport_y;
    int32_t viewport_width;
    int32_t viewport_height;
    int32_t depth_range_near_q16_16;
    int32_t depth_range_far_q16_16;
    uint32_t reserved0;
    uint32_t reserved1;
};

struct mygpu_setup_primitive {
    uint16_t i0;
    uint16_t i1;
    uint16_t i2;
    uint16_t reserved0;
    uint32_t color;
    uint32_t reserved1;
    int32_t z_dx;
    int32_t z_dy;
    int32_t z_c;
    uint32_t reserved2;
};

struct mygpu_indexed_primitive {
    uint16_t i0;
    uint16_t i1;
    uint16_t i2;
    uint16_t reserved0;
    uint32_t color;
    uint32_t flags;
};

#endif
