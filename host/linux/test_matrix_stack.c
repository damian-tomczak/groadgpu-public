#include "groad_umd.h"

#include <math.h>
#include <stdio.h>

#define MATRIX_EPSILON 0.00001f
#define TEST_WIDTH 100
#define TEST_HEIGHT 100

static const float identity[16] = {
    1.0f, 0.0f, 0.0f, 0.0f,
    0.0f, 1.0f, 0.0f, 0.0f,
    0.0f, 0.0f, 1.0f, 0.0f,
    0.0f, 0.0f, 0.0f, 1.0f,
};

static int expect_matrix(const char *name, const float actual[16],
                         const float expected[16])
{
    for (int i = 0; i < 16; ++i) {
        if (fabsf(actual[i] - expected[i]) > MATRIX_EPSILON) {
            fprintf(stderr, "%s: element %d expected %.7f, got %.7f\n",
                    name, i, expected[i], actual[i]);
            return -1;
        }
    }
    return 0;
}

static int get_and_expect(struct mygpu_pipeline *pipeline,
                          enum mygpu_matrix_name name,
                          const char *label, const float expected[16])
{
    float actual[16] = {0};

    mygpu_get_floatv(pipeline, name, actual);
    return expect_matrix(label, actual, expected);
}

static int test_load_get_and_postmultiply(struct mygpu_pipeline *pipeline)
{
    static const float arbitrary[16] = {
         1.0f,  2.0f,  3.0f,  4.0f,
         5.0f,  6.0f,  7.0f,  8.0f,
         9.0f, 10.0f, 11.0f, 12.0f,
        13.0f, 14.0f, 15.0f, 16.0f,
    };
    static const float translated_scaled[16] = {
        2.0f, 0.0f, 0.0f, 0.0f,
        0.0f, 3.0f, 0.0f, 0.0f,
        0.0f, 0.0f, 4.0f, 0.0f,
        1.0f, 2.0f, 3.0f, 1.0f,
    };

    mygpu_matrix_mode(pipeline, MYGPU_MODELVIEW);
    mygpu_load_matrixf(pipeline, arbitrary);
    if (get_and_expect(pipeline, MYGPU_MODELVIEW_MATRIX,
                       "load/get column-major round-trip", arbitrary) != 0) {
        return -1;
    }

    mygpu_load_identity(pipeline);
    mygpu_translatef(pipeline, 1.0f, 2.0f, 3.0f);
    mygpu_scalef(pipeline, 2.0f, 3.0f, 4.0f);
    return get_and_expect(pipeline, MYGPU_MODELVIEW_MATRIX,
                          "translate then scale", translated_scaled);
}

static int test_dynamic_and_independent_stacks(struct mygpu_pipeline *pipeline)
{
    static const float modelview_expected[16] = {
        1.0f, 0.0f, 0.0f, 0.0f,
        0.0f, 1.0f, 0.0f, 0.0f,
        0.0f, 0.0f, 1.0f, 0.0f,
        0.25f, 0.50f, 0.75f, 1.0f,
    };

    mygpu_matrix_mode(pipeline, MYGPU_MODELVIEW);
    mygpu_load_identity(pipeline);
    for (int i = 0; i < 128; ++i) {
        mygpu_push_matrix(pipeline);
        mygpu_translatef(pipeline, 0.001f, 0.0f, 0.0f);
    }
    for (int i = 0; i < 128; ++i) {
        mygpu_pop_matrix(pipeline);
    }
    mygpu_pop_matrix(pipeline);
    if (get_and_expect(pipeline, MYGPU_MODELVIEW_MATRIX,
                       "dynamic stack and underflow", identity) != 0) {
        return -1;
    }

    mygpu_translatef(pipeline, 0.25f, 0.50f, 0.75f);
    mygpu_matrix_mode(pipeline, MYGPU_PROJECTION);
    mygpu_load_identity(pipeline);
    mygpu_push_matrix(pipeline);
    mygpu_scalef(pipeline, 2.0f, 3.0f, 4.0f);
    mygpu_pop_matrix(pipeline);
    if (get_and_expect(pipeline, MYGPU_PROJECTION_MATRIX,
                       "projection stack", identity) != 0) {
        return -1;
    }
    return get_and_expect(pipeline, MYGPU_MODELVIEW_MATRIX,
                          "independent modelview stack", modelview_expected);
}

static int test_frustum_and_ortho(struct mygpu_pipeline *pipeline)
{
    static const float frustum_expected[16] = {
        0.5f, 0.0f,  0.0f,  0.0f,
        0.0f, 0.5f,  0.0f,  0.0f,
        0.0f, 0.5f, -1.2f, -1.0f,
        0.0f, 0.0f, -2.2f,  0.0f,
    };
    static const float ortho_expected[16] = {
         0.25f, 0.0f,  0.0f, 0.0f,
         0.0f, 0.25f,  0.0f, 0.0f,
         0.0f, 0.0f, -0.25f, 0.0f,
        -0.5f, 0.0f, -0.25f, 1.0f,
    };

    mygpu_matrix_mode(pipeline, MYGPU_PROJECTION);
    mygpu_load_identity(pipeline);
    mygpu_frustum(pipeline, -2.0, 2.0, -1.0, 3.0, 1.0, 11.0);
    if (get_and_expect(pipeline, MYGPU_PROJECTION_MATRIX,
                       "frustum", frustum_expected) != 0) {
        return -1;
    }

    mygpu_load_identity(pipeline);
    mygpu_ortho(pipeline, -2.0, 6.0, -4.0, 4.0, -3.0, 5.0);
    if (get_and_expect(pipeline, MYGPU_PROJECTION_MATRIX,
                       "ortho", ortho_expected) != 0) {
        return -1;
    }

    mygpu_load_identity(pipeline);
    mygpu_frustum(pipeline, 1.0, 1.0, -1.0, 1.0, 1.0, 10.0);
    mygpu_ortho(pipeline, -1.0, 1.0, 2.0, 2.0, -1.0, 1.0);
    return get_and_expect(pipeline, MYGPU_PROJECTION_MATRIX,
                          "invalid projections are no-op", identity);
}

static int test_ortho_vertex_transform(struct mygpu_pipeline *pipeline)
{
    struct mygpu_hw_scene scene;
    int result = -1;

    mygpu_hw_scene_init(&scene);
    mygpu_viewport(pipeline, 0, 0, TEST_WIDTH, TEST_HEIGHT);
    mygpu_matrix_mode(pipeline, MYGPU_PROJECTION);
    mygpu_load_identity(pipeline);
    mygpu_ortho(pipeline, 0.0, TEST_WIDTH, TEST_HEIGHT, 0.0, -1.0, 1.0);
    mygpu_matrix_mode(pipeline, MYGPU_MODELVIEW);
    mygpu_load_identity(pipeline);

    if (mygpu_pipeline_begin_scene_capture(pipeline, &scene) != 0) {
        goto out;
    }
    mygpu_begin(pipeline, MYGPU_TRIANGLES);
    mygpu_vertex3f(pipeline, 10.0f, 20.0f, 0.0f);
    mygpu_vertex3f(pipeline, 70.0f, 20.0f, 0.0f);
    mygpu_vertex3f(pipeline, 10.0f, 80.0f, 0.0f);
    mygpu_end(pipeline);
    if (mygpu_pipeline_end_scene_capture(pipeline) != 0) {
        goto out;
    }

    if (!scene.model_space || scene.vertex_count != 3u ||
        scene.triangle_count != 1u || scene.draw_count != 1u ||
        scene.model_vertices[0].x_q16_16 != 10 * 65536 ||
        scene.model_vertices[0].y_q16_16 != 20 * 65536 ||
        scene.model_vertices[1].x_q16_16 != 70 * 65536 ||
        scene.model_vertices[1].y_q16_16 != 20 * 65536 ||
        scene.model_vertices[2].x_q16_16 != 10 * 65536 ||
        scene.model_vertices[2].y_q16_16 != 80 * 65536 ||
        scene.draws[0].mvp_q16_16[0] != 1311 ||
        scene.draws[0].mvp_q16_16[3] != -65536 ||
        scene.draws[0].mvp_q16_16[5] != -1311 ||
        scene.draws[0].mvp_q16_16[7] != 65536 ||
        scene.draws[0].viewport_width != TEST_WIDTH ||
        scene.draws[0].viewport_height != TEST_HEIGHT) {
        fprintf(stderr, "ortho state was not captured for hardware transform\n");
        goto out;
    }
    result = 0;

out:
    mygpu_hw_scene_destroy(&scene);
    return result;
}

static int test_public_umd_api(void)
{
    static const float loaded[16] = {
        2.0f, 0.0f, 0.0f, 0.0f,
        0.0f, 3.0f, 0.0f, 0.0f,
        0.0f, 0.0f, 4.0f, 0.0f,
        0.1f, 0.2f, 0.3f, 1.0f,
    };
    static const float translated[16] = {
        1.0f, 0.0f, 0.0f, 0.0f,
        0.0f, 1.0f, 0.0f, 0.0f,
        0.0f, 0.0f, 1.0f, 0.0f,
        0.5f, 0.0f, 0.0f, 1.0f,
    };
    static const float symmetric_ortho[16] = {
        1.0f, 0.0f,  0.0f, 0.0f,
        0.0f, 1.0f,  0.0f, 0.0f,
        0.0f, 0.0f, -1.0f, 0.0f,
        0.0f, 0.0f,  0.0f, 1.0f,
    };
    struct groad_context *ctx = groad_create_context(TEST_WIDTH, TEST_HEIGHT);
    float actual[16] = {0};
    int result = -1;

    if (!ctx) {
        return -1;
    }

    groadMatrixMode(ctx, GROAD_MODELVIEW);
    groadLoadMatrixf(ctx, loaded);
    groadGetFloatv(ctx, GROAD_MODELVIEW_MATRIX, actual);
    if (expect_matrix("public load/get", actual, loaded) != 0) {
        goto out;
    }

    groadLoadIdentity(ctx);
    groadPushMatrix(ctx);
    groadTranslatef(ctx, 0.5f, 0.0f, 0.0f);
    groadGetFloatv(ctx, GROAD_MODELVIEW_MATRIX, actual);
    if (expect_matrix("public push/translate", actual, translated) != 0) {
        goto out;
    }
    groadPopMatrix(ctx);
    groadScalef(ctx, 1.0f, 1.0f, 1.0f);
    groadGetFloatv(ctx, GROAD_MODELVIEW_MATRIX, actual);
    if (expect_matrix("public pop/scale", actual, identity) != 0) {
        goto out;
    }

    groadMatrixMode(ctx, GROAD_PROJECTION);
    groadLoadIdentity(ctx);
    groadFrustum(ctx, -1.0, 1.0, -1.0, 1.0, 1.0, 10.0);
    groadLoadIdentity(ctx);
    groadOrtho(ctx, -1.0, 1.0, -1.0, 1.0, -1.0, 1.0);
    groadGetFloatv(ctx, GROAD_PROJECTION_MATRIX, actual);
    if (expect_matrix("public frustum/ortho", actual,
                      symmetric_ortho) != 0) {
        goto out;
    }

    result = 0;

out:
    groad_destroy_context(ctx);
    return result;
}

int main(void)
{
    struct mygpu_pipeline *pipeline =
        mygpu_pipeline_create(TEST_WIDTH, TEST_HEIGHT);

    if (!pipeline) {
        perror("mygpu_pipeline_create");
        return 1;
    }

    if (get_and_expect(pipeline, MYGPU_MODELVIEW_MATRIX,
                       "initial modelview", identity) != 0 ||
        get_and_expect(pipeline, MYGPU_PROJECTION_MATRIX,
                       "initial projection", identity) != 0 ||
        test_load_get_and_postmultiply(pipeline) != 0 ||
        test_dynamic_and_independent_stacks(pipeline) != 0 ||
        test_frustum_and_ortho(pipeline) != 0 ||
        test_ortho_vertex_transform(pipeline) != 0 ||
        test_public_umd_api() != 0) {
        mygpu_pipeline_destroy(pipeline);
        return 1;
    }

    mygpu_pipeline_destroy(pipeline);
    puts("PASS OpenGL-like matrix stack and transforms");
    return 0;
}
