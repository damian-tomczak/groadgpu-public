#include "mygpu.h"
#include "mygpu_cmd.h"
#include "mygpu_geometry_trace.h"

#include <drm/groad_drm.h>
#include <errno.h>
#include <float.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define MYGPU_PI 3.14159265358979323846f
#define MYGPU_DEPTH_SCALE 16777216.0f
#define MYGPU_TEXTURE_SLOT_COUNT (MYGPU_TEXTURE_OBJECT_LIMIT + 1u)
#define MYGPU_CLIP_VERTEX_MAX 16u
#define MYGPU_CLIP_EPSILON 0.000001f

static uint32_t global_texture_generation = 1u;

struct texture_level {
    uint32_t *pixels;
    uint8_t *indices;
    uint32_t width;
    uint32_t height;
};

struct texture_object {
    bool allocated;
    uint32_t name;
    uint32_t generation;
    enum mygpu_texture_filter min_filter;
    enum mygpu_texture_filter mag_filter;
    enum mygpu_texture_wrap wrap_s;
    enum mygpu_texture_wrap wrap_t;
    bool indexed;
    int transparent_index;
    uint32_t palette_key;
    uint32_t palette[256];
    struct texture_level levels[MYGPU_TEXTURE_MAX_MIP_LEVELS];
};

struct texture_sample_debug {
    bool valid;
    bool linear;
    bool mip_blend;
    bool magnification;
    uint8_t mip0;
    uint8_t mip1;
    uint8_t lod_fraction;
    uint8_t min_filter;
};

struct probe_plane_coefficients {
    int32_t dx;
    int32_t dy;
    int32_t c;
};

struct mat4 {
    float m[16];
};

struct mat4_stack {
    struct mat4 *entries;
    size_t count;
    size_t capacity;
};

struct vertex_in {
    float x;
    float y;
    float z;
    float u;
    float v;
    uint32_t color;
    bool texture_enabled;
    uint16_t texture_slot;
};

struct clip_vertex {
    float x;
    float y;
    float z;
    float w;
    float u;
    float v;
    uint32_t color;
    bool texture_enabled;
    uint16_t texture_slot;
};

struct vertex_out {
    float sx;
    float sy;
    float depth;
    float u;
    float v;
    float inv_w;
    float u_over_w;
    float v_over_w;
    uint32_t color;
    bool texture_enabled;
    uint16_t texture_slot;
    bool valid;
};

struct mygpu_pipeline {
    struct mygpu_framebuffer fb;
    int viewport_x;
    int viewport_y;
    int viewport_w;
    int viewport_h;
    uint32_t clear_pixel;
    float *depth;
    size_t depth_count;
    struct mat4 modelview;
    struct mat4 projection;
    struct mat4_stack modelview_stack;
    struct mat4_stack projection_stack;
    enum mygpu_matrix_mode matrix_mode;
    enum mygpu_primitive primitive;
    bool in_begin;
    uint32_t current_color;
    float current_u;
    float current_v;
    bool texture_enabled;
    bool alpha_test_enabled;
    bool blend_enabled;
    bool depth_test_enabled;
    bool depth_write_enabled;
    enum mygpu_compare_func alpha_func;
    enum mygpu_compare_func depth_func;
    enum mygpu_texture_env_mode texture_env_mode;
    enum mygpu_pipeline_blend_mode blend_mode;
    uint8_t alpha_ref;
    float depth_range_near;
    float depth_range_far;
    struct texture_object *texture_objects;
    uint16_t bound_texture_slot;
    uint32_t next_texture_name;
    uint32_t texture_generation;
    int unpack_row_length;
    uint32_t inverse_palette_key;
    bool inverse_palette_valid;
    uint8_t inverse_palette[32768];
    struct vertex_in pending[4];
    int pending_count;
    uint32_t primitive_vertex_count;
    struct mygpu_hw_scene *capture_scene;
    uint32_t capture_draw_index;
    bool capture_draw_active;
    bool capture_failed;
    struct mygpu_geometry_trace_writer *geometry_trace;
    struct mygpu_fragment_probe_request fragment_probe;
    struct mygpu_fragment_probe_result fragment_probe_result;
    uint32_t fragment_triangle_index;
};

static uint32_t xrgb(uint8_t r, uint8_t g, uint8_t b)
{
    return 0xff000000u | ((uint32_t)r << 16) |
           ((uint32_t)g << 8) | (uint32_t)b;
}

static void mat_identity(struct mat4 *m)
{
    memset(m->m, 0, sizeof(m->m));
    m->m[0] = 1.0f;
    m->m[5] = 1.0f;
    m->m[10] = 1.0f;
    m->m[15] = 1.0f;
}

static void mat_mul(struct mat4 *out, const struct mat4 *a,
                    const struct mat4 *b)
{
    struct mat4 r;

    for (int row = 0; row < 4; ++row) {
        for (int col = 0; col < 4; ++col) {
            float sum = 0.0f;
            for (int k = 0; k < 4; ++k) {
                sum += a->m[row * 4 + k] * b->m[k * 4 + col];
            }
            r.m[row * 4 + col] = sum;
        }
    }

    *out = r;
}

static void mat_apply(const struct mat4 *m, const float in[4], float out[4])
{
    for (int row = 0; row < 4; ++row) {
        out[row] = m->m[row * 4 + 0] * in[0] +
                   m->m[row * 4 + 1] * in[1] +
                   m->m[row * 4 + 2] * in[2] +
                   m->m[row * 4 + 3] * in[3];
    }
}

static struct mat4 *current_matrix(struct mygpu_pipeline *p)
{
    return p->matrix_mode == MYGPU_PROJECTION ? &p->projection :
                                                &p->modelview;
}

static struct mat4_stack *current_matrix_stack(struct mygpu_pipeline *p)
{
    return p->matrix_mode == MYGPU_PROJECTION ? &p->projection_stack :
                                                &p->modelview_stack;
}

static void post_multiply_current(struct mygpu_pipeline *p,
                                  const struct mat4 *rhs)
{
    struct mat4 *cur = current_matrix(p);
    mat_mul(cur, cur, rhs);
}

static float vec3_dot(float ax, float ay, float az,
                      float bx, float by, float bz)
{
    return ax * bx + ay * by + az * bz;
}

static void vec3_cross(float ax, float ay, float az,
                       float bx, float by, float bz,
                       float *rx, float *ry, float *rz)
{
    *rx = ay * bz - az * by;
    *ry = az * bx - ax * bz;
    *rz = ax * by - ay * bx;
}

static void vec3_normalize(float *x, float *y, float *z)
{
    float len = sqrtf((*x) * (*x) + (*y) * (*y) + (*z) * (*z));

    if (len < 0.000001f) {
        *x = 0.0f;
        *y = 0.0f;
        *z = 1.0f;
        return;
    }

    *x /= len;
    *y /= len;
    *z /= len;
}

static int clamp_int(int value, int low, int high)
{
    if (value < low) {
        return low;
    }
    if (value > high) {
        return high;
    }
    return value;
}

static int32_t float_to_q16_16(float value)
{
    double scaled = (double)value * 65536.0;

    if (scaled <= -2147483648.0) {
        return INT32_MIN;
    }
    if (scaled >= 2147483647.0) {
        return INT32_MAX;
    }
    return (int32_t)llround(scaled);
}

static int32_t float_to_q17_15(float value)
{
    double scaled = (double)value * 32768.0;

    if (scaled <= -2147483648.0) {
        return INT32_MIN;
    }
    if (scaled >= 2147483647.0) {
        return INT32_MAX;
    }
    return (int32_t)llround(scaled);
}

static uint32_t primitive_triangle_count(enum mygpu_primitive primitive,
                                         uint32_t vertex_count)
{
    switch (primitive) {
    case MYGPU_TRIANGLES:
        return vertex_count / 3u;
    case MYGPU_QUADS:
        return (vertex_count / 4u) * 2u;
    case MYGPU_TRIANGLE_STRIP:
    case MYGPU_TRIANGLE_FAN:
    case MYGPU_POLYGON:
        return vertex_count >= 3u ? vertex_count - 2u : 0u;
    }
    return 0;
}

static uint32_t primitive_draw_topology(enum mygpu_primitive primitive)
{
    switch (primitive) {
    case MYGPU_TRIANGLES:
        return MYGPU_DRAW_TRIANGLES;
    case MYGPU_QUADS:
        return MYGPU_DRAW_QUADS;
    case MYGPU_TRIANGLE_STRIP:
        return MYGPU_DRAW_TRIANGLE_STRIP;
    case MYGPU_TRIANGLE_FAN:
        return MYGPU_DRAW_TRIANGLE_FAN;
    case MYGPU_POLYGON:
        return MYGPU_DRAW_POLYGON;
    }
    return UINT32_MAX;
}

static int16_t scene_screen_coord(float value)
{
    int rounded = (int)lrintf(value);

    return (int16_t)clamp_int(rounded, -32768, 32767);
}

static int16_t geometry_trace_screen_coord(float value)
{
    float scaled = value * (float)MYGPU_GEOMETRY_SCREEN_SCALE;

    if (scaled <= -32768.0f) {
        return INT16_MIN;
    }
    if (scaled >= 32767.0f) {
        return INT16_MAX;
    }
    return (int16_t)lrintf(scaled);
}

static int32_t probe_clamp_s128(__int128 value)
{
    if (value > INT32_MAX) {
        return INT32_MAX;
    }
    if (value < INT32_MIN) {
        return INT32_MIN;
    }
    return (int32_t)value;
}

static unsigned __int128 probe_abs_s128(__int128 value)
{
    return value < 0 ? (unsigned __int128)(-value) :
                       (unsigned __int128)value;
}

static __int128 probe_round_shift(__int128 value, unsigned shift)
{
    unsigned __int128 magnitude;
    unsigned __int128 rounded;

    if (shift == 0u) {
        return value;
    }
    magnitude = probe_abs_s128(value);
    rounded = (magnitude + ((unsigned __int128)1u << (shift - 1u))) >>
        shift;
    return value < 0 ? -(__int128)rounded : (__int128)rounded;
}

static int32_t probe_scaled_divide(int64_t numerator, int64_t denominator)
{
    bool negative;
    unsigned __int128 magnitude;
    unsigned __int128 divisor;
    unsigned __int128 quotient;

    if (denominator == 0) {
        return 0;
    }
    negative = (numerator < 0) != (denominator < 0);
    magnitude = probe_abs_s128(numerator);
    divisor = probe_abs_s128(denominator);
    quotient = ((magnitude << 12u) + (divisor >> 1u)) / divisor;
    if (!negative) {
        return quotient > INT32_MAX ? INT32_MAX : (int32_t)quotient;
    }
    if (quotient >= (unsigned __int128)INT32_MAX + 1u) {
        return INT32_MIN;
    }
    return -(int32_t)quotient;
}

static struct probe_plane_coefficients probe_make_varying_plane(
    int16_t x0, int16_t y0, int16_t x1, int16_t y1,
    int16_t x2, int16_t y2, int32_t attr0,
    int32_t attr1, int32_t attr2)
{
    struct probe_plane_coefficients result = {0};
    int32_t dx10 = (int32_t)x1 - (int32_t)x0;
    int32_t dy10 = (int32_t)y1 - (int32_t)y0;
    int32_t dx20 = (int32_t)x2 - (int32_t)x0;
    int32_t dy20 = (int32_t)y2 - (int32_t)y0;
    int32_t da10 = (int32_t)((uint32_t)attr1 - (uint32_t)attr0);
    int32_t da20 = (int32_t)((uint32_t)attr2 - (uint32_t)attr0);
    int64_t denominator =
        (int64_t)dx10 * dy20 - (int64_t)dx20 * dy10;
    int64_t dx_numerator =
        (int64_t)da10 * dy20 - (int64_t)da20 * dy10;
    int64_t dy_numerator =
        (int64_t)dx10 * da20 - (int64_t)dx20 * da10;
    __int128 c_subpixel;
    __int128 center_bias;

    if (denominator == 0) {
        return result;
    }
    result.dx = probe_scaled_divide(dx_numerator, denominator);
    result.dy = probe_scaled_divide(dy_numerator, denominator);
    c_subpixel = ((__int128)attr0 << 12u) -
        (__int128)result.dx * x0 - (__int128)result.dy * y0;
    center_bias = probe_round_shift(
        (__int128)result.dx + result.dy, 1u);
    result.c = probe_clamp_s128(
        probe_round_shift(c_subpixel, 4u) + center_bias);
    return result;
}

static int32_t scene_depth_coord(float value)
{
    double scaled = (double)value * (double)MYGPU_DEPTH_SCALE;

    if (scaled < (double)INT32_MIN) {
        return INT32_MIN;
    }
    if (scaled > (double)INT32_MAX) {
        return INT32_MAX;
    }
    return (int32_t)llround(scaled);
}

static uint16_t scene_tex_coord(float value, enum mygpu_texture_wrap wrap)
{
    float wrapped;

    if (wrap == MYGPU_REPEAT && value >= 0.0f && value <= 1.0f) {
        wrapped = value;
    } else if (wrap == MYGPU_REPEAT) {
        wrapped = value - floorf(value);
        if (wrapped < 0.0f) {
            wrapped += 1.0f;
        }
    } else if (value < 0.0f) {
        wrapped = 0.0f;
    } else if (value > 1.0f) {
        wrapped = 1.0f;
    } else {
        wrapped = value;
    }
    return (uint16_t)lrintf(wrapped * 65535.0f);
}

static uint8_t modulate_channel(uint8_t channel, uint8_t scale)
{
    return (uint8_t)(((uint32_t)channel * (uint32_t)scale + 127u) / 255u);
}

static uint8_t saturating_add_channel(uint8_t a, uint8_t b)
{
    unsigned sum = (unsigned)a + (unsigned)b;

    return (uint8_t)(sum > 255u ? 255u : sum);
}

static unsigned compare_func_code(enum mygpu_compare_func func)
{
    return (unsigned)func - (unsigned)MYGPU_NEVER;
}

static unsigned texture_env_code(enum mygpu_texture_env_mode mode)
{
    switch (mode) {
    case MYGPU_REPLACE:
        return MYGPU_TEX_ENV_REPLACE;
    case MYGPU_MODULATE:
        return MYGPU_TEX_ENV_MODULATE;
    case MYGPU_DECAL:
        return MYGPU_TEX_ENV_DECAL;
    case MYGPU_TEXTURE_ENV_BLEND:
        return MYGPU_TEX_ENV_BLEND;
    }
    return MYGPU_TEX_ENV_MODULATE;
}

static uint32_t pipeline_state_word(const struct mygpu_pipeline *p)
{
    uint32_t state = 0;

    if (p->depth_test_enabled) {
        state |= MYGPU_PIPELINE_DEPTH_TEST_ENABLE;
    }
    if (p->depth_write_enabled) {
        state |= MYGPU_PIPELINE_DEPTH_WRITE_ENABLE;
    }
    if (p->alpha_test_enabled) {
        state |= MYGPU_PIPELINE_ALPHA_TEST_ENABLE;
    }
    if (p->blend_enabled) {
        state |= MYGPU_PIPELINE_BLEND_ENABLE;
    }
    state |= compare_func_code(p->depth_func) <<
        MYGPU_PIPELINE_DEPTH_FUNC_SHIFT;
    state |= compare_func_code(p->alpha_func) <<
        MYGPU_PIPELINE_ALPHA_FUNC_SHIFT;
    state |= texture_env_code(p->texture_env_mode) <<
        MYGPU_PIPELINE_TEX_ENV_SHIFT;
    state |= (uint32_t)p->blend_mode << MYGPU_PIPELINE_BLEND_MODE_SHIFT;
    state |= (uint32_t)p->alpha_ref << MYGPU_PIPELINE_ALPHA_REF_SHIFT;
    return state;
}

static bool compare_u8(enum mygpu_compare_func func, uint8_t lhs, uint8_t rhs)
{
    switch (func) {
    case MYGPU_NEVER:
        return false;
    case MYGPU_LESS:
        return lhs < rhs;
    case MYGPU_EQUAL:
        return lhs == rhs;
    case MYGPU_LEQUAL:
        return lhs <= rhs;
    case MYGPU_GREATER:
        return lhs > rhs;
    case MYGPU_NOTEQUAL:
        return lhs != rhs;
    case MYGPU_GEQUAL:
        return lhs >= rhs;
    case MYGPU_ALWAYS:
        return true;
    }
    return false;
}

static bool compare_depth(enum mygpu_compare_func func, float lhs, float rhs)
{
    switch (func) {
    case MYGPU_NEVER:
        return false;
    case MYGPU_LESS:
        return lhs < rhs;
    case MYGPU_EQUAL:
        return lhs == rhs;
    case MYGPU_LEQUAL:
        return lhs <= rhs;
    case MYGPU_GREATER:
        return lhs > rhs;
    case MYGPU_NOTEQUAL:
        return lhs != rhs;
    case MYGPU_GEQUAL:
        return lhs >= rhs;
    case MYGPU_ALWAYS:
        return true;
    }
    return false;
}

static uint32_t combine_texture(uint32_t primary, uint32_t texel,
                                enum mygpu_texture_env_mode mode)
{
    uint8_t pa = (uint8_t)(primary >> 24);
    uint8_t pr = (uint8_t)(primary >> 16);
    uint8_t pg = (uint8_t)(primary >> 8);
    uint8_t pb = (uint8_t)primary;
    uint8_t ta = (uint8_t)(texel >> 24);
    uint8_t tr = (uint8_t)(texel >> 16);
    uint8_t tg = (uint8_t)(texel >> 8);
    uint8_t tb = (uint8_t)texel;
    uint8_t a;
    uint8_t r;
    uint8_t g;
    uint8_t b;

    switch (mode) {
    case MYGPU_REPLACE:
        return texel;
    case MYGPU_DECAL:
        a = pa;
        r = saturating_add_channel(modulate_channel(tr, ta),
                                   modulate_channel(pr, 255u - ta));
        g = saturating_add_channel(modulate_channel(tg, ta),
                                   modulate_channel(pg, 255u - ta));
        b = saturating_add_channel(modulate_channel(tb, ta),
                                   modulate_channel(pb, 255u - ta));
        break;
    case MYGPU_TEXTURE_ENV_BLEND:
        a = modulate_channel(pa, ta);
        r = modulate_channel(pr, 255u - tr);
        g = modulate_channel(pg, 255u - tg);
        b = modulate_channel(pb, 255u - tb);
        break;
    case MYGPU_MODULATE:
    default:
        a = modulate_channel(pa, ta);
        r = modulate_channel(pr, tr);
        g = modulate_channel(pg, tg);
        b = modulate_channel(pb, tb);
        break;
    }
    return ((uint32_t)a << 24) | ((uint32_t)r << 16) |
           ((uint32_t)g << 8) | b;
}

static uint32_t blend_pixel(uint32_t src, uint32_t dst,
                            enum mygpu_pipeline_blend_mode mode)
{
    uint8_t sa = (uint8_t)(src >> 24);
    uint8_t sr = (uint8_t)(src >> 16);
    uint8_t sg = (uint8_t)(src >> 8);
    uint8_t sb = (uint8_t)src;
    uint8_t dr = (uint8_t)(dst >> 16);
    uint8_t dg = (uint8_t)(dst >> 8);
    uint8_t db = (uint8_t)dst;
    uint8_t r;
    uint8_t g;
    uint8_t b;

    switch (mode) {
    case MYGPU_BLEND_MODE_ADD:
        r = saturating_add_channel(sr, dr);
        g = saturating_add_channel(sg, dg);
        b = saturating_add_channel(sb, db);
        break;
    case MYGPU_BLEND_MODE_LIGHTMAP:
        r = modulate_channel(dr, 255u - sr);
        g = modulate_channel(dg, 255u - sg);
        b = modulate_channel(db, 255u - sb);
        break;
    case MYGPU_BLEND_MODE_DST_COLOR:
        r = saturating_add_channel(modulate_channel(sr, dr),
                                   modulate_channel(dr, 255u - sa));
        g = saturating_add_channel(modulate_channel(sg, dg),
                                   modulate_channel(dg, 255u - sa));
        b = saturating_add_channel(modulate_channel(sb, db),
                                   modulate_channel(db, 255u - sa));
        break;
    case MYGPU_BLEND_MODE_SRC_ALPHA:
    default:
        r = saturating_add_channel(modulate_channel(sr, sa),
                                   modulate_channel(dr, 255u - sa));
        g = saturating_add_channel(modulate_channel(sg, sa),
                                   modulate_channel(dg, 255u - sa));
        b = saturating_add_channel(modulate_channel(sb, sa),
                                   modulate_channel(db, 255u - sa));
        break;
    }
    return 0xff000000u | ((uint32_t)r << 16) |
           ((uint32_t)g << 8) | b;
}

static void texture_object_set_defaults(struct texture_object *texture,
                                        uint32_t name)
{
    memset(texture, 0, sizeof(*texture));
    texture->allocated = true;
    texture->name = name;
    texture->min_filter = MYGPU_NEAREST_MIPMAP_LINEAR;
    texture->mag_filter = MYGPU_LINEAR;
    texture->wrap_s = MYGPU_REPEAT;
    texture->wrap_t = MYGPU_REPEAT;
    texture->transparent_index = -1;
}

static void texture_object_release(struct texture_object *texture)
{
    if (!texture) {
        return;
    }
    for (uint32_t level = 0; level < MYGPU_TEXTURE_MAX_MIP_LEVELS;
        ++level) {
        free(texture->levels[level].pixels);
        free(texture->levels[level].indices);
    }
    memset(texture, 0, sizeof(*texture));
}

static int texture_slot_by_name(const struct mygpu_pipeline *p,
                                uint32_t name)
{
    if (!p || !p->texture_objects) {
        return -1;
    }
    if (name == 0) {
        return 0;
    }
    for (uint32_t slot = 1; slot < MYGPU_TEXTURE_SLOT_COUNT; ++slot) {
        if (p->texture_objects[slot].allocated &&
            p->texture_objects[slot].name == name) {
            return (int)slot;
        }
    }
    return -1;
}

static int texture_allocate_slot(struct mygpu_pipeline *p, uint32_t name)
{
    int existing;

    if (!p || !p->texture_objects || name == 0) {
        errno = EINVAL;
        return -1;
    }
    existing = texture_slot_by_name(p, name);
    if (existing >= 0) {
        return existing;
    }
    for (uint32_t slot = 1; slot < MYGPU_TEXTURE_SLOT_COUNT; ++slot) {
        if (!p->texture_objects[slot].allocated) {
            texture_object_set_defaults(&p->texture_objects[slot], name);
            return (int)slot;
        }
    }
    errno = ENOSPC;
    return -1;
}

static struct texture_object *bound_texture(struct mygpu_pipeline *p)
{
    if (!p || !p->texture_objects ||
        p->bound_texture_slot >= MYGPU_TEXTURE_SLOT_COUNT) {
        return NULL;
    }
    return &p->texture_objects[p->bound_texture_slot];
}

static const struct texture_object *texture_by_slot(
    const struct mygpu_pipeline *p, uint16_t slot)
{
    if (!p || !p->texture_objects || slot >= MYGPU_TEXTURE_SLOT_COUNT ||
        !p->texture_objects[slot].allocated) {
        return NULL;
    }
    return &p->texture_objects[slot];
}

static uint32_t next_mip_dimension(uint32_t value)
{
    return value > 1u ? value / 2u : 1u;
}

static uint32_t texture_full_mip_count(uint32_t width, uint32_t height)
{
    uint32_t count = 0;

    while (width != 0 && height != 0 &&
           count < MYGPU_TEXTURE_MAX_MIP_LEVELS) {
        count++;
        if (width == 1u && height == 1u) {
            break;
        }
        width = next_mip_dimension(width);
        height = next_mip_dimension(height);
    }
    return count;
}

static bool filter_uses_mipmaps(enum mygpu_texture_filter filter)
{
    return filter == MYGPU_NEAREST_MIPMAP_NEAREST ||
           filter == MYGPU_LINEAR_MIPMAP_NEAREST ||
           filter == MYGPU_NEAREST_MIPMAP_LINEAR ||
           filter == MYGPU_LINEAR_MIPMAP_LINEAR;
}

static bool filter_is_linear(enum mygpu_texture_filter filter)
{
    return filter == MYGPU_LINEAR ||
           filter == MYGPU_LINEAR_MIPMAP_NEAREST ||
           filter == MYGPU_LINEAR_MIPMAP_LINEAR;
}

static bool filter_blends_mips(enum mygpu_texture_filter filter)
{
    return filter == MYGPU_NEAREST_MIPMAP_LINEAR ||
           filter == MYGPU_LINEAR_MIPMAP_LINEAR;
}

static uint8_t texture_filter_debug_code(enum mygpu_texture_filter filter)
{
    switch (filter) {
    case MYGPU_NEAREST:
        return MYGPU_TEXTURE_FILTER_NEAREST;
    case MYGPU_LINEAR:
        return MYGPU_TEXTURE_FILTER_LINEAR;
    case MYGPU_NEAREST_MIPMAP_NEAREST:
        return MYGPU_TEXTURE_FILTER_NEAREST_MIPMAP_NEAREST;
    case MYGPU_LINEAR_MIPMAP_NEAREST:
        return MYGPU_TEXTURE_FILTER_LINEAR_MIPMAP_NEAREST;
    case MYGPU_NEAREST_MIPMAP_LINEAR:
        return MYGPU_TEXTURE_FILTER_NEAREST_MIPMAP_LINEAR;
    case MYGPU_LINEAR_MIPMAP_LINEAR:
        return MYGPU_TEXTURE_FILTER_LINEAR_MIPMAP_LINEAR;
    default:
        return UINT8_MAX;
    }
}

static int build_inverse_palette(struct mygpu_pipeline *p,
                                 const struct texture_object *texture)
{
    if (p->inverse_palette_valid &&
        p->inverse_palette_key == texture->palette_key) {
        return 0;
    }

    for (uint32_t value = 0; value < 32768u; ++value) {
        int r = (int)(((value >> 10) & 31u) * 255u / 31u);
        int g = (int)(((value >> 5) & 31u) * 255u / 31u);
        int b = (int)((value & 31u) * 255u / 31u);
        uint32_t best_distance = UINT32_MAX;
        uint8_t best_index = 0;

        for (uint32_t index = 0; index < 256u; ++index) {
            uint32_t color = texture->palette[index];
            int dr;
            int dg;
            int db;
            uint32_t distance;

            if (((color >> 24) & 0xffu) < 128u) {
                continue;
            }
            dr = r - (int)((color >> 16) & 0xffu);
            dg = g - (int)((color >> 8) & 0xffu);
            db = b - (int)(color & 0xffu);
            distance = (uint32_t)(dr * dr + dg * dg + db * db);
            if (distance < best_distance) {
                best_distance = distance;
                best_index = (uint8_t)index;
            }
        }
        p->inverse_palette[value] = best_index;
    }
    p->inverse_palette_key = texture->palette_key;
    p->inverse_palette_valid = true;
    return 0;
}

static int build_texture_mip_level(struct mygpu_pipeline *p,
                                   const struct texture_object *texture,
                                   const struct texture_level *src,
                                   struct texture_level *dst)
{
    uint32_t width;
    uint32_t height;
    uint32_t *pixels;
    uint8_t *indices = NULL;

    if (!p || !texture || !src || !src->pixels || src->width == 0 ||
        src->height == 0 || !dst ||
        (texture->indexed && !src->indices)) {
        errno = EINVAL;
        return -1;
    }
    width = next_mip_dimension(src->width);
    height = next_mip_dimension(src->height);
    if ((size_t)width > SIZE_MAX / height / sizeof(*pixels)) {
        errno = EFBIG;
        return -1;
    }
    pixels = malloc((size_t)width * height * sizeof(*pixels));
    if (!pixels) {
        errno = ENOMEM;
        return -1;
    }
    if (texture->indexed) {
        indices = malloc((size_t)width * height);
        if (!indices) {
            free(pixels);
            errno = ENOMEM;
            return -1;
        }
        if (build_inverse_palette(p, texture) != 0) {
            free(indices);
            free(pixels);
            return -1;
        }
    }

    for (uint32_t y = 0; y < height; ++y) {
        for (uint32_t x = 0; x < width; ++x) {
            uint32_t sums[4] = {0};
            uint32_t samples = 0;

            for (uint32_t oy = 0; oy < 2u; ++oy) {
                uint32_t sy = y * 2u + oy;

                if (sy >= src->height) {
                    continue;
                }
                for (uint32_t ox = 0; ox < 2u; ++ox) {
                    uint32_t sx = x * 2u + ox;
                    uint32_t texel;

                    if (sx >= src->width) {
                        continue;
                    }
                    texel = src->pixels[(size_t)sy * src->width + sx];
                    sums[0] += (texel >> 24) & 0xffu;
                    sums[1] += (texel >> 16) & 0xffu;
                    sums[2] += (texel >> 8) & 0xffu;
                    sums[3] += texel & 0xffu;
                    samples++;
                }
            }
            pixels[(size_t)y * width + x] =
                (((sums[0] + samples / 2u) / samples) << 24) |
                (((sums[1] + samples / 2u) / samples) << 16) |
                (((sums[2] + samples / 2u) / samples) << 8) |
                ((sums[3] + samples / 2u) / samples);
            if (texture->indexed) {
                uint32_t averaged = pixels[(size_t)y * width + x];
                uint8_t index;

                if (((averaged >> 24) & 0xffu) < 128u &&
                    texture->transparent_index >= 0) {
                    index = (uint8_t)texture->transparent_index;
                } else {
                    uint32_t rgb555 =
                        (((averaged >> 19) & 31u) << 10) |
                        (((averaged >> 11) & 31u) << 5) |
                        ((averaged >> 3) & 31u);
                    index = p->inverse_palette[rgb555];
                }
                indices[(size_t)y * width + x] = index;
                pixels[(size_t)y * width + x] = texture->palette[index];
            }
        }
    }

    free(dst->pixels);
    free(dst->indices);
    dst->pixels = pixels;
    dst->indices = indices;
    dst->width = width;
    dst->height = height;
    return 0;
}

static int generate_texture_mips(struct mygpu_pipeline *p,
                                 struct texture_object *texture)
{
    uint32_t count;

    if (!p || !texture || !texture->levels[0].pixels) {
        errno = EINVAL;
        return -1;
    }
    count = texture_full_mip_count(texture->levels[0].width,
                                   texture->levels[0].height);
    for (uint32_t level = 1; level < count; ++level) {
        if (build_texture_mip_level(p, texture,
                                    &texture->levels[level - 1u],
                                    &texture->levels[level]) != 0) {
            return -1;
        }
    }
    for (uint32_t level = count; level < MYGPU_TEXTURE_MAX_MIP_LEVELS;
         ++level) {
        free(texture->levels[level].pixels);
        free(texture->levels[level].indices);
        memset(&texture->levels[level], 0, sizeof(texture->levels[level]));
    }
    return 0;
}

static int ensure_texture_mips(struct mygpu_pipeline *p,
                               struct texture_object *texture)
{
    uint32_t count;

    if (!p || !texture || !texture->levels[0].pixels) {
        errno = EINVAL;
        return -1;
    }
    count = texture_full_mip_count(texture->levels[0].width,
                                   texture->levels[0].height);
    for (uint32_t level = 1; level < count; ++level) {
        if (!texture->levels[level].pixels &&
            build_texture_mip_level(p, texture,
                                    &texture->levels[level - 1u],
                                    &texture->levels[level]) != 0) {
            return -1;
        }
    }
    return 0;
}

static void texture_touch(struct mygpu_pipeline *p,
                          struct texture_object *texture)
{
    global_texture_generation++;
    if (global_texture_generation == 0) {
        global_texture_generation = 1;
    }
    p->texture_generation = global_texture_generation;
    texture->generation = global_texture_generation;
}

static float wrap_texture_coord(float value, enum mygpu_texture_wrap wrap)
{
    if (wrap == MYGPU_REPEAT) {
        value -= floorf(value);
        return value < 0.0f ? value + 1.0f : value;
    }
    if (value < 0.0f) {
        return 0.0f;
    }
    if (value > 1.0f) {
        return 1.0f;
    }
    return value;
}

static uint32_t wrap_texel_index(int value, uint32_t size,
                                 enum mygpu_texture_wrap wrap)
{
    if (wrap == MYGPU_REPEAT) {
        int wrapped = value % (int)size;

        if (wrapped < 0) {
            wrapped += (int)size;
        }
        return (uint32_t)wrapped;
    }
    if (value < 0) {
        return 0;
    }
    if ((uint32_t)value >= size) {
        return size - 1u;
    }
    return (uint32_t)value;
}

static uint32_t lerp_texel(uint32_t a, uint32_t b, float t)
{
    uint32_t out = 0;

    for (unsigned shift = 0; shift < 32; shift += 8) {
        float av = (float)((a >> shift) & 0xffu);
        float bv = (float)((b >> shift) & 0xffu);
        uint32_t value = (uint32_t)lrintf(av + (bv - av) * t);

        if (value > 255u) {
            value = 255u;
        }
        out |= value << shift;
    }
    return out;
}

static uint32_t sample_texture_level(const struct texture_object *texture,
                                     uint32_t level, float u, float v,
                                     bool linear)
{
    const struct texture_level *image;
    uint32_t max_level;

    if (!texture || !texture->levels[0].pixels) {
        return 0xffffffffu;
    }
    max_level = texture_full_mip_count(texture->levels[0].width,
                                       texture->levels[0].height) - 1u;
    if (level > max_level) {
        level = max_level;
    }
    while (level != 0 && !texture->levels[level].pixels) {
        level--;
    }
    image = &texture->levels[level];
    u = wrap_texture_coord(u, texture->wrap_s);
    v = wrap_texture_coord(v, texture->wrap_t);

    if (!linear) {
        uint32_t x = (uint32_t)floorf(u * (float)image->width);
        uint32_t y = (uint32_t)floorf(v * (float)image->height);

        if (x >= image->width) {
            x = image->width - 1u;
        }
        if (y >= image->height) {
            y = image->height - 1u;
        }
        return image->pixels[(size_t)y * image->width + x];
    }

    {
        float fx = u * (float)image->width - 0.5f;
        float fy = v * (float)image->height - 0.5f;
        int x0 = (int)floorf(fx);
        int y0 = (int)floorf(fy);
        float tx = fx - floorf(fx);
        float ty = fy - floorf(fy);
        uint32_t ix0 = wrap_texel_index(x0, image->width, texture->wrap_s);
        uint32_t ix1 = wrap_texel_index(x0 + 1, image->width,
                                        texture->wrap_s);
        uint32_t iy0 = wrap_texel_index(y0, image->height, texture->wrap_t);
        uint32_t iy1 = wrap_texel_index(y0 + 1, image->height,
                                        texture->wrap_t);
        uint32_t top = lerp_texel(
            image->pixels[(size_t)iy0 * image->width + ix0],
            image->pixels[(size_t)iy0 * image->width + ix1], tx);
        uint32_t bottom = lerp_texel(
            image->pixels[(size_t)iy1 * image->width + ix0],
            image->pixels[(size_t)iy1 * image->width + ix1], tx);

        return lerp_texel(top, bottom, ty);
    }
}

static uint32_t sample_texture(const struct mygpu_pipeline *p,
                               uint16_t texture_slot, float u, float v,
                               float lod, struct texture_sample_debug *debug)
{
    const struct texture_object *texture = texture_by_slot(p, texture_slot);
    enum mygpu_texture_filter filter;
    uint32_t texel;
    uint32_t level = 0;
    uint32_t next_level = 0;
    uint32_t max_level;
    float level_fraction = 0.0f;
    bool magnification;

    if (debug) {
        memset(debug, 0, sizeof(*debug));
    }
    if (!texture || !texture->levels[0].pixels) {
        return 0xffffffffu;
    }
    max_level = texture_full_mip_count(texture->levels[0].width,
                                       texture->levels[0].height) - 1u;
    magnification = lod <= 0.0f;
    filter = magnification ? texture->mag_filter : texture->min_filter;
    if (filter_uses_mipmaps(filter) && lod > 0.0f) {
        float clamped_lod = lod;

        if (clamped_lod < 0.0f) {
            clamped_lod = 0.0f;
        }
        if (filter_blends_mips(filter)) {
            level = (uint32_t)floorf(clamped_lod);
            level_fraction = clamped_lod - floorf(clamped_lod);
        } else {
            level = (uint32_t)floorf(clamped_lod + 0.5f);
        }
    }
    if (level > max_level) {
        level = max_level;
    }
    next_level = level;
    if (filter_blends_mips(filter) && level < max_level) {
        next_level = level + 1u;
    }
    texel = sample_texture_level(texture, level, u, v,
                                 filter_is_linear(filter));
    if (filter_blends_mips(filter) && level_fraction > 0.0f &&
        next_level != level) {
        uint32_t next = sample_texture_level(texture, next_level, u, v,
                                             filter_is_linear(filter));
        texel = lerp_texel(texel, next, level_fraction);
    }
    if (debug) {
        unsigned fraction = (unsigned)floorf(level_fraction * 256.0f);

        if (fraction > UINT8_MAX) {
            fraction = UINT8_MAX;
        }
        debug->valid = true;
        debug->linear = filter_is_linear(filter);
        debug->mip_blend = filter_blends_mips(filter) &&
                           next_level != level;
        debug->magnification = magnification;
        debug->mip0 = (uint8_t)level;
        debug->mip1 = (uint8_t)next_level;
        debug->lod_fraction = (uint8_t)fraction;
        debug->min_filter = texture_filter_debug_code(texture->min_filter);
    }
    return texel;
}

static bool ensure_depth(struct mygpu_pipeline *p)
{
    size_t count;
    float *depth;

    if (p->fb.width <= 0 || p->fb.height <= 0) {
        return false;
    }

    count = (size_t)p->fb.width * (size_t)p->fb.height;
    if (count == p->depth_count && p->depth) {
        return true;
    }

    depth = realloc(p->depth, count * sizeof(*depth));
    if (!depth) {
        return false;
    }

    p->depth = depth;
    p->depth_count = count;
    return true;
}

struct mygpu_pipeline *mygpu_pipeline_create(int width, int height)
{
    struct mygpu_pipeline *p = calloc(1, sizeof(*p));

    if (!p) {
        return NULL;
    }

    p->fb.width = width;
    p->fb.height = height;
    p->viewport_x = 0;
    p->viewport_y = 0;
    p->viewport_w = width;
    p->viewport_h = height;
    p->clear_pixel = xrgb(32, 32, 32);
    p->current_color = xrgb(255, 255, 255);
    p->depth_test_enabled = true;
    p->depth_write_enabled = true;
    p->depth_func = MYGPU_LESS;
    p->alpha_func = MYGPU_ALWAYS;
    p->texture_env_mode = MYGPU_MODULATE;
    p->blend_mode = MYGPU_BLEND_MODE_SRC_ALPHA;
    p->depth_range_near = 0.0f;
    p->depth_range_far = 1.0f;
    p->texture_objects = calloc(MYGPU_TEXTURE_SLOT_COUNT,
                                sizeof(*p->texture_objects));
    if (!p->texture_objects) {
        free(p);
        return NULL;
    }
    texture_object_set_defaults(&p->texture_objects[0], 0);
    p->bound_texture_slot = 0;
    p->next_texture_name = 1;
    p->texture_generation = 1;
    mat_identity(&p->modelview);
    mat_identity(&p->projection);
    p->matrix_mode = MYGPU_MODELVIEW;
    return p;
}

void mygpu_pipeline_destroy(struct mygpu_pipeline *p)
{
    if (!p) {
        return;
    }
    if (p->geometry_trace) {
        (void)mygpu_geometry_trace_writer_close(p->geometry_trace);
    }
    free(p->depth);
    if (p->texture_objects) {
        for (uint32_t slot = 0; slot < MYGPU_TEXTURE_SLOT_COUNT; ++slot) {
            texture_object_release(&p->texture_objects[slot]);
        }
    }
    free(p->texture_objects);
    free(p->modelview_stack.entries);
    free(p->projection_stack.entries);
    free(p);
}

int mygpu_pipeline_begin_geometry_trace(struct mygpu_pipeline *p,
                                        const char *path)
{
    return mygpu_pipeline_begin_geometry_trace_scaled(p, path, 1u);
}

int mygpu_pipeline_begin_geometry_trace_scaled(struct mygpu_pipeline *p,
                                               const char *path,
                                               unsigned render_scale)
{
    if (!p || p->geometry_trace || !path || !path[0] ||
        p->fb.width <= 0 || p->fb.height <= 0) {
        errno = EINVAL;
        return -1;
    }
    return mygpu_geometry_trace_writer_open_scaled(
        &p->geometry_trace, path, MYGPU_GEOMETRY_TRACE_SOFTWARE,
        (uint32_t)p->fb.width, (uint32_t)p->fb.height, render_scale, 0);
}

int mygpu_pipeline_end_geometry_trace(struct mygpu_pipeline *p)
{
    struct mygpu_geometry_trace_writer *writer;

    if (!p || !p->geometry_trace) {
        errno = EINVAL;
        return -1;
    }
    writer = p->geometry_trace;
    p->geometry_trace = NULL;
    return mygpu_geometry_trace_writer_close(writer);
}

void mygpu_pipeline_bind_framebuffer(struct mygpu_pipeline *p,
                                     const struct mygpu_framebuffer *fb)
{
    if (!p || !fb) {
        return;
    }

    p->fb = *fb;
    if (p->viewport_w <= 0 || p->viewport_h <= 0 ||
        p->viewport_w > fb->width || p->viewport_h > fb->height) {
        p->viewport_x = 0;
        p->viewport_y = 0;
        p->viewport_w = fb->width;
        p->viewport_h = fb->height;
    }
    ensure_depth(p);
}

void mygpu_viewport(struct mygpu_pipeline *p, int x, int y,
                    int width, int height)
{
    if (!p) {
        return;
    }
    p->viewport_x = x;
    p->viewport_y = y;
    p->viewport_w = width;
    p->viewport_h = height;
}

void mygpu_clear_color(struct mygpu_pipeline *p,
                       uint8_t r, uint8_t g, uint8_t b)
{
    if (!p) {
        return;
    }
    p->clear_pixel = xrgb(r, g, b);
}

void mygpu_clear_buffers(struct mygpu_pipeline *p,
                         bool color, bool depth)
{
    if (!p || (!color && !depth)) {
        return;
    }

    if (p->capture_scene) {
        if (color) {
            p->capture_scene->clear_color = p->clear_pixel;
        }
        return;
    }

    if (color && p->fb.pixels && p->fb.width > 0 && p->fb.height > 0) {
        for (int y = 0; y < p->fb.height; ++y) {
            uint32_t *row = (uint32_t *)((uint8_t *)p->fb.pixels +
                                         (size_t)y * p->fb.stride);
            for (int x = 0; x < p->fb.width; ++x) {
                row[x] = p->clear_pixel;
            }
        }
    }

    if (depth && ensure_depth(p)) {
        for (size_t i = 0; i < p->depth_count; ++i) {
            p->depth[i] = FLT_MAX;
        }
    }
}

void mygpu_clear(struct mygpu_pipeline *p)
{
    mygpu_clear_buffers(p, true, true);
}

void mygpu_matrix_mode(struct mygpu_pipeline *p, enum mygpu_matrix_mode mode)
{
    if (!p || (mode != MYGPU_MODELVIEW && mode != MYGPU_PROJECTION)) {
        return;
    }
    p->matrix_mode = mode;
}

void mygpu_load_identity(struct mygpu_pipeline *p)
{
    if (!p) {
        return;
    }
    mat_identity(current_matrix(p));
}

void mygpu_push_matrix(struct mygpu_pipeline *p)
{
    struct mat4_stack *stack;
    struct mat4 *entries;
    size_t capacity;

    if (!p) {
        return;
    }

    stack = current_matrix_stack(p);
    if (stack->count == stack->capacity) {
        capacity = stack->capacity ? stack->capacity * 2u : 8u;
        if (capacity < stack->capacity ||
            capacity > SIZE_MAX / sizeof(*entries)) {
            return;
        }
        entries = realloc(stack->entries, capacity * sizeof(*entries));
        if (!entries) {
            return;
        }
        stack->entries = entries;
        stack->capacity = capacity;
    }

    stack->entries[stack->count++] = *current_matrix(p);
}

void mygpu_pop_matrix(struct mygpu_pipeline *p)
{
    struct mat4_stack *stack;

    if (!p) {
        return;
    }

    stack = current_matrix_stack(p);
    if (stack->count == 0u) {
        return;
    }
    *current_matrix(p) = stack->entries[--stack->count];
}

void mygpu_load_matrixf(struct mygpu_pipeline *p, const float values[16])
{
    struct mat4 *matrix;

    if (!p || !values) {
        return;
    }

    matrix = current_matrix(p);
    for (int row = 0; row < 4; ++row) {
        for (int col = 0; col < 4; ++col) {
            matrix->m[row * 4 + col] = values[col * 4 + row];
        }
    }
}

void mygpu_get_floatv(const struct mygpu_pipeline *p,
                      enum mygpu_matrix_name name, float values[16])
{
    const struct mat4 *matrix;

    if (!p || !values) {
        return;
    }
    if (name == MYGPU_MODELVIEW_MATRIX) {
        matrix = &p->modelview;
    } else if (name == MYGPU_PROJECTION_MATRIX) {
        matrix = &p->projection;
    } else {
        return;
    }

    for (int row = 0; row < 4; ++row) {
        for (int col = 0; col < 4; ++col) {
            values[col * 4 + row] = matrix->m[row * 4 + col];
        }
    }
}

void mygpu_scalef(struct mygpu_pipeline *p, float x, float y, float z)
{
    struct mat4 m;

    if (!p) {
        return;
    }

    mat_identity(&m);
    m.m[0] = x;
    m.m[5] = y;
    m.m[10] = z;
    post_multiply_current(p, &m);
}

void mygpu_frustum(struct mygpu_pipeline *p,
                   double left, double right, double bottom, double top,
                   double near_z, double far_z)
{
    struct mat4 m;
    double width = right - left;
    double height = top - bottom;
    double depth = far_z - near_z;

    if (!p || width == 0.0 || height == 0.0 || depth == 0.0 ||
        near_z <= 0.0 || far_z <= 0.0) {
        return;
    }

    memset(&m, 0, sizeof(m));
    m.m[0] = (float)((2.0 * near_z) / width);
    m.m[2] = (float)((right + left) / width);
    m.m[5] = (float)((2.0 * near_z) / height);
    m.m[6] = (float)((top + bottom) / height);
    m.m[10] = (float)(-(far_z + near_z) / depth);
    m.m[11] = (float)(-(2.0 * far_z * near_z) / depth);
    m.m[14] = -1.0f;
    post_multiply_current(p, &m);
}

void mygpu_ortho(struct mygpu_pipeline *p,
                 double left, double right, double bottom, double top,
                 double near_z, double far_z)
{
    struct mat4 m;
    double width = right - left;
    double height = top - bottom;
    double depth = far_z - near_z;

    if (!p || width == 0.0 || height == 0.0 || depth == 0.0) {
        return;
    }

    mat_identity(&m);
    m.m[0] = (float)(2.0 / width);
    m.m[3] = (float)(-(right + left) / width);
    m.m[5] = (float)(2.0 / height);
    m.m[7] = (float)(-(top + bottom) / height);
    m.m[10] = (float)(-2.0 / depth);
    m.m[11] = (float)(-(far_z + near_z) / depth);
    post_multiply_current(p, &m);
}

void mygpu_perspective(struct mygpu_pipeline *p, float fovy_degrees,
                       float aspect, float near_z, float far_z)
{
    struct mat4 m;
    float f;

    if (!p || aspect <= 0.0f || near_z <= 0.0f || far_z <= near_z) {
        return;
    }

    f = 1.0f / tanf((fovy_degrees * MYGPU_PI / 180.0f) * 0.5f);
    memset(&m, 0, sizeof(m));
    m.m[0] = f / aspect;
    m.m[5] = f;
    m.m[10] = (far_z + near_z) / (near_z - far_z);
    m.m[11] = (2.0f * far_z * near_z) / (near_z - far_z);
    m.m[14] = -1.0f;
    post_multiply_current(p, &m);
}

void mygpu_look_at(struct mygpu_pipeline *p,
                   float eye_x, float eye_y, float eye_z,
                   float center_x, float center_y, float center_z,
                   float up_x, float up_y, float up_z)
{
    struct mat4 m;
    float fx = center_x - eye_x;
    float fy = center_y - eye_y;
    float fz = center_z - eye_z;
    float sx;
    float sy;
    float sz;
    float ux;
    float uy;
    float uz;

    if (!p) {
        return;
    }

    vec3_normalize(&fx, &fy, &fz);
    vec3_normalize(&up_x, &up_y, &up_z);
    vec3_cross(fx, fy, fz, up_x, up_y, up_z, &sx, &sy, &sz);
    vec3_normalize(&sx, &sy, &sz);
    vec3_cross(sx, sy, sz, fx, fy, fz, &ux, &uy, &uz);

    mat_identity(&m);
    m.m[0] = sx;
    m.m[1] = sy;
    m.m[2] = sz;
    m.m[3] = -vec3_dot(sx, sy, sz, eye_x, eye_y, eye_z);
    m.m[4] = ux;
    m.m[5] = uy;
    m.m[6] = uz;
    m.m[7] = -vec3_dot(ux, uy, uz, eye_x, eye_y, eye_z);
    m.m[8] = -fx;
    m.m[9] = -fy;
    m.m[10] = -fz;
    m.m[11] = vec3_dot(fx, fy, fz, eye_x, eye_y, eye_z);
    post_multiply_current(p, &m);
}

void mygpu_translatef(struct mygpu_pipeline *p, float x, float y, float z)
{
    struct mat4 m;

    if (!p) {
        return;
    }

    mat_identity(&m);
    m.m[3] = x;
    m.m[7] = y;
    m.m[11] = z;
    post_multiply_current(p, &m);
}

void mygpu_rotatef(struct mygpu_pipeline *p, float degrees,
                   float x, float y, float z)
{
    struct mat4 m;
    float radians = degrees * MYGPU_PI / 180.0f;
    float c = cosf(radians);
    float s = sinf(radians);
    float t = 1.0f - c;

    if (!p) {
        return;
    }

    vec3_normalize(&x, &y, &z);
    mat_identity(&m);
    m.m[0] = t * x * x + c;
    m.m[1] = t * x * y - s * z;
    m.m[2] = t * x * z + s * y;
    m.m[4] = t * x * y + s * z;
    m.m[5] = t * y * y + c;
    m.m[6] = t * y * z - s * x;
    m.m[8] = t * x * z - s * y;
    m.m[9] = t * y * z + s * x;
    m.m[10] = t * z * z + c;
    post_multiply_current(p, &m);
}

static float edgef(float ax, float ay, float bx, float by,
                   float px, float py)
{
    return (px - ax) * (by - ay) - (py - ay) * (bx - ax);
}

static struct clip_vertex transform_clip_vertex(
    const struct mygpu_pipeline *p, const struct vertex_in *v)
{
    struct clip_vertex out = {0};
    float object[4] = {v->x, v->y, v->z, 1.0f};
    float eye[4];
    float clip[4];

    out.color = v->color;
    out.u = v->u;
    out.v = v->v;
    out.texture_enabled = v->texture_enabled;
    out.texture_slot = v->texture_slot;
    mat_apply(&p->modelview, object, eye);
    mat_apply(&p->projection, eye, clip);
    out.x = clip[0];
    out.y = clip[1];
    out.z = clip[2];
    out.w = clip[3];
    return out;
}

static float clip_plane_distance(const struct clip_vertex *v,
                                 unsigned int plane)
{
    switch (plane) {
    case 0:
        return v->x + v->w;
    case 1:
        return v->w - v->x;
    case 2:
        return v->y + v->w;
    case 3:
        return v->w - v->y;
    case 4:
        return v->z + v->w;
    case 5:
        return v->w - v->z;
    default:
        return -1.0f;
    }
}

static uint32_t lerp_color(uint32_t a, uint32_t b, float t)
{
    uint32_t result = 0;

    for (unsigned int shift = 0; shift < 32; shift += 8) {
        float av = (float)((a >> shift) & 0xffu);
        float bv = (float)((b >> shift) & 0xffu);
        uint32_t channel = (uint32_t)lroundf(av + (bv - av) * t);

        result |= (channel & 0xffu) << shift;
    }
    return result;
}

static uint32_t interpolate_primary_color(uint32_t a, uint32_t b, uint32_t c,
                                           float w0, float w1, float w2)
{
    uint32_t result = 0;

    if (a == b && b == c) return a;
    /* The GROAD vertex format carries RGBA at each vertex. Its documented
     * color planes are affine in screen space; texture UV uses a separate
     * perspective reconstruction. Keep this oracle independent of RTL's
     * fixed-point coefficient rounding. */
    for (unsigned int shift = 0; shift < 32; shift += 8) {
        float value = w0 * (float)((a >> shift) & 0xffu) +
                      w1 * (float)((b >> shift) & 0xffu) +
                      w2 * (float)((c >> shift) & 0xffu);
        uint32_t channel = (uint32_t)clamp_int((int)lroundf(value), 0, 255);

        result |= channel << shift;
    }
    return result;
}

static struct clip_vertex interpolate_clip_vertex(
    const struct clip_vertex *a, const struct clip_vertex *b, float t)
{
    struct clip_vertex out;

    out.x = a->x + (b->x - a->x) * t;
    out.y = a->y + (b->y - a->y) * t;
    out.z = a->z + (b->z - a->z) * t;
    out.w = a->w + (b->w - a->w) * t;
    out.u = a->u + (b->u - a->u) * t;
    out.v = a->v + (b->v - a->v) * t;
    out.color = lerp_color(a->color, b->color, t);
    out.texture_enabled = a->texture_enabled;
    out.texture_slot = a->texture_slot;
    return out;
}

static size_t clip_polygon_against_plane(
    const struct clip_vertex *input, size_t input_count,
    struct clip_vertex *output, unsigned int plane)
{
    const struct clip_vertex *previous;
    float previous_distance;
    bool previous_inside;
    size_t output_count = 0;

    if (input_count == 0u) {
        return 0u;
    }

    previous = &input[input_count - 1u];
    previous_distance = clip_plane_distance(previous, plane);
    previous_inside = previous_distance >= 0.0f;

    for (size_t i = 0; i < input_count; ++i) {
        const struct clip_vertex *current = &input[i];
        float current_distance = clip_plane_distance(current, plane);
        bool current_inside = current_distance >= 0.0f;

        if (current_inside != previous_inside) {
            float denominator = previous_distance - current_distance;
            float t = fabsf(denominator) > MYGPU_CLIP_EPSILON ?
                previous_distance / denominator : 0.0f;

            if (output_count >= MYGPU_CLIP_VERTEX_MAX) {
                return 0u;
            }
            output[output_count++] = interpolate_clip_vertex(
                previous, current, fminf(1.0f, fmaxf(0.0f, t)));
        }
        if (current_inside) {
            if (output_count >= MYGPU_CLIP_VERTEX_MAX) {
                return 0u;
            }
            output[output_count++] = *current;
        }

        previous = current;
        previous_distance = current_distance;
        previous_inside = current_inside;
    }
    return output_count;
}

static struct vertex_out project_clip_vertex(
    const struct mygpu_pipeline *p, const struct clip_vertex *v)
{
    struct vertex_out out = {0};
    float ndc_x;
    float ndc_y;
    float ndc_z;

    out.color = v->color;
    out.u = v->u;
    out.v = v->v;
    out.texture_enabled = v->texture_enabled;
    out.texture_slot = v->texture_slot;

    if (v->w <= MYGPU_CLIP_EPSILON) {
        return out;
    }

    out.inv_w = 1.0f / v->w;
    out.u_over_w = v->u * out.inv_w;
    out.v_over_w = v->v * out.inv_w;
    ndc_x = v->x * out.inv_w;
    ndc_y = v->y * out.inv_w;
    ndc_z = v->z * out.inv_w;

    out.sx = (float)p->viewport_x +
             (ndc_x * 0.5f + 0.5f) * (float)p->viewport_w;
    out.sy = (float)p->viewport_y +
             (0.5f - ndc_y * 0.5f) * (float)p->viewport_h;
    out.depth = (ndc_z * 0.5f + 0.5f) *
        (p->depth_range_far - p->depth_range_near) +
        p->depth_range_near;
    out.valid = true;
    return out;
}

static struct vertex_out transform_vertex(const struct mygpu_pipeline *p,
                                          const struct vertex_in *v)
{
    struct clip_vertex clip = transform_clip_vertex(p, v);

    if (clip_plane_distance(&clip, 0) < -clip.w ||
        clip_plane_distance(&clip, 1) < -clip.w ||
        clip_plane_distance(&clip, 2) < -clip.w ||
        clip_plane_distance(&clip, 3) < -clip.w ||
        clip_plane_distance(&clip, 4) < -clip.w ||
        clip_plane_distance(&clip, 5) < -clip.w) {
        struct vertex_out invalid = {0};

        return invalid;
    }
    return project_clip_vertex(p, &clip);
}

static int capture_triangle(struct mygpu_pipeline *p,
                            const struct vertex_in *ia,
                            const struct vertex_in *ib,
                            const struct vertex_in *ic)
{
    struct mygpu_hw_scene *scene;
    struct vertex_out a;
    struct vertex_out b;
    struct vertex_out c;
    struct mygpu_hw_primitive *prim;
    struct mygpu_hw_triangle *tri;
    const struct texture_object *texture;
    enum mygpu_texture_wrap wrap_s = MYGPU_REPEAT;
    enum mygpu_texture_wrap wrap_t = MYGPU_REPEAT;
    uint32_t base;
    uint32_t index;
    uint32_t pipeline_state;

    if (!p || !p->capture_scene) {
        return 0;
    }

    scene = p->capture_scene;
    texture = texture_by_slot(p, ia->texture_slot);
    if (texture) {
        wrap_s = texture->wrap_s;
        wrap_t = texture->wrap_t;
    }
    a = transform_vertex(p, ia);
    b = transform_vertex(p, ib);
    c = transform_vertex(p, ic);
    if (!a.valid || !b.valid || !c.valid) {
        return 0;
    }

    base = scene->vertex_count;
    index = scene->triangle_count;
    if (mygpu_hw_scene_reserve(scene, base + 3u, index + 1u) != 0) {
        p->capture_failed = true;
        return -1;
    }

    scene->indexed_draw = true;
    scene->vertices[base + 0u].x = scene_screen_coord(a.sx);
    scene->vertices[base + 0u].y = scene_screen_coord(a.sy);
    scene->vertices[base + 0u].z = scene_depth_coord(a.depth);
    scene->vertices[base + 0u].u = scene_tex_coord(a.u, wrap_s);
    scene->vertices[base + 0u].v = scene_tex_coord(a.v, wrap_t);
    scene->vertices[base + 1u].x = scene_screen_coord(b.sx);
    scene->vertices[base + 1u].y = scene_screen_coord(b.sy);
    scene->vertices[base + 1u].z = scene_depth_coord(b.depth);
    scene->vertices[base + 1u].u = scene_tex_coord(b.u, wrap_s);
    scene->vertices[base + 1u].v = scene_tex_coord(b.v, wrap_t);
    scene->vertices[base + 2u].x = scene_screen_coord(c.sx);
    scene->vertices[base + 2u].y = scene_screen_coord(c.sy);
    scene->vertices[base + 2u].z = scene_depth_coord(c.depth);
    scene->vertices[base + 2u].u = scene_tex_coord(c.u, wrap_s);
    scene->vertices[base + 2u].v = scene_tex_coord(c.v, wrap_t);

    prim = &scene->primitives[index];
    pipeline_state = pipeline_state_word(p);
    prim->i0 = (uint16_t)(base + 0u);
    prim->i1 = (uint16_t)(base + 1u);
    prim->i2 = (uint16_t)(base + 2u);
    prim->pipeline_state_low = (uint16_t)pipeline_state;
    prim->color = ia->color;
    prim->flags = (pipeline_state & 0xffff0000u) |
        (ia->texture_enabled ?
        MYGPU_PRIMITIVE_FLAG_TEXTURE0 |
            ((uint32_t)ia->texture_slot <<
             MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT) : 0u);
    scene->texture_enabled = scene->texture_enabled || ia->texture_enabled;

    tri = &scene->triangles[index];
    tri->x0 = scene->vertices[base + 0u].x;
    tri->y0 = scene->vertices[base + 0u].y;
    tri->z0 = scene->vertices[base + 0u].z;
    tri->x1 = scene->vertices[base + 1u].x;
    tri->y1 = scene->vertices[base + 1u].y;
    tri->z1 = scene->vertices[base + 1u].z;
    tri->x2 = scene->vertices[base + 2u].x;
    tri->y2 = scene->vertices[base + 2u].y;
    tri->z2 = scene->vertices[base + 2u].z;
    tri->color = ia->color;

    scene->vertex_count = base + 3u;
    scene->triangle_count = index + 1u;
    return 0;
}

static struct mygpu_geometry_vertex geometry_trace_vertex(
    const struct vertex_out *vertex)
{
    struct mygpu_geometry_vertex out = {0};

    out.x = geometry_trace_screen_coord(vertex->sx);
    out.y = geometry_trace_screen_coord(vertex->sy);
    out.z = scene_depth_coord(vertex->depth);
    out.u_over_w = float_to_q17_15(vertex->u_over_w);
    out.v_over_w = float_to_q17_15(vertex->v_over_w);
    out.inv_w = float_to_q16_16(vertex->inv_w);
    out.color = vertex->color;
    return out;
}

static void trace_projected_triangle(
    struct mygpu_pipeline *p, const struct vertex_out *a,
    const struct vertex_out *b, const struct vertex_out *c,
    const struct vertex_in *flat_vertex)
{
    struct mygpu_geometry_triangle triangle = {0};

    if (!p->geometry_trace) {
        return;
    }
    triangle.vertices[0] = geometry_trace_vertex(a);
    triangle.vertices[1] = geometry_trace_vertex(b);
    triangle.vertices[2] = geometry_trace_vertex(c);
    triangle.primitive.pipeline_state = pipeline_state_word(p);
    triangle.primitive.color = flat_vertex->color;
    if (flat_vertex->texture_enabled && flat_vertex->texture_slot > 0u) {
        triangle.primitive.flags = MYGPU_PRIMITIVE_FLAG_TEXTURE0 |
            ((uint32_t)(flat_vertex->texture_slot - 1u) <<
             MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT);
    }
    (void)mygpu_geometry_trace_writer_append(p->geometry_trace, &triangle);
}

static void rasterize_projected_triangle(
    struct mygpu_pipeline *p, const struct vertex_out *a,
    const struct vertex_out *b, const struct vertex_out *c,
    const struct vertex_in *flat_vertex, uint32_t triangle_index)
{
    float min_x;
    float max_x;
    float min_y;
    float max_y;
    int x0;
    int x1;
    int y0;
    int y1;
    float area;
    float texture_lod = 0.0f;
    struct probe_plane_coefficients u_plane = {0};
    struct probe_plane_coefficients v_plane = {0};

    min_x = fminf(a->sx, fminf(b->sx, c->sx));
    max_x = fmaxf(a->sx, fmaxf(b->sx, c->sx));
    min_y = fminf(a->sy, fminf(b->sy, c->sy));
    max_y = fmaxf(a->sy, fmaxf(b->sy, c->sy));
    x0 = clamp_int((int)floorf(min_x), 0, p->fb.width - 1);
    x1 = clamp_int((int)ceilf(max_x), 0, p->fb.width - 1);
    y0 = clamp_int((int)floorf(min_y), 0, p->fb.height - 1);
    y1 = clamp_int((int)ceilf(max_y), 0, p->fb.height - 1);
    area = edgef(a->sx, a->sy, b->sx, b->sy, c->sx, c->sy);

    if (fabsf(area) < 0.00001f) {
        return;
    }

    if (flat_vertex->texture_enabled) {
        const struct texture_object *texture =
            texture_by_slot(p, flat_vertex->texture_slot);
        int16_t ax = geometry_trace_screen_coord(a->sx);
        int16_t ay = geometry_trace_screen_coord(a->sy);
        int16_t bx = geometry_trace_screen_coord(b->sx);
        int16_t by = geometry_trace_screen_coord(b->sy);
        int16_t cx = geometry_trace_screen_coord(c->sx);
        int16_t cy = geometry_trace_screen_coord(c->sy);

        u_plane = probe_make_varying_plane(
            ax, ay, bx, by, cx, cy,
            float_to_q17_15(a->u_over_w),
            float_to_q17_15(b->u_over_w),
            float_to_q17_15(c->u_over_w));
        v_plane = probe_make_varying_plane(
            ax, ay, bx, by, cx, cy,
            float_to_q17_15(a->v_over_w),
            float_to_q17_15(b->v_over_w),
            float_to_q17_15(c->v_over_w));

        if (texture && texture->levels[0].pixels) {
            float du_dx = ((c->sy - b->sy) * a->u +
                           (a->sy - c->sy) * b->u +
                           (b->sy - a->sy) * c->u) / area;
            float dv_dx = ((c->sy - b->sy) * a->v +
                           (a->sy - c->sy) * b->v +
                           (b->sy - a->sy) * c->v) / area;
            float du_dy = ((b->sx - c->sx) * a->u +
                           (c->sx - a->sx) * b->u +
                           (a->sx - b->sx) * c->u) / area;
            float dv_dy = ((b->sx - c->sx) * a->v +
                           (c->sx - a->sx) * b->v +
                           (a->sx - b->sx) * c->v) / area;
            float rho_x = hypotf(du_dx * (float)texture->levels[0].width,
                                 dv_dx * (float)texture->levels[0].height);
            float rho_y = hypotf(du_dy * (float)texture->levels[0].width,
                                 dv_dy * (float)texture->levels[0].height);
            float rho = fmaxf(rho_x, rho_y);

            if (rho > 1.0f) {
                texture_lod = log2f(rho);
            }
        }
    }

    for (int y = y0; y <= y1; ++y) {
        uint32_t *row =
            (uint32_t *)((uint8_t *)p->fb.pixels + (size_t)y * p->fb.stride);
        for (int x = x0; x <= x1; ++x) {
            float px = (float)x + 0.5f;
            float py = (float)y + 0.5f;
            float e0 = edgef(b->sx, b->sy, c->sx, c->sy, px, py);
            float e1 = edgef(c->sx, c->sy, a->sx, a->sy, px, py);
            float e2 = edgef(a->sx, a->sy, b->sx, b->sy, px, py);
            bool inside = area >= 0.0f
                              ? (e0 >= 0.0f && e1 >= 0.0f && e2 >= 0.0f)
                              : (e0 <= 0.0f && e1 <= 0.0f && e2 <= 0.0f);

            if (inside) {
                float w0 = e0 / area;
                float w1 = e1 / area;
                float w2 = e2 / area;
                float depth = w0 * a->depth + w1 * b->depth +
                              w2 * c->depth;
                size_t offset = (size_t)y * (size_t)p->fb.width + (size_t)x;

                bool depth_passes = !p->depth_test_enabled ||
                    compare_depth(p->depth_func, depth, p->depth[offset]);

                if (!depth_passes && p->fragment_probe.enabled &&
                    x == (int)p->fragment_probe.x &&
                    y == (int)p->fragment_probe.y) {
                    struct mygpu_fragment_probe_result *probe =
                        &p->fragment_probe_result;

                    probe->depth_reject_status =
                        GROAD_FRAGMENT_STATUS_VALID |
                        GROAD_FRAGMENT_STATUS_CONFIGURED |
                        GROAD_FRAGMENT_STATUS_TILE_DISPATCH |
                        GROAD_FRAGMENT_STATUS_COORDINATE |
                        GROAD_FRAGMENT_STATUS_BOUNDS_PASS |
                        GROAD_FRAGMENT_STATUS_INV_W_PASS |
                        GROAD_FRAGMENT_STATUS_COVERAGE_PASS |
                        (flat_vertex->texture_enabled ?
                            GROAD_FRAGMENT_STATUS_TEXTURED : 0u);
                    probe->depth_reject_valid = true;
                    probe->depth_reject_lane = UINT8_MAX;
                    probe->depth_reject_pixel = UINT8_MAX;
                    probe->depth_reject_triangle = triangle_index;
                    probe->depth_reject_pipeline_state =
                        pipeline_state_word(p);
                    probe->depth_reject_incoming =
                        scene_depth_coord(depth);
                    probe->depth_reject_stored =
                        scene_depth_coord(p->depth[offset]);
                }
                if (depth_passes) {
                    uint32_t primary = interpolate_primary_color(
                        a->color, b->color, c->color, w0, w1, w2);
                    uint32_t destination = row[x];
                    uint32_t texel = 0;
                    uint32_t pixel = primary;
                    float reciprocal_w = 0.0f;
                    float interpolated_u_over_w = 0.0f;
                    float interpolated_v_over_w = 0.0f;
                    float u = 0.0f;
                    float v = 0.0f;
                    struct texture_sample_debug texture_debug = {0};
                    bool output_enabled = true;

                    if (flat_vertex->texture_enabled) {
                        reciprocal_w = w0 * a->inv_w +
                                       w1 * b->inv_w +
                                       w2 * c->inv_w;
                        interpolated_u_over_w =
                            w0 * a->u_over_w + w1 * b->u_over_w +
                            w2 * c->u_over_w;
                        interpolated_v_over_w =
                            w0 * a->v_over_w + w1 * b->v_over_w +
                            w2 * c->v_over_w;

                        if (!isfinite(reciprocal_w) ||
                            reciprocal_w <= MYGPU_CLIP_EPSILON) {
                            continue;
                        }
                        u = interpolated_u_over_w / reciprocal_w;
                        v = interpolated_v_over_w / reciprocal_w;
                        texel = sample_texture(
                            p, flat_vertex->texture_slot, u, v, texture_lod,
                            &texture_debug);

                        pixel = combine_texture(
                            primary, texel, p->texture_env_mode);
                    }
                    if (p->alpha_test_enabled &&
                        !compare_u8(p->alpha_func,
                                    (uint8_t)(pixel >> 24), p->alpha_ref)) {
                        output_enabled = false;
                    }
                    if (output_enabled && p->blend_enabled) {
                        pixel = blend_pixel(pixel, destination,
                                            p->blend_mode);
                    }
                    if (p->fragment_probe.enabled &&
                        x == (int)p->fragment_probe.x &&
                        y == (int)p->fragment_probe.y) {
                        struct mygpu_fragment_probe_result *probe =
                            &p->fragment_probe_result;

                        probe->status =
                            GROAD_FRAGMENT_STATUS_VALID |
                            GROAD_FRAGMENT_STATUS_CONFIGURED |
                            GROAD_FRAGMENT_STATUS_TILE_DISPATCH |
                            GROAD_FRAGMENT_STATUS_COORDINATE |
                            GROAD_FRAGMENT_STATUS_BOUNDS_PASS |
                            GROAD_FRAGMENT_STATUS_INV_W_PASS |
                            GROAD_FRAGMENT_STATUS_COVERAGE_PASS |
                            GROAD_FRAGMENT_STATUS_DEPTH_PASS |
                            GROAD_FRAGMENT_STATUS_FRAGMENT_OUT;
                        if (output_enabled)
                            probe->status |=
                                GROAD_FRAGMENT_STATUS_OUTPUT_ENABLED |
                                GROAD_FRAGMENT_STATUS_TILE_WRITE;
                        if (flat_vertex->texture_enabled)
                            probe->status |=
                                GROAD_FRAGMENT_STATUS_TEXTURED |
                                GROAD_FRAGMENT_STATUS_PERSPECTIVE |
                                GROAD_FRAGMENT_STATUS_TEXTURE_RSP;
                        probe->valid = true;
                        probe->output_enabled = output_enabled;
                        probe->textured = flat_vertex->texture_enabled;
                        probe->lane = UINT8_MAX;
                        probe->pixel = UINT8_MAX;
                        probe->x = (uint16_t)x;
                        probe->y = (uint16_t)y;
                        probe->triangle = triangle_index;
                        probe->u_over_w_q17_15 =
                            float_to_q17_15(interpolated_u_over_w);
                        probe->v_over_w_q17_15 =
                            float_to_q17_15(interpolated_v_over_w);
                        probe->inv_w_q16_16 =
                            float_to_q16_16(reciprocal_w);
                        probe->u_q17_15 = float_to_q17_15(u);
                        probe->v_q17_15 = float_to_q17_15(v);
                        probe->texel = texel;
                        probe->primary = primary;
                        probe->destination = destination;
                        probe->final_color =
                            output_enabled ? pixel : destination;
                        probe->depth = scene_depth_coord(depth);
                        probe->texture_debug_valid = texture_debug.valid;
                        probe->texture_linear = texture_debug.linear;
                        probe->texture_mip_blend = texture_debug.mip_blend;
                        probe->texture_magnification =
                            texture_debug.magnification;
                        probe->texture_mip0 = texture_debug.mip0;
                        probe->texture_mip1 = texture_debug.mip1;
                        probe->texture_lod_fraction =
                            texture_debug.lod_fraction;
                        probe->texture_min_filter =
                            texture_debug.min_filter;
                        probe->pipeline_state =
                            pipeline_state_word(p);
                        probe->texture_index =
                            flat_vertex->texture_enabled &&
                            flat_vertex->texture_slot > 0u ?
                            (uint32_t)flat_vertex->texture_slot - 1u :
                            UINT32_MAX;
                        probe->u_dx = u_plane.dx;
                        probe->u_dy = u_plane.dy;
                        probe->u_c = u_plane.c;
                        probe->v_dx = v_plane.dx;
                        probe->v_dy = v_plane.dy;
                        probe->v_c = v_plane.c;
                    }
                    if (output_enabled && p->depth_test_enabled &&
                        p->depth_write_enabled) {
                        p->depth[offset] = depth;
                    }
                    if (output_enabled) {
                        row[x] = pixel;
                    }
                }
            }
        }
    }
}

static void draw_triangle(struct mygpu_pipeline *p,
                          const struct vertex_in *ia,
                          const struct vertex_in *ib,
                          const struct vertex_in *ic)
{
    struct clip_vertex storage_a[MYGPU_CLIP_VERTEX_MAX];
    struct clip_vertex storage_b[MYGPU_CLIP_VERTEX_MAX];
    struct clip_vertex *input = storage_a;
    struct clip_vertex *output = storage_b;
    size_t vertex_count = 3u;

    if (!p) {
        return;
    }

    capture_triangle(p, ia, ib, ic);
    if (!p->fb.pixels || p->fb.width <= 0 || p->fb.height <= 0 ||
        !ensure_depth(p)) {
        return;
    }

    input[0] = transform_clip_vertex(p, ia);
    input[1] = transform_clip_vertex(p, ib);
    input[2] = transform_clip_vertex(p, ic);
    for (unsigned int plane = 0; plane < 6; ++plane) {
        struct clip_vertex *temporary;

        vertex_count = clip_polygon_against_plane(
            input, vertex_count, output, plane);
        if (vertex_count < 3u) {
            return;
        }
        temporary = input;
        input = output;
        output = temporary;
    }

    for (size_t i = 1u; i + 1u < vertex_count; ++i) {
        struct vertex_out a = project_clip_vertex(p, &input[0]);
        struct vertex_out b = project_clip_vertex(p, &input[i]);
        struct vertex_out c = project_clip_vertex(p, &input[i + 1u]);

        if (a.valid && b.valid && c.valid) {
            uint32_t triangle_index = p->fragment_triangle_index++;

            trace_projected_triangle(p, &a, &b, &c, ia);
            rasterize_projected_triangle(p, &a, &b, &c, ia,
                                         triangle_index);
        }
    }
}

void mygpu_begin(struct mygpu_pipeline *p, enum mygpu_primitive prim)
{
    struct mygpu_hw_scene *scene;
    struct mygpu_hw_draw *draw;
    struct mat4 mvp;

    if (!p) {
        return;
    }

    if (prim != MYGPU_TRIANGLES && prim != MYGPU_QUADS &&
        prim != MYGPU_TRIANGLE_STRIP && prim != MYGPU_TRIANGLE_FAN &&
        prim != MYGPU_POLYGON) {
        p->pending_count = 0;
        p->primitive_vertex_count = 0;
        p->in_begin = false;
        return;
    }

    p->primitive = prim;
    p->pending_count = 0;
    p->primitive_vertex_count = 0;
    p->in_begin = true;

    scene = p->capture_scene;
    p->capture_draw_active = false;
    if (!scene || !scene->model_space) {
        return;
    }
    if (mygpu_hw_scene_reserve_model(scene, scene->vertex_count,
                                     scene->draw_count + 1u) != 0) {
        p->capture_failed = true;
        return;
    }

    p->capture_draw_index = scene->draw_count;
    p->capture_draw_active = true;
    draw = &scene->draws[p->capture_draw_index];
    memset(draw, 0, sizeof(*draw));
    draw->first_vertex = scene->vertex_count;
    draw->topology = primitive_draw_topology(prim);
    draw->viewport_x = p->viewport_x;
    draw->viewport_y = p->viewport_y;
    draw->viewport_width = p->viewport_w;
    draw->viewport_height = p->viewport_h;
    draw->pipeline_state = pipeline_state_word(p);
    draw->depth_range_near_q16_16 =
        float_to_q16_16(p->depth_range_near);
    draw->depth_range_far_q16_16 =
        float_to_q16_16(p->depth_range_far);
    mat_mul(&mvp, &p->projection, &p->modelview);
    for (unsigned i = 0; i < 16u; ++i) {
        draw->mvp_q16_16[i] = float_to_q16_16(mvp.m[i]);
    }
}

void mygpu_color4ub(struct mygpu_pipeline *p,
                    uint8_t r, uint8_t g, uint8_t b, uint8_t a)
{
    if (!p) {
        return;
    }
    p->current_color = ((uint32_t)a << 24) | ((uint32_t)r << 16) |
                       ((uint32_t)g << 8) | (uint32_t)b;
}

void mygpu_enable(struct mygpu_pipeline *p, enum mygpu_cap cap)
{
    if (!p) {
        return;
    }
    if (p->in_begin) {
        return;
    }
    if (cap == MYGPU_TEXTURE_2D) {
        p->texture_enabled = true;
    } else if (cap == MYGPU_ALPHA_TEST) {
        p->alpha_test_enabled = true;
    } else if (cap == MYGPU_BLEND) {
        p->blend_enabled = true;
    } else if (cap == MYGPU_DEPTH_TEST) {
        p->depth_test_enabled = true;
    }
}

void mygpu_disable(struct mygpu_pipeline *p, enum mygpu_cap cap)
{
    if (!p) {
        return;
    }
    if (p->in_begin) {
        return;
    }
    if (cap == MYGPU_TEXTURE_2D) {
        p->texture_enabled = false;
    } else if (cap == MYGPU_ALPHA_TEST) {
        p->alpha_test_enabled = false;
    } else if (cap == MYGPU_BLEND) {
        p->blend_enabled = false;
    } else if (cap == MYGPU_DEPTH_TEST) {
        p->depth_test_enabled = false;
    }
}

void mygpu_alpha_func(struct mygpu_pipeline *p,
                      enum mygpu_compare_func func, float reference)
{
    if (!p || p->in_begin || func < MYGPU_NEVER || func > MYGPU_ALWAYS ||
        !isfinite(reference)) {
        return;
    }
    if (reference < 0.0f) {
        reference = 0.0f;
    } else if (reference > 1.0f) {
        reference = 1.0f;
    }
    p->alpha_func = func;
    p->alpha_ref = (uint8_t)lrintf(reference * 255.0f);
}

int mygpu_blend_func(struct mygpu_pipeline *p,
                     enum mygpu_blend_factor src,
                     enum mygpu_blend_factor dst)
{
    enum mygpu_pipeline_blend_mode mode;

    if (!p || p->in_begin) {
        errno = EINVAL;
        return -1;
    }
    if (src == MYGPU_SRC_ALPHA && dst == MYGPU_ONE_MINUS_SRC_ALPHA) {
        mode = MYGPU_BLEND_MODE_SRC_ALPHA;
    } else if (src == MYGPU_ONE && dst == MYGPU_ONE) {
        mode = MYGPU_BLEND_MODE_ADD;
    } else if (src == MYGPU_ZERO && dst == MYGPU_ONE_MINUS_SRC_COLOR) {
        mode = MYGPU_BLEND_MODE_LIGHTMAP;
    } else if (src == MYGPU_DST_COLOR &&
               dst == MYGPU_ONE_MINUS_SRC_ALPHA) {
        mode = MYGPU_BLEND_MODE_DST_COLOR;
    } else {
        errno = ENOTSUP;
        return -1;
    }
    p->blend_mode = mode;
    return 0;
}

void mygpu_depth_func(struct mygpu_pipeline *p,
                      enum mygpu_compare_func func)
{
    if (!p || p->in_begin || func < MYGPU_NEVER || func > MYGPU_ALWAYS) {
        return;
    }
    p->depth_func = func;
}

void mygpu_depth_mask(struct mygpu_pipeline *p, bool enable)
{
    if (!p || p->in_begin) {
        return;
    }
    p->depth_write_enabled = enable;
}

void mygpu_depth_range(struct mygpu_pipeline *p,
                       double near_value, double far_value)
{
    if (!p || p->in_begin || !isfinite(near_value) || !isfinite(far_value)) {
        return;
    }
    if (near_value < 0.0) {
        near_value = 0.0;
    } else if (near_value > 1.0) {
        near_value = 1.0;
    }
    if (far_value < 0.0) {
        far_value = 0.0;
    } else if (far_value > 1.0) {
        far_value = 1.0;
    }
    p->depth_range_near = (float)near_value;
    p->depth_range_far = (float)far_value;
}

int mygpu_tex_envf(struct mygpu_pipeline *p,
                   enum mygpu_texture_env_target target,
                   enum mygpu_texture_env_parameter pname,
                   enum mygpu_texture_env_mode mode)
{
    if (!p || p->in_begin || target != MYGPU_TEXTURE_ENV ||
        pname != MYGPU_TEXTURE_ENV_MODE ||
        (mode != MYGPU_MODULATE && mode != MYGPU_DECAL &&
         mode != MYGPU_TEXTURE_ENV_BLEND && mode != MYGPU_REPLACE)) {
        errno = EINVAL;
        return -1;
    }
    p->texture_env_mode = mode;
    return 0;
}

void mygpu_tex_coord2f(struct mygpu_pipeline *p, float u, float v)
{
    if (!p) {
        return;
    }
    p->current_u = u;
    p->current_v = v;
}

int mygpu_gen_textures(struct mygpu_pipeline *p, int count,
                       uint32_t *textures)
{
    uint32_t free_slots = 0;

    if (!p || count < 0 || (count != 0 && !textures) || p->in_begin) {
        errno = EINVAL;
        return -1;
    }
    for (uint32_t slot = 1; slot < MYGPU_TEXTURE_SLOT_COUNT; ++slot) {
        if (!p->texture_objects[slot].allocated) {
            free_slots++;
        }
    }
    if ((uint32_t)count > free_slots) {
        errno = ENOSPC;
        return -1;
    }

    for (int i = 0; i < count; ++i) {
        uint32_t name = p->next_texture_name;
        int slot;

        while (name == 0 || texture_slot_by_name(p, name) >= 0) {
            name++;
            if (name == 0) {
                name = 1;
            }
            if (name == p->next_texture_name) {
                errno = ENOSPC;
                return -1;
            }
        }
        slot = texture_allocate_slot(p, name);
        if (slot < 0) {
            return -1;
        }
        textures[i] = name;
        p->next_texture_name = name + 1u;
        if (p->next_texture_name == 0) {
            p->next_texture_name = 1;
        }
    }
    return 0;
}

int mygpu_bind_texture(struct mygpu_pipeline *p,
                       enum mygpu_cap target, uint32_t texture)
{
    int slot;

    if (!p || target != MYGPU_TEXTURE_2D || p->in_begin) {
        errno = EINVAL;
        return -1;
    }
    slot = texture_slot_by_name(p, texture);
    if (slot < 0) {
        slot = texture_allocate_slot(p, texture);
    }
    if (slot < 0) {
        return -1;
    }
    p->bound_texture_slot = (uint16_t)slot;
    return 0;
}

int mygpu_tex_parameterf(struct mygpu_pipeline *p,
                         enum mygpu_cap target,
                         enum mygpu_texture_parameter pname, float value)
{
    struct texture_object *texture;
    int parameter = (int)value;

    if (!p || target != MYGPU_TEXTURE_2D || !isfinite(value) ||
        (float)parameter != value || p->in_begin) {
        errno = EINVAL;
        return -1;
    }
    texture = bound_texture(p);
    if (!texture) {
        errno = EINVAL;
        return -1;
    }

    switch (pname) {
    case MYGPU_TEXTURE_MIN_FILTER:
        if (parameter != MYGPU_NEAREST && parameter != MYGPU_LINEAR &&
            parameter != MYGPU_NEAREST_MIPMAP_NEAREST &&
            parameter != MYGPU_LINEAR_MIPMAP_NEAREST &&
            parameter != MYGPU_NEAREST_MIPMAP_LINEAR &&
            parameter != MYGPU_LINEAR_MIPMAP_LINEAR) {
            errno = EINVAL;
            return -1;
        }
        texture->min_filter = (enum mygpu_texture_filter)parameter;
        break;
    case MYGPU_TEXTURE_MAG_FILTER:
        if (parameter != MYGPU_NEAREST && parameter != MYGPU_LINEAR) {
            errno = EINVAL;
            return -1;
        }
        texture->mag_filter = (enum mygpu_texture_filter)parameter;
        break;
    case MYGPU_TEXTURE_WRAP_S:
    case MYGPU_TEXTURE_WRAP_T:
        if (parameter != MYGPU_REPEAT && parameter != MYGPU_CLAMP &&
            parameter != MYGPU_CLAMP_TO_EDGE) {
            errno = EINVAL;
            return -1;
        }
        if (pname == MYGPU_TEXTURE_WRAP_S) {
            texture->wrap_s = (enum mygpu_texture_wrap)parameter;
        } else {
            texture->wrap_t = (enum mygpu_texture_wrap)parameter;
        }
        break;
    default:
        errno = EINVAL;
        return -1;
    }
    texture_touch(p, texture);
    return 0;
}

int mygpu_pixel_storei(struct mygpu_pipeline *p,
                       enum mygpu_pixel_store_parameter pname, int value)
{
    if (!p || pname != MYGPU_UNPACK_ROW_LENGTH || value < 0 || p->in_begin) {
        errno = EINVAL;
        return -1;
    }
    p->unpack_row_length = value;
    return 0;
}

static bool valid_internal_texture_format(int format)
{
    return (format >= 1 && format <= 4) || format == MYGPU_RGB ||
           format == MYGPU_RGBA || format == MYGPU_ALPHA ||
           format == MYGPU_LUMINANCE || format == MYGPU_INTENSITY;
}

static bool valid_texture_format(enum mygpu_pixel_format format)
{
    return format == MYGPU_RGB || format == MYGPU_RGBA ||
           format == MYGPU_ALPHA || format == MYGPU_LUMINANCE ||
           format == MYGPU_INTENSITY;
}

static int copy_texture_pixels(uint32_t *dst, uint32_t dst_stride,
                               const void *pixels, uint32_t width,
                               uint32_t height, uint32_t src_stride,
                               enum mygpu_pixel_format format)
{
    const uint8_t *src = pixels;
    uint32_t channels = format == MYGPU_RGBA ? 4u :
        (format == MYGPU_RGB ? 3u : 1u);

    if (!dst || width == 0 || height == 0 || src_stride < width ||
        !valid_texture_format(format)) {
        errno = EINVAL;
        return -1;
    }
    for (uint32_t y = 0; y < height; ++y) {
        for (uint32_t x = 0; x < width; ++x) {
            size_t src_index = ((size_t)y * src_stride + x) * channels;
            uint8_t value = src ? src[src_index] : 0u;
            uint8_t r = channels >= 3u && src ? src[src_index + 0u] : value;
            uint8_t g = channels >= 3u && src ? src[src_index + 1u] : value;
            uint8_t b = channels >= 3u && src ? src[src_index + 2u] : value;
            uint8_t a = src && channels == 4u ? src[src_index + 3u] : 255u;

            if (format == MYGPU_ALPHA) {
                r = 255u;
                g = 255u;
                b = 255u;
                a = value;
            } else if (format == MYGPU_INTENSITY) {
                a = value;
            }

            dst[(size_t)y * dst_stride + x] =
                ((uint32_t)a << 24) | ((uint32_t)r << 16) |
                ((uint32_t)g << 8) | b;
        }
    }
    return 0;
}

int mygpu_tex_image_2d(struct mygpu_pipeline *p,
                       enum mygpu_cap target, int level,
                       int internal_format, int width, int height,
                       int border, enum mygpu_pixel_format format,
                       enum mygpu_pixel_type type, const void *pixels)
{
    struct texture_object *texture;
    struct texture_level *image;
    uint32_t *new_pixels;
    uint32_t row_length;
    size_t count;

    if (!p || target != MYGPU_TEXTURE_2D || level < 0 ||
        level >= (int)MYGPU_TEXTURE_MAX_MIP_LEVELS ||
        !valid_internal_texture_format(internal_format) ||
        !valid_texture_format(format) ||
        type != MYGPU_UNSIGNED_BYTE || border != 0 || p->in_begin ||
        width <= 0 || height <= 0 ||
        (uint32_t)width > MYGPU_TEXTURE_MAX_DIMENSION ||
        (uint32_t)height > MYGPU_TEXTURE_MAX_DIMENSION) {
        errno = EINVAL;
        return -1;
    }
    if ((size_t)width > SIZE_MAX / (size_t)height ||
        (size_t)width * (size_t)height > SIZE_MAX / sizeof(*new_pixels) ||
        (size_t)width * (size_t)height * sizeof(*new_pixels) >
            (size_t)MYGPU_TEXTURE_BUFFER_CAPACITY) {
        errno = EFBIG;
        return -1;
    }
    texture = bound_texture(p);
    if (!texture) {
        errno = EINVAL;
        return -1;
    }
    if (level > 0 && texture->levels[0].pixels) {
        uint32_t expected_width = texture->levels[0].width;
        uint32_t expected_height = texture->levels[0].height;

        for (int i = 0; i < level; ++i) {
            expected_width = next_mip_dimension(expected_width);
            expected_height = next_mip_dimension(expected_height);
        }
        if ((uint32_t)width != expected_width ||
            (uint32_t)height != expected_height) {
            errno = EINVAL;
            return -1;
        }
    }
    count = (size_t)width * (size_t)height;
    new_pixels = malloc(count * sizeof(*new_pixels));
    if (!new_pixels) {
        errno = ENOMEM;
        return -1;
    }
    row_length = p->unpack_row_length > 0 ?
        (uint32_t)p->unpack_row_length : (uint32_t)width;
    if (row_length < (uint32_t)width ||
        copy_texture_pixels(new_pixels, (uint32_t)width, pixels,
                            (uint32_t)width, (uint32_t)height, row_length,
                            format) != 0) {
        free(new_pixels);
        return -1;
    }

    image = &texture->levels[level];
    free(image->pixels);
    free(image->indices);
    image->pixels = new_pixels;
    image->indices = NULL;
    image->width = (uint32_t)width;
    image->height = (uint32_t)height;
    if (level == 0) {
        texture->indexed = false;
        texture->transparent_index = -1;
        texture->palette_key = 0;
        for (uint32_t mip = 1; mip < MYGPU_TEXTURE_MAX_MIP_LEVELS; ++mip) {
            free(texture->levels[mip].indices);
            texture->levels[mip].indices = NULL;
        }
    }
    if (level == 0 && generate_texture_mips(p, texture) != 0) {
        return -1;
    }
    texture_touch(p, texture);
    return 0;
}

static uint32_t indexed_palette_key(const uint32_t palette[256])
{
    uint32_t hash = 2166136261u;

    for (uint32_t i = 0; i < 256u; ++i) {
        uint32_t value = palette[i];

        for (unsigned byte = 0; byte < 4u; ++byte) {
            hash ^= (value >> (byte * 8u)) & 0xffu;
            hash *= 16777619u;
        }
    }
    hash &= 0x7fffu;
    return hash ? hash : 1u;
}

int mygpu_tex_image_2d_indexed8(
    struct mygpu_pipeline *p, enum mygpu_cap target,
    int width, int height, int row_stride, const uint8_t *indices,
    const uint8_t *palette_rgba, int transparent_index)
{
    struct texture_object *texture;
    struct texture_level *image;
    uint32_t *new_pixels;
    uint8_t *new_indices;
    size_t count;

    if (!p || target != MYGPU_TEXTURE_2D || p->in_begin || width <= 0 ||
        height <= 0 || row_stride < width || !indices || !palette_rgba ||
        transparent_index < -1 || transparent_index > 255 ||
        (uint32_t)width > MYGPU_TEXTURE_MAX_DIMENSION ||
        (uint32_t)height > MYGPU_TEXTURE_MAX_DIMENSION ||
        (size_t)width > SIZE_MAX / (size_t)height) {
        errno = EINVAL;
        return -1;
    }
    count = (size_t)width * (size_t)height;
    if (count > SIZE_MAX / sizeof(*new_pixels) ||
        count * sizeof(*new_pixels) >
            (size_t)MYGPU_TEXTURE_BUFFER_CAPACITY) {
        errno = EFBIG;
        return -1;
    }
    texture = bound_texture(p);
    if (!texture) {
        errno = EINVAL;
        return -1;
    }

    new_pixels = malloc(count * sizeof(*new_pixels));
    new_indices = malloc(count);
    if (!new_pixels || !new_indices) {
        free(new_indices);
        free(new_pixels);
        errno = ENOMEM;
        return -1;
    }
    for (uint32_t i = 0; i < 256u; ++i) {
        uint8_t r = palette_rgba[i * 4u + 0u];
        uint8_t g = palette_rgba[i * 4u + 1u];
        uint8_t b = palette_rgba[i * 4u + 2u];
        uint8_t a = palette_rgba[i * 4u + 3u];

        if ((int)i == transparent_index) {
            a = 0;
        }
        texture->palette[i] = ((uint32_t)a << 24) |
            ((uint32_t)r << 16) | ((uint32_t)g << 8) | b;
    }
    for (int y = 0; y < height; ++y) {
        for (int x = 0; x < width; ++x) {
            uint8_t index = indices[(size_t)y * (size_t)row_stride +
                                    (size_t)x];
            size_t dst = (size_t)y * (size_t)width + (size_t)x;

            new_indices[dst] = index;
            new_pixels[dst] = texture->palette[index];
        }
    }

    for (uint32_t level = 0; level < MYGPU_TEXTURE_MAX_MIP_LEVELS; ++level) {
        free(texture->levels[level].pixels);
        free(texture->levels[level].indices);
        memset(&texture->levels[level], 0, sizeof(texture->levels[level]));
    }
    texture->indexed = true;
    texture->transparent_index = transparent_index;
    texture->palette_key = indexed_palette_key(texture->palette);
    image = &texture->levels[0];
    image->pixels = new_pixels;
    image->indices = new_indices;
    image->width = (uint32_t)width;
    image->height = (uint32_t)height;
    if (generate_texture_mips(p, texture) != 0) {
        return -1;
    }
    texture_touch(p, texture);
    return 0;
}

int mygpu_tex_sub_image_2d(struct mygpu_pipeline *p,
                           enum mygpu_cap target, int level,
                           int xoffset, int yoffset, int width, int height,
                           enum mygpu_pixel_format format,
                           enum mygpu_pixel_type type, const void *pixels)
{
    struct texture_object *texture;
    struct texture_level *image;
    uint32_t row_length;

    if (!p || !pixels || target != MYGPU_TEXTURE_2D || level < 0 ||
        level >= (int)MYGPU_TEXTURE_MAX_MIP_LEVELS || xoffset < 0 ||
        yoffset < 0 || width < 0 || height < 0 ||
        !valid_texture_format(format) ||
        type != MYGPU_UNSIGNED_BYTE || p->in_begin) {
        errno = EINVAL;
        return -1;
    }
    texture = bound_texture(p);
    if (!texture) {
        errno = EINVAL;
        return -1;
    }
    image = &texture->levels[level];
    if (!image->pixels || (uint32_t)xoffset > image->width ||
        (uint32_t)yoffset > image->height ||
        (uint32_t)width > image->width - (uint32_t)xoffset ||
        (uint32_t)height > image->height - (uint32_t)yoffset) {
        errno = EINVAL;
        return -1;
    }
    if (width == 0 || height == 0) {
        return 0;
    }
    if (texture->indexed) {
        texture->indexed = false;
        texture->transparent_index = -1;
        texture->palette_key = 0;
        for (uint32_t mip = 0; mip < MYGPU_TEXTURE_MAX_MIP_LEVELS; ++mip) {
            free(texture->levels[mip].indices);
            texture->levels[mip].indices = NULL;
        }
    }
    row_length = p->unpack_row_length > 0 ?
        (uint32_t)p->unpack_row_length : (uint32_t)width;
    if (row_length < (uint32_t)width ||
        copy_texture_pixels(
            image->pixels + (size_t)yoffset * image->width +
                (uint32_t)xoffset,
            image->width, pixels, (uint32_t)width, (uint32_t)height,
            row_length, format) != 0) {
        return -1;
    }
    texture_touch(p, texture);
    return 0;
}

int mygpu_generate_mipmap(struct mygpu_pipeline *p,
                          enum mygpu_cap target)
{
    struct texture_object *texture;

    if (!p || target != MYGPU_TEXTURE_2D || p->in_begin) {
        errno = EINVAL;
        return -1;
    }
    texture = bound_texture(p);
    if (!texture || generate_texture_mips(p, texture) != 0) {
        return -1;
    }
    texture_touch(p, texture);
    return 0;
}

void mygpu_vertex3f(struct mygpu_pipeline *p, float x, float y, float z)
{
    struct vertex_in v;
    struct mygpu_hw_model_vertex *model_vertex;
    struct mygpu_hw_scene *scene;
    uint32_t vertex_index;

    if (!p || !p->in_begin) {
        return;
    }

    v.x = x;
    v.y = y;
    v.z = z;
    v.u = p->current_u;
    v.v = p->current_v;
    v.color = p->current_color;
    v.texture_enabled = p->texture_enabled &&
        bound_texture(p) && bound_texture(p)->levels[0].pixels;
    v.texture_slot = p->bound_texture_slot;
    vertex_index = p->primitive_vertex_count++;

    scene = p->capture_scene;
    if (scene && scene->model_space) {
        if (!p->capture_draw_active ||
            mygpu_hw_scene_reserve_model(scene, scene->vertex_count + 1u,
                                         scene->draw_count + 1u) != 0) {
            p->capture_failed = true;
            return;
        }
        model_vertex = &scene->model_vertices[scene->vertex_count++];
        model_vertex->x_q16_16 = float_to_q16_16(v.x);
        model_vertex->y_q16_16 = float_to_q16_16(v.y);
        model_vertex->z_q16_16 = float_to_q16_16(v.z);
        model_vertex->u_q17_15 = float_to_q17_15(v.u);
        model_vertex->v_q17_15 = float_to_q17_15(v.v);
        model_vertex->color = v.color;
        model_vertex->flags = v.texture_enabled ?
            MYGPU_PRIMITIVE_FLAG_TEXTURE0 |
                ((uint32_t)v.texture_slot <<
                 MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT) : 0u;
        scene->texture_enabled = scene->texture_enabled || v.texture_enabled;
        return;
    }

    switch (p->primitive) {
    case MYGPU_TRIANGLES:
        p->pending[p->pending_count++] = v;
        if (p->pending_count == 3) {
            draw_triangle(p, &p->pending[0], &p->pending[1],
                          &p->pending[2]);
            p->pending_count = 0;
        }
        break;

    case MYGPU_QUADS:
        p->pending[p->pending_count++] = v;
        if (p->pending_count == 4) {
            draw_triangle(p, &p->pending[0], &p->pending[1],
                          &p->pending[2]);
            draw_triangle(p, &p->pending[0], &p->pending[2],
                          &p->pending[3]);
            p->pending_count = 0;
        }
        break;

    case MYGPU_TRIANGLE_STRIP:
        if (vertex_index < 2u) {
            p->pending[p->pending_count++] = v;
            break;
        }
        if (((vertex_index - 2u) & 1u) == 0u) {
            draw_triangle(p, &p->pending[0], &p->pending[1], &v);
        } else {
            draw_triangle(p, &p->pending[1], &p->pending[0], &v);
        }
        p->pending[0] = p->pending[1];
        p->pending[1] = v;
        p->pending_count = 2;
        break;

    case MYGPU_TRIANGLE_FAN:
    case MYGPU_POLYGON:
        if (vertex_index < 2u) {
            p->pending[p->pending_count++] = v;
            break;
        }
        draw_triangle(p, &p->pending[0], &p->pending[1], &v);
        p->pending[1] = v;
        p->pending_count = 2;
        break;
    }
}

void mygpu_end(struct mygpu_pipeline *p)
{
    struct mygpu_hw_scene *scene;
    struct mygpu_hw_draw *draw;
    uint32_t triangle_count;

    if (!p) {
        return;
    }

    scene = p->capture_scene;
    if (scene && scene->model_space && p->capture_draw_active) {
        draw = &scene->draws[p->capture_draw_index];
        triangle_count = primitive_triangle_count(
            p->primitive, p->primitive_vertex_count);
        if (triangle_count == 0u) {
            scene->vertex_count = draw->first_vertex;
        } else if (UINT32_MAX - scene->triangle_count < triangle_count) {
            p->capture_failed = true;
        } else {
            draw->vertex_count = p->primitive_vertex_count;
            scene->triangle_count += triangle_count;
            scene->draw_count++;
        }
    }
    p->capture_draw_active = false;
    p->pending_count = 0;
    p->primitive_vertex_count = 0;
    p->in_begin = false;
}

static uint32_t hash_texture_value(uint32_t hash, uint32_t value)
{
    hash ^= value;
    hash *= 16777619u;
    return hash;
}

static int reserve_scene_texture_resources(struct mygpu_hw_scene *scene,
                                           uint32_t count)
{
    struct mygpu_hw_texture_resource *resources;

    if (count <= scene->texture_resource_capacity) {
        return 0;
    }
    resources = realloc(scene->texture_resources,
                        (size_t)count * sizeof(*resources));
    if (!resources) {
        errno = ENOMEM;
        return -1;
    }
    scene->texture_resources = resources;
    scene->texture_resource_capacity = count;
    return 0;
}

static uint32_t scene_palette_identity(
    const struct mygpu_hw_scene *scene, uint32_t resource_index,
    const uint32_t palette[256], uint32_t *next_identity)
{
    for (uint32_t i = 0; i < resource_index; ++i) {
        const struct mygpu_hw_texture_resource *candidate =
            &scene->texture_resources[i];

        if (candidate->format == MYGPU_TEXTURE_INDEX8_TILED_4X4 &&
            candidate->palette &&
            memcmp(candidate->palette, palette, 256u * sizeof(*palette)) == 0) {
            return candidate->palette_key;
        }
    }

    if (*next_identity == 0 || *next_identity > 0x7fffu) {
        errno = E2BIG;
        return 0;
    }
    return (*next_identity)++;
}

static int finalize_scene_textures(struct mygpu_pipeline *p,
                                   struct mygpu_hw_scene *scene)
{
    bool *used = NULL;
    uint16_t *used_slots = NULL;
    int32_t *slot_to_resource = NULL;
    uint32_t used_count = 0;
    uint32_t next_palette_identity = 1;
    int rc = -1;

    if (!scene->texture_enabled) {
        return 0;
    }
    used = calloc(MYGPU_TEXTURE_SLOT_COUNT, sizeof(*used));
    used_slots = malloc(MYGPU_TEXTURE_OBJECT_LIMIT * sizeof(*used_slots));
    slot_to_resource = malloc(MYGPU_TEXTURE_SLOT_COUNT *
                              sizeof(*slot_to_resource));
    if (!used || !used_slots || !slot_to_resource) {
        errno = ENOMEM;
        goto out;
    }
    for (uint32_t slot = 0; slot < MYGPU_TEXTURE_SLOT_COUNT; ++slot) {
        slot_to_resource[slot] = -1;
    }

    for (uint32_t i = 0;
         i < (scene->model_space ? scene->vertex_count :
                                   scene->triangle_count);
         ++i) {
        uint32_t flags = scene->model_space ?
            scene->model_vertices[i].flags : scene->primitives[i].flags;
        uint32_t slot;

        if (!(flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0)) {
            continue;
        }
        slot = (flags & MYGPU_PRIMITIVE_TEXTURE_SLOT_MASK) >>
               MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;
        if (slot >= MYGPU_TEXTURE_SLOT_COUNT ||
            !p->texture_objects[slot].allocated ||
            !p->texture_objects[slot].levels[0].pixels) {
            errno = EINVAL;
            goto out;
        }
        if (!used[slot]) {
            if (used_count >= MYGPU_TEXTURE_OBJECT_LIMIT) {
                errno = E2BIG;
                goto out;
            }
            used[slot] = true;
            used_slots[used_count] = (uint16_t)slot;
            slot_to_resource[slot] = (int32_t)used_count;
            used_count++;
        }
    }

    if (used_count == 0) {
        scene->texture_enabled = false;
        scene->texture_resource_count = 0;
        scene->texture_table_generation = 0;
        rc = 0;
        goto out;
    }
    if (reserve_scene_texture_resources(scene, used_count) != 0) {
        goto out;
    }
    memset(scene->texture_resources, 0,
           (size_t)used_count * sizeof(*scene->texture_resources));

    scene->texture_table_generation = 2166136261u;
    for (uint32_t i = 0; i < used_count; ++i) {
        struct texture_object *texture =
            &p->texture_objects[used_slots[i]];
        struct mygpu_hw_texture_resource *resource =
            &scene->texture_resources[i];
        uint32_t level_count;

        if (ensure_texture_mips(p, texture) != 0) {
            goto out;
        }
        level_count = filter_uses_mipmaps(texture->min_filter) ?
            texture_full_mip_count(texture->levels[0].width,
                                   texture->levels[0].height) : 1u;
        resource->object_name = texture->name;
        resource->generation = texture->generation;
        resource->format = texture->indexed ?
            MYGPU_TEXTURE_INDEX8_TILED_4X4 :
            MYGPU_TEXTURE_ARGB8888_TILED_4X4;
        resource->palette_key = texture->indexed ?
            scene_palette_identity(scene, i, texture->palette,
                                   &next_palette_identity) : 0;
        if (texture->indexed && resource->palette_key == 0) {
            goto out;
        }
        resource->width = texture->levels[0].width;
        resource->height = texture->levels[0].height;
        resource->mip_level_count = level_count;
        resource->min_filter = texture->min_filter;
        resource->mag_filter = texture->mag_filter;
        resource->wrap_s = texture->wrap_s;
        resource->wrap_t = texture->wrap_t;
        resource->palette = texture->indexed ? texture->palette : NULL;
        for (uint32_t level = 0; level < level_count; ++level) {
            resource->mip_pixels[level] = texture->levels[level].pixels;
            resource->mip_indices[level] = texture->levels[level].indices;
        }

        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->object_name);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->generation);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->format);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->palette_key);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->width);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->height);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->mip_level_count);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->min_filter);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->mag_filter);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->wrap_s);
        scene->texture_table_generation = hash_texture_value(
            scene->texture_table_generation, resource->wrap_t);
    }
    if (scene->texture_table_generation == 0) {
        scene->texture_table_generation = 1;
    }

    for (uint32_t i = 0;
         i < (scene->model_space ? scene->vertex_count :
                                   scene->triangle_count);
         ++i) {
        uint32_t *flags = scene->model_space ?
            &scene->model_vertices[i].flags : &scene->primitives[i].flags;
        uint32_t slot;
        int32_t resource_index;

        if (!(*flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0)) {
            continue;
        }
        slot = (*flags & MYGPU_PRIMITIVE_TEXTURE_SLOT_MASK) >>
               MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;
        resource_index = slot < MYGPU_TEXTURE_SLOT_COUNT ?
            slot_to_resource[slot] : -1;
        if (resource_index < 0 ||
            (uint32_t)resource_index >= MYGPU_TEXTURE_OBJECT_LIMIT) {
            errno = EINVAL;
            goto out;
        }
        *flags &= ~MYGPU_PRIMITIVE_TEXTURE_SLOT_MASK;
        *flags |=
            (uint32_t)resource_index << MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;
    }

    scene->texture_resource_count = used_count;
    rc = 0;

out:
    free(slot_to_resource);
    free(used_slots);
    free(used);
    return rc;
}

int mygpu_pipeline_begin_scene_capture(struct mygpu_pipeline *p,
                                       struct mygpu_hw_scene *scene)
{
    if (!p || !scene) {
        return -1;
    }

    mygpu_hw_scene_reset(scene);
    scene->indexed_draw = true;
    scene->model_space = true;
    scene->clear_color = p->clear_pixel;
    p->capture_scene = scene;
    p->capture_draw_active = false;
    p->capture_failed = false;
    return 0;
}

int mygpu_pipeline_snapshot_capture(struct mygpu_pipeline *p,
                                    struct mygpu_hw_scene *out)
{
    const struct mygpu_hw_scene *src = p ? p->capture_scene : NULL;
    if (!src || !src->model_space || !out || p->in_begin ||
        p->capture_failed || p->capture_draw_active) {
        errno = EINVAL;
        return -1;
    }
    out->model_space = true;
    out->indexed_draw = true;
    out->clear_color = src->clear_color;
    if (!src->draw_count)
        return 0;
    if (mygpu_hw_scene_reserve_model(out, src->vertex_count, src->draw_count))
        return -1;
    out->vertex_count = src->vertex_count;
    out->triangle_count = src->triangle_count;
    out->draw_count = src->draw_count;
    out->texture_enabled = src->texture_enabled;
    memcpy(out->draws, src->draws, src->draw_count * sizeof(*out->draws));
    memcpy(out->model_vertices, src->model_vertices,
           src->vertex_count * sizeof(*out->model_vertices));
    /* Texture finalization rewrites slot indices; keep the live capture intact. */
    return finalize_scene_textures(p, out);
}

int mygpu_pipeline_end_scene_capture(struct mygpu_pipeline *p)
{
    bool failed;
    struct mygpu_hw_scene *scene;

    if (!p) {
        return -1;
    }

    scene = p->capture_scene;
    failed = p->capture_failed || p->capture_draw_active ||
        (scene && finalize_scene_textures(p, scene) != 0);
    p->capture_scene = NULL;
    p->capture_draw_active = false;
    p->capture_failed = false;
    return failed ? -1 : 0;
}

static int replay_topology(uint32_t topology, enum mygpu_primitive *primitive)
{
    if (!primitive) {
        errno = EINVAL;
        return -1;
    }
    switch (topology) {
    case MYGPU_DRAW_TRIANGLES:
        *primitive = MYGPU_TRIANGLES;
        return 0;
    case MYGPU_DRAW_QUADS:
        *primitive = MYGPU_QUADS;
        return 0;
    case MYGPU_DRAW_TRIANGLE_STRIP:
        *primitive = MYGPU_TRIANGLE_STRIP;
        return 0;
    case MYGPU_DRAW_TRIANGLE_FAN:
        *primitive = MYGPU_TRIANGLE_FAN;
        return 0;
    case MYGPU_DRAW_POLYGON:
        *primitive = MYGPU_POLYGON;
        return 0;
    default:
        errno = EPROTO;
        return -1;
    }
}

static int replay_pipeline_state(struct mygpu_pipeline *p, uint32_t state)
{
    unsigned depth_func;
    unsigned alpha_func;
    unsigned texture_env;
    unsigned blend_mode;

    if (!p || (state & ~MYGPU_PIPELINE_STATE_VALID_MASK) != 0) {
        errno = EPROTO;
        return -1;
    }
    depth_func = (state & MYGPU_PIPELINE_DEPTH_FUNC_MASK) >>
                 MYGPU_PIPELINE_DEPTH_FUNC_SHIFT;
    alpha_func = (state & MYGPU_PIPELINE_ALPHA_FUNC_MASK) >>
                 MYGPU_PIPELINE_ALPHA_FUNC_SHIFT;
    texture_env = (state & MYGPU_PIPELINE_TEX_ENV_MASK) >>
                  MYGPU_PIPELINE_TEX_ENV_SHIFT;
    blend_mode = (state & MYGPU_PIPELINE_BLEND_MODE_MASK) >>
                 MYGPU_PIPELINE_BLEND_MODE_SHIFT;
    if (depth_func > MYGPU_COMPARE_ALWAYS ||
        alpha_func > MYGPU_COMPARE_ALWAYS ||
        texture_env > MYGPU_TEX_ENV_BLEND ||
        blend_mode > MYGPU_BLEND_MODE_DST_COLOR) {
        errno = EPROTO;
        return -1;
    }

    p->depth_test_enabled =
        (state & MYGPU_PIPELINE_DEPTH_TEST_ENABLE) != 0;
    p->depth_write_enabled =
        (state & MYGPU_PIPELINE_DEPTH_WRITE_ENABLE) != 0;
    p->alpha_test_enabled =
        (state & MYGPU_PIPELINE_ALPHA_TEST_ENABLE) != 0;
    p->blend_enabled = (state & MYGPU_PIPELINE_BLEND_ENABLE) != 0;
    p->depth_func = (enum mygpu_compare_func)(MYGPU_NEVER + depth_func);
    p->alpha_func = (enum mygpu_compare_func)(MYGPU_NEVER + alpha_func);
    p->blend_mode = (enum mygpu_pipeline_blend_mode)blend_mode;
    p->alpha_ref = (uint8_t)((state & MYGPU_PIPELINE_ALPHA_REF_MASK) >>
                             MYGPU_PIPELINE_ALPHA_REF_SHIFT);
    switch (texture_env) {
    case MYGPU_TEX_ENV_REPLACE:
        p->texture_env_mode = MYGPU_REPLACE;
        break;
    case MYGPU_TEX_ENV_MODULATE:
        p->texture_env_mode = MYGPU_MODULATE;
        break;
    case MYGPU_TEX_ENV_DECAL:
        p->texture_env_mode = MYGPU_DECAL;
        break;
    case MYGPU_TEX_ENV_BLEND:
        p->texture_env_mode = MYGPU_TEXTURE_ENV_BLEND;
        break;
    }
    return 0;
}

static int replay_scene_textures(struct mygpu_pipeline *p,
                                 const struct mygpu_hw_scene *scene)
{
    if (!p || !scene ||
        scene->texture_resource_count > MYGPU_TEXTURE_OBJECT_LIMIT) {
        errno = EINVAL;
        return -1;
    }

    for (uint32_t slot = 1; slot < MYGPU_TEXTURE_SLOT_COUNT; ++slot) {
        texture_object_release(&p->texture_objects[slot]);
    }
    for (uint32_t i = 0; i < scene->texture_resource_count; ++i) {
        const struct mygpu_hw_texture_resource *source =
            &scene->texture_resources[i];
        struct texture_object *destination = &p->texture_objects[i + 1u];
        uint32_t width = source->width;
        uint32_t height = source->height;

        if (!source->mip_level_count ||
            source->mip_level_count > MYGPU_TEXTURE_MAX_MIP_LEVELS ||
            !width || !height) {
            errno = EPROTO;
            return -1;
        }
        texture_object_set_defaults(destination, i + 1u);
        destination->generation = source->generation;
        destination->indexed =
            source->format == MYGPU_TEXTURE_INDEX8_TILED_4X4;
        destination->palette_key = source->palette_key;
        destination->transparent_index = -1;
        if (destination->indexed) {
            if (!source->palette) {
                errno = EPROTO;
                return -1;
            }
            memcpy(destination->palette, source->palette,
                   sizeof(destination->palette));
            for (uint32_t index = 0; index < 256u; ++index) {
                if (((destination->palette[index] >> 24) & 0xffu) < 128u) {
                    destination->transparent_index = (int)index;
                    break;
                }
            }
        }
        destination->min_filter =
            (enum mygpu_texture_filter)source->min_filter;
        destination->mag_filter =
            (enum mygpu_texture_filter)source->mag_filter;
        destination->wrap_s = (enum mygpu_texture_wrap)source->wrap_s;
        destination->wrap_t = (enum mygpu_texture_wrap)source->wrap_t;

        for (uint32_t level = 0; level < source->mip_level_count; ++level) {
            size_t pixel_count;
            size_t bytes;

            if (!source->mip_pixels[level] ||
                (size_t)width > SIZE_MAX / height / sizeof(uint32_t)) {
                errno = EPROTO;
                return -1;
            }
            pixel_count = (size_t)width * height;
            bytes = pixel_count * sizeof(uint32_t);
            destination->levels[level].pixels = malloc(bytes);
            if (!destination->levels[level].pixels) {
                return -1;
            }
            memcpy(destination->levels[level].pixels,
                   source->mip_pixels[level], bytes);
            if (destination->indexed) {
                if (!source->mip_indices[level]) {
                    errno = EPROTO;
                    return -1;
                }
                destination->levels[level].indices = malloc(pixel_count);
                if (!destination->levels[level].indices) {
                    return -1;
                }
                memcpy(destination->levels[level].indices,
                       source->mip_indices[level], pixel_count);
            }
            destination->levels[level].width = width;
            destination->levels[level].height = height;
            width = next_mip_dimension(width);
            height = next_mip_dimension(height);
        }
    }
    p->bound_texture_slot = 0;
    p->next_texture_name = scene->texture_resource_count + 1u;
    return 0;
}

static int render_scene(struct mygpu_pipeline *p,
                         const struct mygpu_hw_scene *scene,
                         unsigned render_scale)
{
    if (!p || !scene || !scene->model_space || !scene->indexed_draw ||
        p->capture_scene || p->in_begin || !p->fb.pixels ||
        (scene->vertex_count && !scene->model_vertices) ||
        (scene->draw_count && !scene->draws) ||
        (scene->texture_resource_count && !scene->texture_resources)) {
        errno = EINVAL;
        return -1;
    }
    if (replay_scene_textures(p, scene) != 0) {
        return -1;
    }

    memset(&p->fragment_probe_result, 0,
           sizeof(p->fragment_probe_result));
    p->fragment_probe_result.texture_index = UINT32_MAX;
    p->fragment_probe_result.x = p->fragment_probe.x;
    p->fragment_probe_result.y = p->fragment_probe.y;
    p->fragment_triangle_index = 0;

    p->clear_pixel = scene->clear_color;
    mygpu_clear(p);
    mat_identity(&p->modelview);

    for (uint32_t draw_index = 0; draw_index < scene->draw_count;
         ++draw_index) {
        const struct mygpu_hw_draw *draw = &scene->draws[draw_index];
        enum mygpu_primitive primitive;
        uint64_t end = (uint64_t)draw->first_vertex + draw->vertex_count;

        if (end > scene->vertex_count ||
            replay_topology(draw->topology, &primitive) != 0 ||
            replay_pipeline_state(p, draw->pipeline_state) != 0) {
            return -1;
        }
        /* Match pack_draw_arrays(), including signed integer truncation. */
        p->viewport_x = draw->viewport_x / (int32_t)render_scale;
        p->viewport_y = draw->viewport_y / (int32_t)render_scale;
        p->viewport_w = draw->viewport_width / (int32_t)render_scale;
        p->viewport_h = draw->viewport_height / (int32_t)render_scale;
        p->depth_range_near =
            (float)draw->depth_range_near_q16_16 / 65536.0f;
        p->depth_range_far =
            (float)draw->depth_range_far_q16_16 / 65536.0f;
        for (unsigned i = 0; i < 16u; ++i) {
            p->projection.m[i] = (float)draw->mvp_q16_16[i] / 65536.0f;
        }

        mygpu_begin(p, primitive);
        for (uint32_t i = 0; i < draw->vertex_count; ++i) {
            const struct mygpu_hw_model_vertex *vertex =
                &scene->model_vertices[draw->first_vertex + i];
            uint32_t resource_index =
                (vertex->flags & MYGPU_PRIMITIVE_TEXTURE_SLOT_MASK) >>
                MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;

            p->current_color = vertex->color;
            p->current_u = (float)vertex->u_q17_15 / 32768.0f;
            p->current_v = (float)vertex->v_q17_15 / 32768.0f;
            p->texture_enabled =
                (vertex->flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) != 0;
            if (p->texture_enabled) {
                if (resource_index >= scene->texture_resource_count) {
                    p->in_begin = false;
                    errno = EPROTO;
                    return -1;
                }
                p->bound_texture_slot = (uint16_t)(resource_index + 1u);
            } else {
                p->bound_texture_slot = 0;
            }
            mygpu_vertex3f(p,
                           (float)vertex->x_q16_16 / 65536.0f,
                           (float)vertex->y_q16_16 / 65536.0f,
                           (float)vertex->z_q16_16 / 65536.0f);
        }
        mygpu_end(p);
    }
    return 0;
}

int mygpu_pipeline_render_scene(struct mygpu_pipeline *p,
                                const struct mygpu_hw_scene *scene)
{
    return render_scene(p, scene, 1u);
}

int mygpu_pipeline_render_scene_scaled(struct mygpu_pipeline *p,
                                       const struct mygpu_hw_scene *scene,
                                       unsigned render_scale)
{
    struct mygpu_framebuffer present;
    struct mygpu_fragment_probe_request probe;
    float *saved_depth;
    size_t saved_depth_count;
    uint32_t *pixels;
    int width, height, rc, saved_errno;

    if (!p || !scene || (render_scale != 1u && render_scale != 2u) ||
        !p->fb.pixels || p->fb.width <= 0 || p->fb.height <= 0 ||
        p->fb.width % render_scale || p->fb.height % render_scale ||
        (uint64_t)p->fb.stride < (uint64_t)p->fb.width * 4u) {
        errno = EINVAL;
        return -1;
    }
    if (render_scale == 1u) {
        return render_scene(p, scene, 1u);
    }
    present = p->fb;
    width = present.width / (int)render_scale;
    height = present.height / (int)render_scale;
    if ((size_t)width > SIZE_MAX / (size_t)height / sizeof(*pixels)) {
        errno = EOVERFLOW;
        return -1;
    }
    pixels = calloc((size_t)width * height, sizeof(*pixels));
    if (!pixels) {
        return -1;
    }
    saved_depth = p->depth;
    saved_depth_count = p->depth_count;
    probe = p->fragment_probe;
    p->fragment_probe.x /= render_scale;
    p->fragment_probe.y /= render_scale;
    p->fb = (struct mygpu_framebuffer){
        .pixels = pixels, .stride = (uint32_t)width * 4u,
        .width = width, .height = height,
    };
    p->depth = NULL;
    p->depth_count = 0;
    rc = ensure_depth(p) ? render_scene(p, scene, render_scale) : -1;
    saved_errno = errno;
    if (rc == 0) {
        /* Sample once on the render grid, then reproduce the present blit. */
        for (int y = 0; y < present.height; ++y) {
            uint32_t *row = (uint32_t *)((uint8_t *)present.pixels +
                                        (size_t)y * present.stride);
            for (int x = 0; x < present.width; ++x) {
                row[x] = pixels[(size_t)(y / (int)render_scale) * width +
                                 x / (int)render_scale];
            }
        }
    }
    free(p->depth);
    free(pixels);
    p->fb = present;
    p->depth = saved_depth;
    p->depth_count = saved_depth_count;
    p->fragment_probe = probe;
    p->fragment_probe_result.x = probe.x;
    p->fragment_probe_result.y = probe.y;
    errno = saved_errno;
    return rc;
}

int mygpu_pipeline_copy_depth_q24(const struct mygpu_pipeline *p,
                                 int32_t *dst, size_t dst_count,
                                 size_t dst_stride_pixels)
{
    _Static_assert(sizeof(float) == sizeof(uint32_t) && FLT_RADIX == 2 &&
                   FLT_MANT_DIG == 24 && FLT_MAX_EXP == 128,
                   "depth export requires IEEE binary32 float");
    size_t width, height, source_count, span, source_bytes, output_bytes;
    uintptr_t source_begin, output_begin;

    if (!p || !dst || p->fb.width <= 0 || p->fb.height <= 0 ||
        (uintptr_t)dst % _Alignof(int32_t) != 0) {
        errno = EINVAL;
        return -1;
    }
    if (p->capture_scene || p->in_begin) {
        errno = EBUSY;
        return -1;
    }
    width = (size_t)p->fb.width;
    height = (size_t)p->fb.height;
    if (dst_stride_pixels < width) {
        errno = EINVAL;
        return -1;
    }
    if (width > SIZE_MAX / height / sizeof(*p->depth) ||
        dst_count > SIZE_MAX / sizeof(*dst) ||
        dst_stride_pixels > SIZE_MAX / sizeof(*dst) ||
        (height > 1 && dst_stride_pixels > (SIZE_MAX - width) / (height - 1))) {
        errno = EOVERFLOW;
        return -1;
    }
    source_count = width * height;
    span = (height - 1) * dst_stride_pixels + width;
    if (span > SIZE_MAX / sizeof(*dst)) {
        errno = EOVERFLOW;
        return -1;
    }
    if (dst_count < span) {
        errno = EINVAL;
        return -1;
    }
    if (!p->depth || p->depth_count != source_count) {
        errno = ENODATA;
        return -1;
    }
    if (!p->fb.pixels || (uint64_t)p->fb.stride < (uint64_t)width * 4u) {
        errno = EINVAL;
        return -1;
    }
    source_bytes = source_count * sizeof(*p->depth);
    output_bytes = span * sizeof(*dst);
    source_begin = (uintptr_t)p->depth;
    output_begin = (uintptr_t)dst;
    if (source_begin > UINTPTR_MAX - source_bytes ||
        output_begin > UINTPTR_MAX - output_bytes) {
        errno = EOVERFLOW;
        return -1;
    }
    if (output_begin < source_begin + source_bytes &&
        source_begin < output_begin + output_bytes) {
        errno = EINVAL;
        return -1;
    }
    /* Validate every source before writing. Check binary32 exponent bits:
     * -ffast-math can remove isfinite() despite invalid runtime data. NaN must
     * never reach llround(). This does not initialize a freshly bound depth
     * allocation or establish which frame last rendered into it. */
    for (size_t i = 0; i < source_count; ++i) {
        uint32_t bits;
        memcpy(&bits, &p->depth[i], sizeof(bits));
        if ((bits & UINT32_C(0x7f800000)) == UINT32_C(0x7f800000)) {
            errno = EDOM;
            return -1;
        }
    }
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            float depth = p->depth[y * width + x];
            dst[y * dst_stride_pixels + x] =
                depth == FLT_MAX ? INT32_MAX : scene_depth_coord(depth);
        }
    }
    return 0;
}

void mygpu_pipeline_set_fragment_probe(
    struct mygpu_pipeline *p,
    const struct mygpu_fragment_probe_request *request)
{
    if (!p) {
        return;
    }
    if (request) {
        p->fragment_probe = *request;
    } else {
        memset(&p->fragment_probe, 0, sizeof(p->fragment_probe));
    }
    memset(&p->fragment_probe_result, 0,
           sizeof(p->fragment_probe_result));
    p->fragment_probe_result.texture_index = UINT32_MAX;
    p->fragment_probe_result.x = p->fragment_probe.x;
    p->fragment_probe_result.y = p->fragment_probe.y;
}

bool mygpu_pipeline_get_fragment_probe(
    const struct mygpu_pipeline *p,
    struct mygpu_fragment_probe_result *result)
{
    if (!p || !result) {
        return false;
    }
    *result = p->fragment_probe_result;
    return result->valid;
}

void mygpu_draw_demo_triangle(struct mygpu_pipeline *p)
{
    if (!p) {
        return;
    }

    mygpu_clear_color(p, 16, 24, 32);
    mygpu_clear(p);
    mygpu_matrix_mode(p, MYGPU_PROJECTION);
    mygpu_load_identity(p);
    mygpu_matrix_mode(p, MYGPU_MODELVIEW);
    mygpu_load_identity(p);
    mygpu_begin(p, MYGPU_TRIANGLES);
    mygpu_color4ub(p, 232, 80, 48, 255);
    mygpu_vertex3f(p, 0.0f, 0.72f, 0.0f);
    mygpu_color4ub(p, 232, 80, 48, 255);
    mygpu_vertex3f(p, -0.72f, -0.68f, 0.0f);
    mygpu_color4ub(p, 232, 80, 48, 255);
    mygpu_vertex3f(p, 0.72f, -0.68f, 0.0f);
    mygpu_end(p);
}

void mygpu_draw_demo_cube(struct mygpu_pipeline *p, float angle_degrees)
{
    static const float vertices[8][3] = {
        {-1.0f, -1.0f, -1.0f},
        { 1.0f, -1.0f, -1.0f},
        { 1.0f,  1.0f, -1.0f},
        {-1.0f,  1.0f, -1.0f},
        {-1.0f, -1.0f,  1.0f},
        { 1.0f, -1.0f,  1.0f},
        { 1.0f,  1.0f,  1.0f},
        {-1.0f,  1.0f,  1.0f},
    };
    static const uint8_t triangles[12][3] = {
        {0, 1, 2}, {0, 2, 3},
        {4, 6, 5}, {4, 7, 6},
        {0, 3, 7}, {0, 7, 4},
        {1, 5, 6}, {1, 6, 2},
        {3, 2, 6}, {3, 6, 7},
        {0, 4, 5}, {0, 5, 1},
    };
    static const uint32_t colors[12] = {
        0xffe53935u, 0xff8e24aau,
        0xff3949abu, 0xff039be5u,
        0xff00897bu, 0xff43a047u,
        0xff7cb342u, 0xffc0ca33u,
        0xffffb300u, 0xfffb8c00u,
        0xff6d4c41u, 0xff757575u,
    };
    float aspect;

    if (!p || p->fb.width <= 0 || p->fb.height <= 0) {
        return;
    }

    aspect = (float)p->fb.width / (float)p->fb.height;
    mygpu_clear_color(p, 32, 32, 32);
    mygpu_clear(p);
    mygpu_matrix_mode(p, MYGPU_PROJECTION);
    mygpu_load_identity(p);
    mygpu_perspective(p, 42.0f, aspect, 0.1f, 100.0f);
    mygpu_matrix_mode(p, MYGPU_MODELVIEW);
    mygpu_load_identity(p);
    mygpu_look_at(p, 0.0f, 2.6f, 5.2f,
                  0.0f, 0.0f, 0.0f,
                  0.0f, 1.0f, 0.0f);
    mygpu_rotatef(p, angle_degrees, 0.0f, 1.0f, 0.0f);

    mygpu_begin(p, MYGPU_TRIANGLES);
    for (size_t i = 0; i < 12; ++i) {
        uint32_t color = colors[i];
        mygpu_color4ub(p, (uint8_t)((color >> 16) & 0xffu),
                       (uint8_t)((color >> 8) & 0xffu),
                       (uint8_t)(color & 0xffu),
                       (uint8_t)((color >> 24) & 0xffu));
        for (size_t j = 0; j < 3; ++j) {
            const float *v = vertices[triangles[i][j]];
            mygpu_vertex3f(p, v[0], v[1], v[2]);
        }
    }
    mygpu_end(p);
}
