#include "mygpu.h"
#include "mygpu_cmd.h"

#include <drm/groad_drm.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define WIDTH 16
#define HEIGHT 16

static void draw_test_triangle(struct mygpu_pipeline *pipeline)
{
    mygpu_begin(pipeline, MYGPU_TRIANGLES);
    mygpu_tex_coord2f(pipeline, 0.0f, 0.0f);
    mygpu_vertex3f(pipeline, -1.0f, -1.0f, 0.0f);
    mygpu_tex_coord2f(pipeline, 1.0f, 0.0f);
    mygpu_vertex3f(pipeline, 1.0f, -1.0f, 0.0f);
    mygpu_tex_coord2f(pipeline, 0.5f, 1.0f);
    mygpu_vertex3f(pipeline, 0.0f, 1.0f, 0.0f);
    mygpu_end(pipeline);
}

static void draw_depth_triangle(struct mygpu_pipeline *pipeline, float z)
{
    mygpu_begin(pipeline, MYGPU_TRIANGLES);
    mygpu_vertex3f(pipeline, -1.0f, -1.0f, z);
    mygpu_vertex3f(pipeline, 1.0f, -1.0f, z);
    mygpu_vertex3f(pipeline, 0.0f, 1.0f, z);
    mygpu_end(pipeline);
}

static uint32_t center_pixel(const struct mygpu_framebuffer *fb)
{
    const uint32_t *pixels = fb->pixels;

    return pixels[(HEIGHT / 2) * WIDTH + WIDTH / 2];
}

static int check_software_fragment_state(struct mygpu_pipeline *pipeline,
                                         struct mygpu_framebuffer *fb)
{
    mygpu_disable(pipeline, MYGPU_TEXTURE_2D);
    mygpu_disable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_depth_mask(pipeline, true);
    mygpu_enable(pipeline, MYGPU_ALPHA_TEST);
    mygpu_alpha_func(pipeline, MYGPU_GREATER, 0.25f);
    mygpu_enable(pipeline, MYGPU_BLEND);
    if (mygpu_blend_func(pipeline, MYGPU_SRC_ALPHA,
                         MYGPU_ONE_MINUS_SRC_ALPHA) != 0) {
        return -1;
    }

    mygpu_clear_color(pipeline, 0, 0, 255);
    mygpu_clear(pipeline);
    mygpu_color4ub(pipeline, 255, 0, 0, 128);
    draw_test_triangle(pipeline);
    if (center_pixel(fb) != 0xff80007fu) {
        fprintf(stderr, "unexpected alpha blend result: 0x%08x\n",
                center_pixel(fb));
        return -1;
    }

    mygpu_alpha_func(pipeline, MYGPU_GREATER, 0.75f);
    mygpu_clear(pipeline);
    draw_test_triangle(pipeline);
    if (center_pixel(fb) != 0xff0000ffu) {
        fprintf(stderr, "alpha test did not reject fragment: 0x%08x\n",
                center_pixel(fb));
        return -1;
    }
    return 0;
}

static int check_depth_reject_probe(struct mygpu_pipeline *pipeline)
{
    const struct mygpu_fragment_probe_request request = {
        .enabled = true,
        .x = WIDTH / 2,
        .y = HEIGHT / 2,
    };
    struct mygpu_fragment_probe_result result = {0};
    const uint32_t expected_pipeline =
        MYGPU_PIPELINE_DEPTH_TEST_ENABLE |
        MYGPU_PIPELINE_DEPTH_WRITE_ENABLE |
        (MYGPU_COMPARE_LEQUAL << MYGPU_PIPELINE_DEPTH_FUNC_SHIFT);
    const uint32_t depth_pipeline_mask =
        MYGPU_PIPELINE_DEPTH_TEST_ENABLE |
        MYGPU_PIPELINE_DEPTH_WRITE_ENABLE |
        MYGPU_PIPELINE_DEPTH_FUNC_MASK;

    mygpu_viewport(pipeline, 0, 0, WIDTH, HEIGHT);
    mygpu_matrix_mode(pipeline, MYGPU_PROJECTION);
    mygpu_load_identity(pipeline);
    mygpu_matrix_mode(pipeline, MYGPU_MODELVIEW);
    mygpu_load_identity(pipeline);
    mygpu_disable(pipeline, MYGPU_TEXTURE_2D);
    mygpu_disable(pipeline, MYGPU_ALPHA_TEST);
    mygpu_disable(pipeline, MYGPU_BLEND);
    mygpu_enable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_depth_mask(pipeline, true);
    mygpu_depth_func(pipeline, MYGPU_LEQUAL);
    mygpu_clear(pipeline);
    draw_depth_triangle(pipeline, -0.5f);

    mygpu_pipeline_set_fragment_probe(pipeline, &request);
    draw_depth_triangle(pipeline, 0.5f);
    (void)mygpu_pipeline_get_fragment_probe(pipeline, &result);
    mygpu_pipeline_set_fragment_probe(pipeline, NULL);

    if (!result.depth_reject_valid ||
        !(result.depth_reject_status &
          GROAD_FRAGMENT_STATUS_COVERAGE_PASS) ||
        (result.depth_reject_status & GROAD_FRAGMENT_STATUS_DEPTH_PASS) ||
        (result.depth_reject_pipeline_state & depth_pipeline_mask) !=
            expected_pipeline ||
        result.depth_reject_incoming <= result.depth_reject_stored) {
        fprintf(stderr,
                "depth reject probe invalid: status=0x%08x triangle=%u "
                "pipeline=0x%08x incoming=%d stored=%d\n",
                result.depth_reject_status,
                result.depth_reject_triangle,
                result.depth_reject_pipeline_state,
                result.depth_reject_incoming,
                result.depth_reject_stored);
        return -1;
    }
    return 0;
}

static int check_single_channel_textures(struct mygpu_pipeline *pipeline,
                                         struct mygpu_framebuffer *fb)
{
    static const struct {
        int internal_format;
        enum mygpu_pixel_format format;
        uint8_t value;
        uint32_t expected;
    } cases[] = {
        {1, MYGPU_LUMINANCE, 0x60, 0xff606060u},
        {MYGPU_ALPHA, MYGPU_ALPHA, 0x40, 0x40ffffffu},
        {MYGPU_INTENSITY, MYGPU_INTENSITY, 0x20, 0x20202020u},
    };
    const struct mygpu_fragment_probe_request probe_request = {
        .enabled = true,
        .x = WIDTH / 2,
        .y = HEIGHT / 2,
    };
    struct mygpu_fragment_probe_result probe = {0};
    uint32_t texture = 0;

    if (mygpu_gen_textures(pipeline, 1, &texture) != 0 ||
        mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, texture) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MIN_FILTER,
                             (float)MYGPU_NEAREST) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MAG_FILTER,
                             (float)MYGPU_NEAREST) != 0 ||
        mygpu_tex_envf(pipeline, MYGPU_TEXTURE_ENV,
                       MYGPU_TEXTURE_ENV_MODE, MYGPU_REPLACE) != 0) {
        return -1;
    }

    mygpu_disable(pipeline, MYGPU_ALPHA_TEST);
    mygpu_disable(pipeline, MYGPU_BLEND);
    mygpu_disable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_enable(pipeline, MYGPU_TEXTURE_2D);
    mygpu_color4ub(pipeline, 255, 255, 255, 255);
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        if (mygpu_tex_image_2d(
                pipeline, MYGPU_TEXTURE_2D, 0, cases[i].internal_format,
                1, 1, 0, cases[i].format, MYGPU_UNSIGNED_BYTE,
                &cases[i].value) != 0) {
            return -1;
        }
        mygpu_clear(pipeline);
        draw_test_triangle(pipeline);
        if (center_pixel(fb) != cases[i].expected) {
            fprintf(stderr,
                    "single-channel format %u produced 0x%08x, expected 0x%08x\n",
                    (unsigned)cases[i].format, center_pixel(fb),
                    cases[i].expected);
            return -1;
        }
    }
    mygpu_pipeline_set_fragment_probe(pipeline, &probe_request);
    mygpu_clear(pipeline);
    draw_test_triangle(pipeline);
    (void)mygpu_pipeline_get_fragment_probe(pipeline, &probe);
    mygpu_pipeline_set_fragment_probe(pipeline, NULL);
    if (!probe.valid || !probe.textured || probe.texture_index != 0u ||
        (probe.pipeline_state & MYGPU_PIPELINE_TEX_ENV_MASK) !=
            (MYGPU_TEX_ENV_REPLACE << MYGPU_PIPELINE_TEX_ENV_SHIFT) ||
        (probe.u_dx == 0 && probe.u_dy == 0 && probe.u_c == 0) ||
        (probe.v_dx == 0 && probe.v_dy == 0 && probe.v_c == 0)) {
        fprintf(stderr,
                "texture setup probe invalid: valid=%u textured=%u "
                "pipeline=0x%08x texture=%u "
                "u=(%d,%d,%d) v=(%d,%d,%d)\n",
                probe.valid ? 1u : 0u, probe.textured ? 1u : 0u,
                probe.pipeline_state, probe.texture_index,
                probe.u_dx, probe.u_dy, probe.u_c,
                probe.v_dx, probe.v_dy, probe.v_c);
        return -1;
    }
    return 0;
}

static int check_depth_only_clear(struct mygpu_pipeline *pipeline,
                                  struct mygpu_framebuffer *fb)
{
    mygpu_disable(pipeline, MYGPU_TEXTURE_2D);
    mygpu_disable(pipeline, MYGPU_ALPHA_TEST);
    mygpu_disable(pipeline, MYGPU_BLEND);
    mygpu_enable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_depth_mask(pipeline, true);
    mygpu_depth_func(pipeline, MYGPU_LESS);

    mygpu_clear_color(pipeline, 0, 0, 0);
    mygpu_clear(pipeline);
    mygpu_color4ub(pipeline, 0, 255, 0, 255);
    draw_depth_triangle(pipeline, -0.5f);
    if (center_pixel(fb) != 0xff00ff00u) {
        fprintf(stderr, "failed to prime depth-only clear test: 0x%08x\n",
                center_pixel(fb));
        return -1;
    }

    mygpu_clear_color(pipeline, 128, 128, 128);
    mygpu_clear_buffers(pipeline, false, true);
    if (center_pixel(fb) != 0xff00ff00u) {
        fprintf(stderr, "depth-only clear changed color: 0x%08x\n",
                center_pixel(fb));
        return -1;
    }

    mygpu_color4ub(pipeline, 255, 0, 0, 255);
    draw_depth_triangle(pipeline, 0.5f);
    if (center_pixel(fb) != 0xffff0000u) {
        fprintf(stderr, "depth-only clear did not reset depth: 0x%08x\n",
                center_pixel(fb));
        return -1;
    }
    return 0;
}

static int check_captured_state(struct mygpu_pipeline *pipeline)
{
    struct mygpu_hw_scene scene;
    uint32_t expected_state =
        MYGPU_PIPELINE_DEPTH_TEST_ENABLE |
        MYGPU_PIPELINE_ALPHA_TEST_ENABLE |
        MYGPU_PIPELINE_BLEND_ENABLE |
        (MYGPU_COMPARE_GEQUAL << MYGPU_PIPELINE_DEPTH_FUNC_SHIFT) |
        (MYGPU_COMPARE_GREATER << MYGPU_PIPELINE_ALPHA_FUNC_SHIFT) |
        (MYGPU_TEX_ENV_DECAL << MYGPU_PIPELINE_TEX_ENV_SHIFT) |
        (MYGPU_BLEND_MODE_DST_COLOR << MYGPU_PIPELINE_BLEND_MODE_SHIFT) |
        (64u << MYGPU_PIPELINE_ALPHA_REF_SHIFT);
    int result = -1;

    mygpu_hw_scene_init(&scene);
    mygpu_disable(pipeline, MYGPU_TEXTURE_2D);
    mygpu_enable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_depth_mask(pipeline, false);
    mygpu_depth_func(pipeline, MYGPU_GEQUAL);
    mygpu_enable(pipeline, MYGPU_ALPHA_TEST);
    mygpu_alpha_func(pipeline, MYGPU_GREATER, 0.25f);
    mygpu_enable(pipeline, MYGPU_BLEND);
    if (mygpu_blend_func(pipeline, MYGPU_DST_COLOR,
                         MYGPU_ONE_MINUS_SRC_ALPHA) != 0 ||
        mygpu_tex_envf(pipeline, MYGPU_TEXTURE_ENV,
                       MYGPU_TEXTURE_ENV_MODE, MYGPU_DECAL) != 0) {
        goto out;
    }
    mygpu_depth_range(pipeline, 0.125, 0.875);
    if (mygpu_pipeline_begin_scene_capture(pipeline, &scene) != 0) {
        goto out;
    }
    mygpu_begin(pipeline, MYGPU_TRIANGLES);
    mygpu_vertex3f(pipeline, -0.5f, -0.5f, 0.0f);
    mygpu_vertex3f(pipeline, 0.5f, -0.5f, 0.0f);
    mygpu_vertex3f(pipeline, 0.0f, 0.5f, 0.0f);
    mygpu_end(pipeline);
    if (mygpu_pipeline_end_scene_capture(pipeline) != 0 ||
        scene.draw_count != 1u || !scene.draws ||
        scene.draws[0].pipeline_state != expected_state ||
        scene.draws[0].depth_range_near_q16_16 != 8192 ||
        scene.draws[0].depth_range_far_q16_16 != 57344) {
        fprintf(stderr, "captured fixed-function state is invalid\n");
        goto out;
    }
    errno = 0;
    if (mygpu_blend_func(pipeline, MYGPU_ONE,
                         MYGPU_ONE_MINUS_SRC_ALPHA) == 0 ||
        errno != ENOTSUP) {
        fprintf(stderr, "unsupported blend mode was accepted\n");
        goto out;
    }
    result = 0;

out:
    mygpu_hw_scene_destroy(&scene);
    return result;
}

static size_t count_drawn_pixels(const struct mygpu_framebuffer *fb)
{
    const uint32_t *pixels = fb->pixels;
    size_t count = 0;

    for (size_t i = 0; i < WIDTH * HEIGHT; ++i) {
        if (pixels[i] != 0xff000000u) {
            count++;
        }
    }
    return count;
}

static void draw_near_plane_triangle(struct mygpu_pipeline *pipeline,
                                     float tip_z)
{
    mygpu_begin(pipeline, MYGPU_TRIANGLES);
    mygpu_vertex3f(pipeline, -0.75f, -0.75f, -2.0f);
    mygpu_vertex3f(pipeline, 0.75f, -0.75f, -2.0f);
    mygpu_vertex3f(pipeline, 0.0f, 0.75f, tip_z);
    mygpu_end(pipeline);
}

static int check_homogeneous_clipping(struct mygpu_pipeline *pipeline,
                                      struct mygpu_framebuffer *fb)
{
    size_t drawn;

    mygpu_disable(pipeline, MYGPU_TEXTURE_2D);
    mygpu_disable(pipeline, MYGPU_ALPHA_TEST);
    mygpu_disable(pipeline, MYGPU_BLEND);
    mygpu_disable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_depth_mask(pipeline, true);
    mygpu_depth_range(pipeline, 0.0, 1.0);
    mygpu_viewport(pipeline, 0, 0, WIDTH, HEIGHT);
    mygpu_matrix_mode(pipeline, MYGPU_PROJECTION);
    mygpu_load_identity(pipeline);
    mygpu_frustum(pipeline, -1.0, 1.0, -1.0, 1.0, 1.0, 10.0);
    mygpu_matrix_mode(pipeline, MYGPU_MODELVIEW);
    mygpu_load_identity(pipeline);
    mygpu_clear_color(pipeline, 0, 0, 0);
    mygpu_color4ub(pipeline, 255, 255, 255, 255);

    mygpu_clear(pipeline);
    draw_near_plane_triangle(pipeline, -0.5f);
    drawn = count_drawn_pixels(fb);
    if (drawn == 0u || drawn >= WIDTH * HEIGHT / 2u) {
        fprintf(stderr,
                "near-plane clipping produced an invalid coverage: %zu pixels\n",
                drawn);
        return -1;
    }

    mygpu_clear(pipeline);
    mygpu_begin(pipeline, MYGPU_TRIANGLES);
    mygpu_vertex3f(pipeline, -0.75f, -0.75f, -0.5f);
    mygpu_vertex3f(pipeline, 0.75f, -0.75f, -0.5f);
    mygpu_vertex3f(pipeline, 0.0f, 0.75f, -0.5f);
    mygpu_end(pipeline);
    drawn = count_drawn_pixels(fb);
    if (drawn != 0u) {
        fprintf(stderr,
                "triangle outside the near plane drew %zu pixels\n", drawn);
        return -1;
    }
    return 0;
}

static int check_interpolated_primary(struct mygpu_pipeline *pipeline,
                                       struct mygpu_framebuffer *fb)
{
    /* Independent analytic color planes on a 16x16 right triangle:
     * R=8*x, G=8*y, B=32, A=64+8*x, sampled at pixel centers.
     * The clipped case starts at x=-8 and extends to y=24, so its
     * generated clip vertices must preserve R=8*(x+8), G=8*y.
     * These exact integer samples require no FPGA-derived oracle. */
    static const uint8_t texel[4] = {128, 255, 64, 128};
    static const char *names[] = {
        "smooth", "reverse winding", "clipped", "uniform",
        "modulate", "alpha test", "model scene replay",
    };
    uint32_t texture;

    mygpu_viewport(pipeline, 0, 0, WIDTH, HEIGHT);
    mygpu_matrix_mode(pipeline, MYGPU_PROJECTION);
    mygpu_load_identity(pipeline);
    mygpu_matrix_mode(pipeline, MYGPU_MODELVIEW);
    mygpu_load_identity(pipeline);
    mygpu_disable(pipeline, MYGPU_BLEND);
    mygpu_disable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_clear_color(pipeline, 1, 2, 3);
    if (mygpu_gen_textures(pipeline, 1, &texture) != 0 ||
        mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, texture) != 0 ||
        mygpu_tex_image_2d(pipeline, MYGPU_TEXTURE_2D, 0, MYGPU_RGBA,
                           1, 1, 0, MYGPU_RGBA, MYGPU_UNSIGNED_BYTE,
                           texel) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MIN_FILTER, MYGPU_NEAREST) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MAG_FILTER, MYGPU_NEAREST) != 0 ||
        mygpu_tex_envf(pipeline, MYGPU_TEXTURE_ENV,
                       MYGPU_TEXTURE_ENV_MODE, MYGPU_MODULATE) != 0) {
        return -1;
    }

    for (unsigned test = 0; test < sizeof(names) / sizeof(names[0]); ++test) {
        struct mygpu_hw_scene scene;
        bool clipped = test == 2;
        int vx[3] = {clipped ? -8 : 0, WIDTH, clipped ? -8 : 0};
        int vy[3] = {0, 0, clipped ? 24 : HEIGHT};

        mygpu_disable(pipeline, MYGPU_TEXTURE_2D);
        mygpu_disable(pipeline, MYGPU_ALPHA_TEST);
        if (test == 4) mygpu_enable(pipeline, MYGPU_TEXTURE_2D);
        if (test == 5) {
            mygpu_enable(pipeline, MYGPU_ALPHA_TEST);
            mygpu_alpha_func(pipeline, MYGPU_GREATER, 0.5f);
        }
        mygpu_clear(pipeline);
        if (test == 6) {
            mygpu_hw_scene_init(&scene);
            if (mygpu_pipeline_begin_scene_capture(pipeline, &scene) != 0) {
                mygpu_hw_scene_destroy(&scene);
                return -1;
            }
        }
        mygpu_begin(pipeline, MYGPU_TRIANGLES);
        for (int i = 0; i < 3; ++i) {
            int j = test == 1 ? 2 - i : i;
            int red = 8 * (vx[j] + (clipped ? 8 : 0));
            int green = 8 * vy[j];
            int alpha = clipped ? 255 : 64 + red;

            if (test == 3) {
                mygpu_color4ub(pipeline, 40, 80, 120, 160);
            } else {
                mygpu_color4ub(pipeline, red, green, 32, alpha);
            }
            mygpu_tex_coord2f(pipeline, 0.5f, 0.5f);
            mygpu_vertex3f(pipeline, (float)vx[j] / 8.0f - 1.0f,
                            1.0f - (float)vy[j] / 8.0f, 0.0f);
        }
        mygpu_end(pipeline);
        if (test == 6) {
            int captured = mygpu_pipeline_end_scene_capture(pipeline);
            int replayed = captured == 0 ?
                mygpu_pipeline_render_scene(pipeline, &scene) : -1;

            mygpu_hw_scene_destroy(&scene);
            if (replayed != 0) return -1;
        }

        for (int y = 0; y < HEIGHT; ++y) {
            const uint32_t *row = (const uint32_t *)
                ((const uint8_t *)fb->pixels + y * fb->stride);
            for (int x = 0; x < WIDTH; ++x) {
                uint32_t r = 8 * x + 4 + (clipped ? 64 : 0);
                uint32_t g = 8 * y + 4;
                uint32_t b = 32;
                uint32_t a = clipped ? 255 : 64 + r;
                bool covered = x + y <= 15;
                uint32_t expected = 0xff010203u;

                if (test == 3) { r = 40; g = 80; b = 120; a = 160; }
                if (test == 4) {
                    r = (r * 128 + 127) / 255;
                    b = (b * 64 + 127) / 255;
                    a = (a * 128 + 127) / 255;
                }
                if (covered && (test != 5 || a > 128)) {
                    expected = (a << 24) | (r << 16) | (g << 8) | b;
                }
                if (row[x] != expected) {
                    fprintf(stderr,
                            "%s primary mismatch at %d,%d: 0x%08x != 0x%08x\n",
                            names[test], x, y, row[x], expected);
                    return -1;
                }
            }
        }
    }
    return 0;
}

int main(void)
{
    struct mygpu_pipeline *pipeline =
        mygpu_pipeline_create(WIDTH, HEIGHT);
    struct mygpu_framebuffer fb = {
        .width = WIDTH,
        .height = HEIGHT,
        .stride = WIDTH * (int)sizeof(uint32_t),
    };
    int result = 1;

    fb.pixels = calloc(WIDTH * HEIGHT, sizeof(uint32_t));
    if (!pipeline || !fb.pixels) {
        goto out;
    }
    mygpu_pipeline_bind_framebuffer(pipeline, &fb);
    if (check_software_fragment_state(pipeline, &fb) != 0 ||
        check_depth_reject_probe(pipeline) != 0 ||
        check_depth_only_clear(pipeline, &fb) != 0 ||
        check_single_channel_textures(pipeline, &fb) != 0 ||
        check_captured_state(pipeline) != 0 ||
        check_homogeneous_clipping(pipeline, &fb) != 0 ||
        check_interpolated_primary(pipeline, &fb) != 0) {
        goto out;
    }
    puts("PASS fixed fragment state, textures, clipping, and RGBA interpolation");
    result = 0;

out:
    free(fb.pixels);
    mygpu_pipeline_destroy(pipeline);
    return result;
}
