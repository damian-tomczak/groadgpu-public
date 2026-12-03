#include "groad_umd.h"

#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#ifndef FRAGMENT_TEXTURE_SOFTWARE
#define FRAGMENT_TEXTURE_SOFTWARE 0
#endif

#if FRAGMENT_TEXTURE_SOFTWARE
#define APP_TITLE "GROAD Software Texture Environment Test"
#define APP_ID "groad-fragment-texture-software"
#define APP_LABEL "fragment-texture-software"
#define APP_MODE "software"
#else
#define APP_TITLE "GROAD FPGA Texture Environment Test"
#define APP_ID "groad-fragment-texture-fpga"
#define APP_LABEL "fragment-texture-fpga"
#define APP_MODE "fpga"
#endif

#define TEST_WIDTH MYGPU_DEFAULT_WIDTH
#define TEST_HEIGHT MYGPU_DEFAULT_HEIGHT

static volatile sig_atomic_t interrupted;

struct rgb_sample {
    const char *name;
    float x;
    float y;
    uint8_t r;
    uint8_t g;
    uint8_t b;
};

struct alpha_case {
    enum groad_compare_func func;
    uint8_t alpha;
    uint8_t reference;
    bool passes;
};

static void on_signal(int signo)
{
    (void)signo;
    interrupted = 1;
}

static void emit_vertex(struct groad_context *ctx, float x, float y,
                        float z, float u, float v)
{
    groadTexCoord2f(ctx, u, v);
    groadVertex3f(ctx, x, y, z);
}

static void draw_quad(struct groad_context *ctx, float left, float bottom,
                      float right, float top, float z)
{
    groadBegin(ctx, GROAD_QUADS);
    emit_vertex(ctx, left, bottom, z, 0.0f, 1.0f);
    emit_vertex(ctx, right, bottom, z, 1.0f, 1.0f);
    emit_vertex(ctx, right, top, z, 1.0f, 0.0f);
    emit_vertex(ctx, left, top, z, 0.0f, 0.0f);
    groadEnd(ctx);
}

static int create_test_texture(struct groad_context *ctx)
{
    static const uint8_t texel[4] = {64, 192, 224, 128};
    uint32_t texture = 0;

    if (groadGenTextures(ctx, 1, &texture) != 0 ||
        groadBindTexture(ctx, GROAD_TEXTURE_2D, texture) != 0 ||
        groadTexParameterf(ctx, GROAD_TEXTURE_2D,
                           GROAD_TEXTURE_MIN_FILTER,
                           (float)GROAD_NEAREST) != 0 ||
        groadTexParameterf(ctx, GROAD_TEXTURE_2D,
                           GROAD_TEXTURE_MAG_FILTER,
                           (float)GROAD_NEAREST) != 0 ||
        groadTexImage2D(ctx, GROAD_TEXTURE_2D, 0, GROAD_RGBA,
                        1, 1, 0, GROAD_RGBA, GROAD_UNSIGNED_BYTE,
                        texel) != 0) {
        return -1;
    }
    return 0;
}

static int draw_texture_fragment_test(struct groad_context *ctx)
{
    static const enum groad_texture_env_mode env_modes[4] = {
        GROAD_REPLACE,
        GROAD_MODULATE,
        GROAD_DECAL,
        GROAD_TEXTURE_ENV_BLEND,
    };
    static const struct alpha_case alpha_cases[8] = {
        {GROAD_NEVER, 255, 0, false},
        {GROAD_LESS, 64, 128, true},
        {GROAD_EQUAL, 128, 128, true},
        {GROAD_LEQUAL, 192, 128, false},
        {GROAD_GREATER, 192, 128, true},
        {GROAD_NOTEQUAL, 128, 128, false},
        {GROAD_GEQUAL, 128, 128, true},
        {GROAD_ALWAYS, 0, 255, true},
    };

    groadViewport(ctx, 0, 0, TEST_WIDTH, TEST_HEIGHT);
    groadClearColor(ctx, 18, 22, 30);
    groadClear(ctx);
    groadMatrixMode(ctx, GROAD_PROJECTION);
    groadLoadIdentity(ctx);
    groadMatrixMode(ctx, GROAD_MODELVIEW);
    groadLoadIdentity(ctx);
    groadDisable(ctx, GROAD_DEPTH_TEST);
    groadDisable(ctx, GROAD_ALPHA_TEST);
    groadDisable(ctx, GROAD_BLEND);

    groadEnable(ctx, GROAD_TEXTURE_2D);
    for (unsigned i = 0; i < 4; ++i) {
        float left = -0.95f + (float)i * 0.50f;

        if (groadTexEnvf(ctx, GROAD_TEXTURE_ENV,
                         GROAD_TEXTURE_ENV_MODE, env_modes[i]) != 0) {
            return -1;
        }
        groadColor4ub(ctx, 224, 96, 64, 192);
        draw_quad(ctx, left, 0.18f, left + 0.40f, 0.82f, 0.0f);
    }
    groadDisable(ctx, GROAD_TEXTURE_2D);

    for (unsigned i = 0; i < 8; ++i) {
        float center = -0.84f + (float)i * 0.24f;

        groadDisable(ctx, GROAD_ALPHA_TEST);
        groadColor4ub(ctx, 38, 46, 58, 255);
        draw_quad(ctx, center - 0.09f, -0.82f,
                  center + 0.09f, -0.18f, 0.0f);

        groadEnable(ctx, GROAD_ALPHA_TEST);
        groadAlphaFunc(ctx, alpha_cases[i].func,
                       (float)alpha_cases[i].reference / 255.0f);
        groadColor4ub(ctx, 240, 96, 120, alpha_cases[i].alpha);
        draw_quad(ctx, center - 0.09f, -0.82f,
                  center + 0.09f, -0.18f, 0.0f);
    }
    groadDisable(ctx, GROAD_ALPHA_TEST);
    return 0;
}

static uint32_t sample_ndc(const struct groad_framebuffer *fb,
                           float ndc_x, float ndc_y)
{
    int x = (int)((ndc_x * 0.5f + 0.5f) * (float)fb->width);
    int y = (int)((0.5f - ndc_y * 0.5f) * (float)fb->height);
    const uint32_t *row;

    if (x < 0) {
        x = 0;
    } else if (x >= fb->width) {
        x = fb->width - 1;
    }
    if (y < 0) {
        y = 0;
    } else if (y >= fb->height) {
        y = fb->height - 1;
    }
    row = (const uint32_t *)((const uint8_t *)fb->pixels +
                             (size_t)y * fb->stride);
    return row[x];
}

static bool channel_close(uint8_t actual, uint8_t expected)
{
    int delta = (int)actual - (int)expected;

    return delta >= -2 && delta <= 2;
}

static int check_sample(const struct groad_framebuffer *fb,
                        const struct rgb_sample *sample)
{
    uint32_t pixel = sample_ndc(fb, sample->x, sample->y);
    uint8_t r = (uint8_t)(pixel >> 16);
    uint8_t g = (uint8_t)(pixel >> 8);
    uint8_t b = (uint8_t)pixel;

    if (channel_close(r, sample->r) && channel_close(g, sample->g) &&
        channel_close(b, sample->b)) {
        return 0;
    }
    fprintf(stderr,
            "FAIL %s: got rgb=(%u,%u,%u), expected (%u,%u,%u)\n",
            sample->name, r, g, b, sample->r, sample->g, sample->b);
    return -1;
}

static int validate_texture_fragment_test(const struct groad_framebuffer *fb)
{
    static const struct rgb_sample env_samples[4] = {
        {"texture REPLACE", -0.75f, 0.50f, 64, 192, 224},
        {"texture MODULATE", -0.25f, 0.50f, 56, 72, 56},
        {"texture DECAL", 0.25f, 0.50f, 144, 144, 144},
        {"texture BLEND", 0.75f, 0.50f, 168, 24, 8},
    };
    static const bool alpha_passes[8] = {
        false, true, true, false, true, false, true, true,
    };
    int failures = 0;

    if (!fb || !fb->pixels || fb->width != TEST_WIDTH ||
        fb->height != TEST_HEIGHT) {
        fprintf(stderr, "FAIL invalid framebuffer returned by UMD\n");
        return -1;
    }
    for (unsigned i = 0; i < 4; ++i) {
        failures += check_sample(fb, &env_samples[i]) != 0;
    }
    for (unsigned i = 0; i < 8; ++i) {
        struct rgb_sample sample = {
            .name = "alpha compare",
            .x = -0.84f + (float)i * 0.24f,
            .y = -0.50f,
            .r = alpha_passes[i] ? 240 : 38,
            .g = alpha_passes[i] ? 96 : 46,
            .b = alpha_passes[i] ? 120 : 58,
        };

        failures += check_sample(fb, &sample) != 0;
    }
    if (failures != 0) {
        fprintf(stderr,
                "FAIL texture environment/alpha test: mode=%s failures=%d\n",
                APP_MODE, failures);
        return -1;
    }
    printf("PASS texture environment/alpha test: mode=%s samples=12\n",
           APP_MODE);
    fflush(stdout);
    return 0;
}

int main(int argc, char **argv)
{
    struct groad_window_config window_cfg = {
        .title = APP_TITLE,
        .app_id = APP_ID,
        .width = TEST_WIDTH,
        .height = TEST_HEIGHT,
    };
    struct groad_window *window = NULL;
    struct groad_framebuffer fb = {0};
    struct groad_context *ctx = NULL;
    int validation_rc;
    int result = 1;

    if (argc != 1) {
        fprintf(stderr, "Usage: %s\n", argv[0]);
        return 2;
    }
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);

    if (groad_window_create(&window, &window_cfg) != 0) {
        return 1;
    }
    ctx = groad_create_context(TEST_WIDTH, TEST_HEIGHT);
    if (!ctx) {
        perror("groad_create_context");
        goto out;
    }
#if FRAGMENT_TEXTURE_SOFTWARE
    if (groad_context_use_software(ctx, APP_LABEL, false) != 0) {
        perror("groad_context_use_software");
        goto out;
    }
#else
    if (groad_context_use_fpga(ctx, APP_LABEL, false) != 0) {
        perror("groad_context_use_fpga");
        goto out;
    }
#endif
    if (create_test_texture(ctx) != 0) {
        perror("create_test_texture");
        goto out;
    }
    if (groad_context_begin_window_frame(ctx, window, &fb) != 0) {
        goto out;
    }

#if FRAGMENT_TEXTURE_SOFTWARE
    groad_context_begin_software_draw(ctx);
    groad_bind_framebuffer(ctx, &fb);
    if (draw_texture_fragment_test(ctx) != 0) {
        groad_context_end_software_draw(ctx);
        goto out;
    }
    groad_context_end_software_draw(ctx);
#else
    groad_context_begin_build(ctx);
    if (groad_context_begin_scene(ctx) != 0 ||
        draw_texture_fragment_test(ctx) != 0 ||
        groad_context_end_scene(ctx) != 0) {
        groad_context_end_build(ctx);
        fprintf(stderr, "Failed to capture texture fragment test scene.\n");
        goto out;
    }
    groad_context_end_build(ctx);
    if (groad_context_render_captured_scene(ctx, &fb) != 0) {
        fprintf(stderr, "FPGA texture fragment test render failed.\n");
        goto out;
    }
#endif

    validation_rc = validate_texture_fragment_test(&fb);
    if (groad_context_frame_ready(ctx, &fb) != 0) {
        goto out;
    }
    groad_context_submit_frame(ctx, window);
    groad_context_finish_frame(ctx, 1);

    if (!groad_context_should_stop(ctx)) {
        while (!groad_window_should_close(window) && !interrupted) {
            if (groad_window_wait_events(window) < 0) {
                break;
            }
        }
    }
    groad_context_finish(ctx, 1);
    result = validation_rc == 0 ? 0 : 1;

out:
    groad_destroy_context(ctx);
    groad_window_destroy(window);
    return result;
}
