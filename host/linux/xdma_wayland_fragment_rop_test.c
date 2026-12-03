#include "groad_umd.h"

#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#ifndef FRAGMENT_ROP_SOFTWARE
#define FRAGMENT_ROP_SOFTWARE 0
#endif

#if FRAGMENT_ROP_SOFTWARE
#define APP_TITLE "GROAD Software Depth and Blend Test"
#define APP_ID "groad-fragment-rop-software"
#define APP_LABEL "fragment-rop-software"
#define APP_MODE "software"
#else
#define APP_TITLE "GROAD FPGA Depth and Blend Test"
#define APP_ID "groad-fragment-rop-fpga"
#define APP_LABEL "fragment-rop-fpga"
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

struct blend_case {
    enum groad_blend_factor src;
    enum groad_blend_factor dst;
};

static void on_signal(int signo)
{
    (void)signo;
    interrupted = 1;
}

static void draw_quad(struct groad_context *ctx, float left, float bottom,
                      float right, float top, float z,
                      uint8_t r, uint8_t g, uint8_t b, uint8_t a)
{
    groadColor4ub(ctx, r, g, b, a);
    groadBegin(ctx, GROAD_QUADS);
    groadVertex3f(ctx, left, bottom, z);
    groadVertex3f(ctx, right, bottom, z);
    groadVertex3f(ctx, right, top, z);
    groadVertex3f(ctx, left, top, z);
    groadEnd(ctx);
}

static int draw_fragment_rop_test(struct groad_context *ctx)
{
    static const struct blend_case blend_cases[4] = {
        {GROAD_SRC_ALPHA, GROAD_ONE_MINUS_SRC_ALPHA},
        {GROAD_ONE, GROAD_ONE},
        {GROAD_ZERO, GROAD_ONE_MINUS_SRC_COLOR},
        {GROAD_DST_COLOR, GROAD_ONE_MINUS_SRC_ALPHA},
    };

    groadViewport(ctx, 0, 0, TEST_WIDTH, TEST_HEIGHT);
    groadClearColor(ctx, 18, 22, 30);
    groadClear(ctx);
    groadMatrixMode(ctx, GROAD_PROJECTION);
    groadLoadIdentity(ctx);
    groadMatrixMode(ctx, GROAD_MODELVIEW);
    groadLoadIdentity(ctx);
    groadDisable(ctx, GROAD_TEXTURE_2D);
    groadDisable(ctx, GROAD_ALPHA_TEST);
    groadDisable(ctx, GROAD_DEPTH_TEST);
    groadDepthMask(ctx, true);

    for (unsigned i = 0; i < 4; ++i) {
        float left = -0.95f + (float)i * 0.50f;

        groadDisable(ctx, GROAD_BLEND);
        draw_quad(ctx, left, 0.18f, left + 0.40f, 0.82f, 0.0f,
                  40, 80, 160, 255);
        if (groadBlendFunc(ctx, blend_cases[i].src,
                           blend_cases[i].dst) != 0) {
            return -1;
        }
        groadEnable(ctx, GROAD_BLEND);
        draw_quad(ctx, left, 0.18f, left + 0.40f, 0.82f, 0.0f,
                  200, 100, 50, 128);
    }
    groadDisable(ctx, GROAD_BLEND);

    for (unsigned i = 0; i < 4; ++i) {
        float left = -0.95f + (float)i * 0.50f;

        draw_quad(ctx, left, -0.82f, left + 0.40f, -0.18f, 0.0f,
                  35, 42, 50, 255);
    }

    groadEnable(ctx, GROAD_DEPTH_TEST);
    groadDepthFunc(ctx, GROAD_LESS);
    groadDepthMask(ctx, true);
    draw_quad(ctx, -0.95f, -0.82f, -0.55f, -0.18f, 0.50f,
              60, 120, 220, 255);
    draw_quad(ctx, -0.95f, -0.82f, -0.55f, -0.18f, -0.50f,
              70, 210, 130, 255);
    draw_quad(ctx, -0.95f, -0.82f, -0.55f, -0.18f, 0.50f,
              220, 80, 180, 255);

    groadDepthFunc(ctx, GROAD_LEQUAL);
    groadDepthMask(ctx, true);
    draw_quad(ctx, -0.45f, -0.82f, -0.05f, -0.18f, 0.0f,
              220, 80, 90, 255);
    draw_quad(ctx, -0.45f, -0.82f, -0.05f, -0.18f, 0.0f,
              238, 190, 62, 255);

    groadDepthFunc(ctx, GROAD_LESS);
    groadDepthMask(ctx, false);
    draw_quad(ctx, 0.05f, -0.82f, 0.45f, -0.18f, -0.50f,
              220, 80, 90, 255);
    groadDepthMask(ctx, true);
    draw_quad(ctx, 0.05f, -0.82f, 0.45f, -0.18f, 0.50f,
              65, 200, 220, 255);

    groadDepthMask(ctx, true);
    draw_quad(ctx, 0.55f, -0.82f, 0.95f, -0.18f, -0.50f,
              220, 80, 90, 255);
    draw_quad(ctx, 0.55f, -0.82f, 0.95f, -0.18f, 0.50f,
              65, 200, 220, 255);
    groadDisable(ctx, GROAD_DEPTH_TEST);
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

static int validate_fragment_rop_test(const struct groad_framebuffer *fb)
{
    static const struct rgb_sample samples[8] = {
        {"blend SRC_ALPHA", -0.75f, 0.50f, 120, 90, 105},
        {"blend ADD", -0.25f, 0.50f, 240, 180, 210},
        {"blend LIGHTMAP", 0.25f, 0.50f, 9, 49, 129},
        {"blend DST_COLOR", 0.75f, 0.50f, 51, 71, 111},
        {"depth LESS", -0.75f, -0.50f, 70, 210, 130},
        {"depth LEQUAL", -0.25f, -0.50f, 238, 190, 62},
        {"depth mask disabled", 0.25f, -0.50f, 65, 200, 220},
        {"depth mask enabled", 0.75f, -0.50f, 220, 80, 90},
    };
    int failures = 0;

    if (!fb || !fb->pixels || fb->width != TEST_WIDTH ||
        fb->height != TEST_HEIGHT) {
        fprintf(stderr, "FAIL invalid framebuffer returned by UMD\n");
        return -1;
    }
    for (unsigned i = 0; i < 8; ++i) {
        failures += check_sample(fb, &samples[i]) != 0;
    }
    if (failures != 0) {
        fprintf(stderr, "FAIL depth/blend test: mode=%s failures=%d\n",
                APP_MODE, failures);
        return -1;
    }
    printf("PASS depth/blend test: mode=%s samples=8\n", APP_MODE);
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
#if FRAGMENT_ROP_SOFTWARE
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
    if (groad_context_begin_window_frame(ctx, window, &fb) != 0) {
        goto out;
    }

#if FRAGMENT_ROP_SOFTWARE
    groad_context_begin_software_draw(ctx);
    groad_bind_framebuffer(ctx, &fb);
    if (draw_fragment_rop_test(ctx) != 0) {
        groad_context_end_software_draw(ctx);
        goto out;
    }
    groad_context_end_software_draw(ctx);
#else
    groad_context_begin_build(ctx);
    if (groad_context_begin_scene(ctx) != 0 ||
        draw_fragment_rop_test(ctx) != 0 ||
        groad_context_end_scene(ctx) != 0) {
        groad_context_end_build(ctx);
        fprintf(stderr, "Failed to capture depth/blend test scene.\n");
        goto out;
    }
    groad_context_end_build(ctx);
    if (groad_context_render_captured_scene(ctx, &fb) != 0) {
        fprintf(stderr, "FPGA depth/blend test render failed.\n");
        goto out;
    }
#endif

    validation_rc = validate_fragment_rop_test(&fb);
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
