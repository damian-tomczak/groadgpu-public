#include "mygpu.h"
#include "mygpu_cmd.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>

#define TEST_WIDTH 100
#define TEST_HEIGHT 100

struct test_vertex {
    float x;
    float y;
};

struct primitive_case {
    const char *name;
    enum mygpu_primitive primitive;
    uint32_t vertex_count;
    uint32_t triangle_count;
};

static const struct test_vertex test_vertices[] = {
    {-0.80f, -0.70f},
    {-0.55f,  0.65f},
    {-0.25f, -0.45f},
    { 0.05f,  0.75f},
    { 0.30f, -0.60f},
    { 0.55f,  0.50f},
    { 0.75f, -0.30f},
    { 0.90f,  0.20f},
};

static uint32_t expected_color(uint8_t vertex_index)
{
    return 0xff000000u | ((uint32_t)(16u + vertex_index) << 16) |
           ((uint32_t)(32u + vertex_index) << 8) |
           (uint32_t)(48u + vertex_index);
}

static uint32_t expected_topology(enum mygpu_primitive primitive)
{
    static const uint32_t topologies[] = {
        MYGPU_DRAW_TRIANGLES,
        MYGPU_DRAW_QUADS,
        MYGPU_DRAW_TRIANGLE_STRIP,
        MYGPU_DRAW_TRIANGLE_FAN,
        MYGPU_DRAW_POLYGON,
    };

    return topologies[primitive];
}

static int verify_case(struct mygpu_pipeline *pipeline,
                       struct mygpu_hw_scene *scene,
                       const struct primitive_case *test)
{
    if (mygpu_pipeline_begin_scene_capture(pipeline, scene) != 0) {
        fprintf(stderr, "%s: failed to begin capture\n", test->name);
        return -1;
    }

    mygpu_begin(pipeline, test->primitive);
    for (uint32_t i = 0; i < test->vertex_count; ++i) {
        mygpu_color4ub(pipeline, (uint8_t)(16u + i),
                      (uint8_t)(32u + i), (uint8_t)(48u + i), 255u);
        mygpu_vertex3f(pipeline, test_vertices[i].x, test_vertices[i].y,
                       0.0f);
    }
    mygpu_end(pipeline);

    if (mygpu_pipeline_end_scene_capture(pipeline) != 0) {
        fprintf(stderr, "%s: capture failed\n", test->name);
        return -1;
    }
    if (scene->triangle_count != test->triangle_count ||
        scene->vertex_count != test->vertex_count ||
        scene->draw_count != 1u || !scene->model_space) {
        fprintf(stderr,
                "%s: expected %u triangles/%u vertices, got %u/%u\n",
                test->name, test->triangle_count,
                test->vertex_count, scene->triangle_count,
                scene->vertex_count);
        return -1;
    }
    if (scene->draws[0].first_vertex != 0u ||
        scene->draws[0].vertex_count != test->vertex_count ||
        scene->draws[0].topology != expected_topology(test->primitive) ||
        scene->draws[0].viewport_width != TEST_WIDTH ||
        scene->draws[0].viewport_height != TEST_HEIGHT) {
        fprintf(stderr, "%s: invalid hardware draw packet\n", test->name);
        return -1;
    }

    for (uint32_t i = 0; i < test->vertex_count; ++i) {
        const struct mygpu_hw_model_vertex *vertex =
            &scene->model_vertices[i];

        if (vertex->x_q16_16 !=
                (int32_t)lrintf(test_vertices[i].x * 65536.0f) ||
            vertex->y_q16_16 !=
                (int32_t)lrintf(test_vertices[i].y * 65536.0f) ||
            vertex->z_q16_16 != 0 ||
            vertex->color != expected_color((uint8_t)i)) {
            fprintf(stderr, "%s: invalid model vertex %u\n", test->name, i);
            return -1;
        }
    }

    printf("PASS %-14s vertices=%u triangles=%u\n", test->name,
           test->vertex_count, test->triangle_count);
    return 0;
}

static int verify_incomplete(struct mygpu_pipeline *pipeline,
                             struct mygpu_hw_scene *scene,
                             enum mygpu_primitive primitive,
                             uint32_t vertex_count)
{
    if (mygpu_pipeline_begin_scene_capture(pipeline, scene) != 0) {
        return -1;
    }
    mygpu_begin(pipeline, primitive);
    for (uint32_t i = 0; i < vertex_count; ++i) {
        mygpu_vertex3f(pipeline, test_vertices[i].x, test_vertices[i].y, 0.0f);
    }
    mygpu_end(pipeline);
    if (mygpu_pipeline_end_scene_capture(pipeline) != 0) {
        return -1;
    }
    return scene->triangle_count == 0u ? 0 : -1;
}

int main(void)
{
    static const struct primitive_case cases[] = {
        {"triangles", MYGPU_TRIANGLES, 6u, 2u},
        {"quads", MYGPU_QUADS, 8u, 4u},
        {"triangle-strip", MYGPU_TRIANGLE_STRIP, 6u, 4u},
        {"triangle-fan", MYGPU_TRIANGLE_FAN, 6u, 4u},
        {"polygon", MYGPU_POLYGON, 6u, 4u},
    };
    struct mygpu_pipeline *pipeline;
    struct mygpu_hw_scene scene;
    int result = 0;

    mygpu_hw_scene_init(&scene);
    pipeline = mygpu_pipeline_create(TEST_WIDTH, TEST_HEIGHT);
    if (!pipeline) {
        perror("mygpu_pipeline_create");
        return 1;
    }

    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        if (verify_case(pipeline, &scene, &cases[i]) != 0) {
            result = 1;
            break;
        }
    }

    if (result == 0 &&
        (verify_incomplete(pipeline, &scene, MYGPU_TRIANGLES, 2u) != 0 ||
         verify_incomplete(pipeline, &scene, MYGPU_QUADS, 3u) != 0 ||
         verify_incomplete(pipeline, &scene, MYGPU_TRIANGLE_STRIP, 2u) != 0 ||
         verify_incomplete(pipeline, &scene, MYGPU_TRIANGLE_FAN, 2u) != 0 ||
         verify_incomplete(pipeline, &scene, MYGPU_POLYGON, 2u) != 0)) {
        fprintf(stderr, "incomplete primitive emitted a triangle\n");
        result = 1;
    }

    if (result == 0) {
        puts("PASS incomplete primitives are ignored");
    }

    mygpu_pipeline_destroy(pipeline);
    mygpu_hw_scene_destroy(&scene);
    return result;
}
