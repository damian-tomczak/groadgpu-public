#include "mygpu.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <stdint.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define MYGPU_PI 3.14159265358979323846f
#define MYGPU_DEPTH_SCALE 16777216.0f

struct mat4 {
    float m[16];
};

struct projected_vertex {
    float sx;
    float sy;
    float depth;
    bool valid;
};

struct sorted_triangle {
    struct mygpu_hw_triangle tri;
    struct mygpu_hw_primitive prim;
    float depth;
};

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

static struct mat4 mat_perspective(float fovy_degrees, float aspect,
                                   float near_z, float far_z)
{
    struct mat4 m;
    float f = 1.0f / tanf((fovy_degrees * MYGPU_PI / 180.0f) * 0.5f);

    memset(&m, 0, sizeof(m));
    m.m[0] = f / aspect;
    m.m[5] = f;
    m.m[10] = (far_z + near_z) / (near_z - far_z);
    m.m[11] = (2.0f * far_z * near_z) / (near_z - far_z);
    m.m[14] = -1.0f;
    return m;
}

static struct mat4 mat_look_at(float eye_x, float eye_y, float eye_z,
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
    return m;
}

static struct mat4 mat_rotate_y(float degrees)
{
    struct mat4 m;
    float radians = degrees * MYGPU_PI / 180.0f;
    float c = cosf(radians);
    float s = sinf(radians);

    mat_identity(&m);
    m.m[0] = c;
    m.m[2] = s;
    m.m[8] = -s;
    m.m[10] = c;
    return m;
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

static int16_t screen_coord(float value)
{
    int rounded = (int)lrintf(value);

    return (int16_t)clamp_int(rounded, -32768, 32767);
}

static int32_t depth_coord(float value)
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

static struct projected_vertex project_vertex(const struct mat4 *mvp,
                                              const float vertex[3],
                                              int width, int height)
{
    struct projected_vertex out = {0};
    float in[4] = {vertex[0], vertex[1], vertex[2], 1.0f};
    float clip[4];
    float inv_w;
    float ndc_x;
    float ndc_y;
    float ndc_z;

    mat_apply(mvp, in, clip);
    if (fabsf(clip[3]) < 0.000001f) {
        return out;
    }

    inv_w = 1.0f / clip[3];
    ndc_x = clip[0] * inv_w;
    ndc_y = clip[1] * inv_w;
    ndc_z = clip[2] * inv_w;
    if (ndc_x < -2.0f || ndc_x > 2.0f ||
        ndc_y < -2.0f || ndc_y > 2.0f ||
        ndc_z < -2.0f || ndc_z > 2.0f) {
        return out;
    }

    out.sx = (ndc_x * 0.5f + 0.5f) * (float)width;
    out.sy = (0.5f - ndc_y * 0.5f) * (float)height;
    out.depth = ndc_z;
    out.valid = true;
    return out;
}

static void sort_far_to_near(struct sorted_triangle *tris, uint32_t count)
{
    for (uint32_t i = 0; i < count; ++i) {
        for (uint32_t j = i + 1; j < count; ++j) {
            if (tris[i].depth < tris[j].depth) {
                struct sorted_triangle tmp = tris[i];
                tris[i] = tris[j];
                tris[j] = tmp;
            }
        }
    }
}

void mygpu_hw_scene_init(struct mygpu_hw_scene *scene)
{
    if (!scene) {
        return;
    }
    memset(scene, 0, sizeof(*scene));
}

void mygpu_hw_scene_reset(struct mygpu_hw_scene *scene)
{
    if (!scene) {
        return;
    }
    scene->clear_color = 0;
    scene->indexed_draw = false;
    scene->model_space = false;
    scene->texture_enabled = false;
    scene->texture_table_generation = 0;
    scene->texture_resource_count = 0;
    scene->vertex_count = 0;
    scene->triangle_count = 0;
    scene->draw_count = 0;
}

void mygpu_hw_scene_destroy(struct mygpu_hw_scene *scene)
{
    if (!scene) {
        return;
    }
    free(scene->texture_resources);
    free(scene->vertices);
    free(scene->primitives);
    free(scene->triangles);
    free(scene->model_vertices);
    free(scene->draws);
    memset(scene, 0, sizeof(*scene));
}

static uint32_t model_capacity_for(uint32_t current, uint32_t required)
{
    uint32_t capacity = current ? current : 64u;

    while (capacity < required) {
        if (capacity > UINT32_MAX / 2u) {
            return required;
        }
        capacity *= 2u;
    }
    return capacity;
}

int mygpu_hw_scene_reserve_model(struct mygpu_hw_scene *scene,
                                 uint32_t vertex_capacity,
                                 uint32_t draw_capacity)
{
    struct mygpu_hw_model_vertex *vertices;
    struct mygpu_hw_draw *draws;
    uint32_t new_capacity;

    if (!scene) {
        errno = EINVAL;
        return -1;
    }

    if (vertex_capacity > scene->model_vertex_capacity) {
        new_capacity = model_capacity_for(scene->model_vertex_capacity,
                                          vertex_capacity);
        vertices = realloc(scene->model_vertices,
                           (size_t)new_capacity * sizeof(*vertices));
        if (!vertices) {
            return -1;
        }
        scene->model_vertices = vertices;
        scene->model_vertex_capacity = new_capacity;
    }

    if (draw_capacity > scene->draw_capacity) {
        new_capacity = model_capacity_for(scene->draw_capacity,
                                          draw_capacity);
        draws = realloc(scene->draws,
                        (size_t)new_capacity * sizeof(*draws));
        if (!draws) {
            return -1;
        }
        scene->draws = draws;
        scene->draw_capacity = new_capacity;
    }

    return 0;
}

int mygpu_hw_scene_reserve(struct mygpu_hw_scene *scene,
                           uint32_t vertex_capacity,
                           uint32_t triangle_capacity)
{
    struct mygpu_hw_vertex *vertices;
    struct mygpu_hw_primitive *primitives;
    struct mygpu_hw_triangle *triangles;

    if (!scene) {
        errno = EINVAL;
        return -1;
    }

    if (vertex_capacity > scene->vertex_capacity) {
        vertices = realloc(scene->vertices,
                           (size_t)vertex_capacity * sizeof(*vertices));
        if (!vertices) {
            return -1;
        }
        scene->vertices = vertices;
        scene->vertex_capacity = vertex_capacity;
    }

    if (triangle_capacity > scene->primitive_capacity) {
        primitives = realloc(scene->primitives,
                             (size_t)triangle_capacity * sizeof(*primitives));
        if (!primitives) {
            return -1;
        }
        scene->primitives = primitives;
        scene->primitive_capacity = triangle_capacity;
    }

    if (triangle_capacity > scene->triangle_capacity) {
        triangles = realloc(scene->triangles,
                            (size_t)triangle_capacity * sizeof(*triangles));
        if (!triangles) {
            return -1;
        }
        scene->triangles = triangles;
        scene->triangle_capacity = triangle_capacity;
    }

    return 0;
}

int mygpu_build_demo_triangle_scene(struct mygpu_hw_scene *scene,
                                    int width, int height)
{
    if (!scene || width <= 0 || height <= 0) {
        errno = EINVAL;
        return -1;
    }

    mygpu_hw_scene_reset(scene);
    if (mygpu_hw_scene_reserve(scene, 3, 1) != 0) {
        return -1;
    }

    scene->clear_color = 0xff101820u;
    scene->indexed_draw = true;
    scene->vertex_count = 3;
    scene->triangle_count = 1;
    scene->vertices[0].x = screen_coord((float)width * 0.5f);
    scene->vertices[0].y = screen_coord((float)height * 0.125f);
    scene->vertices[0].z = 0;
    scene->vertices[0].u = 32768u;
    scene->vertices[0].v = 0;
    scene->vertices[1].x = screen_coord((float)width * 0.125f);
    scene->vertices[1].y = screen_coord((float)height * 0.875f);
    scene->vertices[1].z = 0;
    scene->vertices[1].u = 0;
    scene->vertices[1].v = 65535u;
    scene->vertices[2].x = screen_coord((float)width * 0.875f);
    scene->vertices[2].y = screen_coord((float)height * 0.875f);
    scene->vertices[2].z = 0;
    scene->vertices[2].u = 65535u;
    scene->vertices[2].v = 65535u;
    scene->primitives[0].i0 = 0;
    scene->primitives[0].i1 = 1;
    scene->primitives[0].i2 = 2;
    scene->primitives[0].pipeline_state_low =
        (uint16_t)MYGPU_PIPELINE_STATE_DEFAULT;
    scene->primitives[0].color = 0xffe85030u;
    scene->primitives[0].flags =
        MYGPU_PIPELINE_STATE_DEFAULT & 0xffff0000u;
    scene->triangles[0].x0 = scene->vertices[0].x;
    scene->triangles[0].y0 = scene->vertices[0].y;
    scene->triangles[0].z0 = scene->vertices[0].z;
    scene->triangles[0].x1 = scene->vertices[1].x;
    scene->triangles[0].y1 = scene->vertices[1].y;
    scene->triangles[0].z1 = scene->vertices[1].z;
    scene->triangles[0].x2 = scene->vertices[2].x;
    scene->triangles[0].y2 = scene->vertices[2].y;
    scene->triangles[0].z2 = scene->vertices[2].z;
    scene->triangles[0].color = 0xffe85030u;
    return 0;
}

int mygpu_build_demo_cube_scene(struct mygpu_hw_scene *scene,
                                int width, int height,
                                float angle_degrees)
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
    struct projected_vertex projected[8];
    struct sorted_triangle sorted[12];
    struct mat4 projection;
    struct mat4 view;
    struct mat4 model;
    struct mat4 view_model;
    struct mat4 mvp;
    uint32_t count = 0;
    float aspect;

    if (!scene || width <= 0 || height <= 0) {
        errno = EINVAL;
        return -1;
    }

    mygpu_hw_scene_reset(scene);
    if (mygpu_hw_scene_reserve(scene, 8, 12) != 0) {
        return -1;
    }

    scene->indexed_draw = true;
    scene->vertex_count = 8;
    aspect = (float)width / (float)height;
    projection = mat_perspective(42.0f, aspect, 0.1f, 100.0f);
    view = mat_look_at(0.0f, 2.6f, 5.2f,
                       0.0f, 0.0f, 0.0f,
                       0.0f, 1.0f, 0.0f);
    model = mat_rotate_y(angle_degrees);
    mat_mul(&view_model, &view, &model);
    mat_mul(&mvp, &projection, &view_model);

    for (size_t i = 0; i < 8; ++i) {
        projected[i] = project_vertex(&mvp, vertices[i], width, height);
        scene->vertices[i].x = screen_coord(projected[i].sx);
        scene->vertices[i].y = screen_coord(projected[i].sy);
        scene->vertices[i].z = depth_coord(projected[i].depth);
        scene->vertices[i].u = 0;
        scene->vertices[i].v = 0;
    }

    for (size_t i = 0; i < 12; ++i) {
        const struct projected_vertex *a = &projected[triangles[i][0]];
        const struct projected_vertex *b = &projected[triangles[i][1]];
        const struct projected_vertex *c = &projected[triangles[i][2]];

        if (!a->valid || !b->valid || !c->valid) {
            continue;
        }

        sorted[count].tri.x0 = screen_coord(a->sx);
        sorted[count].tri.y0 = screen_coord(a->sy);
        sorted[count].tri.z0 = depth_coord(a->depth);
        sorted[count].tri.x1 = screen_coord(b->sx);
        sorted[count].tri.y1 = screen_coord(b->sy);
        sorted[count].tri.z1 = depth_coord(b->depth);
        sorted[count].tri.x2 = screen_coord(c->sx);
        sorted[count].tri.y2 = screen_coord(c->sy);
        sorted[count].tri.z2 = depth_coord(c->depth);
        sorted[count].tri.color = colors[i];
        sorted[count].prim.i0 = triangles[i][0];
        sorted[count].prim.i1 = triangles[i][1];
        sorted[count].prim.i2 = triangles[i][2];
        sorted[count].prim.pipeline_state_low =
            (uint16_t)MYGPU_PIPELINE_STATE_DEFAULT;
        sorted[count].prim.color = colors[i];
        sorted[count].prim.flags =
            MYGPU_PIPELINE_STATE_DEFAULT & 0xffff0000u;
        sorted[count].depth = (a->depth + b->depth + c->depth) / 3.0f;
        ++count;
    }

    sort_far_to_near(sorted, count);
    scene->clear_color = 0xff202020u;
    scene->triangle_count = count;
    for (uint32_t i = 0; i < count; ++i) {
        scene->triangles[i] = sorted[i].tri;
        scene->primitives[i] = sorted[i].prim;
    }
    return 0;
}
