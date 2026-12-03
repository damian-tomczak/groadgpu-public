#define _GNU_SOURCE

#include "groad_umd.h"

#include <errno.h>
#include <getopt.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

#ifndef PRIMITIVES_SOFTWARE
#define PRIMITIVES_SOFTWARE 0
#endif

#if PRIMITIVES_SOFTWARE
#define APP_TITLE "GROAD Software Primitive Assembly"
#define APP_ID "groad-primitives-software"
#define APP_LABEL "primitives-software"
#else
#define APP_TITLE "GROAD FPGA Primitive Assembly"
#define APP_ID "groad-primitives-fpga"
#define APP_LABEL "primitives-fpga"
#endif

#define EXPECTED_TRIANGLES 16u

static volatile sig_atomic_t interrupted;

struct options {
    const char *drm_dev;
    int width;
    int height;
};

static void on_signal(int signo)
{
    (void)signo;
    interrupted = 1;
}

static void usage(const char *argv0)
{
    fprintf(stderr,
            "Usage: %s [options]\n"
            "\n"
            "Options:\n"
            "  -W, --width PX         Window/frame width, default %d\n"
            "  -H, --height PX        Window/frame height, default %d\n"
            "      --drm DEV          DRM render/card node, default auto\n"
            "  -h, --help             Show this help\n",
            argv0, MYGPU_DEFAULT_WIDTH, MYGPU_DEFAULT_HEIGHT);
}

static bool parse_int(const char *text, int *out)
{
    char *end = NULL;
    long value;

    errno = 0;
    value = strtol(text, &end, 0);
    if (errno || end == text || *end != '\0' || value <= 0 || value > 16384) {
        return false;
    }
    *out = (int)value;
    return true;
}

static int parse_options(int argc, char **argv, struct options *opts)
{
    static const struct option long_opts[] = {
        {"width", required_argument, NULL, 'W'},
        {"height", required_argument, NULL, 'H'},
        {"drm", required_argument, NULL, 1001},
        {"help", no_argument, NULL, 'h'},
        {0, 0, 0, 0},
    };

    opts->width = MYGPU_DEFAULT_WIDTH;
    opts->height = MYGPU_DEFAULT_HEIGHT;

    for (;;) {
        int c = getopt_long(argc, argv, "W:H:h", long_opts, NULL);

        if (c == -1) {
            break;
        }
        switch (c) {
        case 'W':
            if (!parse_int(optarg, &opts->width)) {
                fprintf(stderr, "Invalid width: %s\n", optarg);
                return -1;
            }
            break;
        case 'H':
            if (!parse_int(optarg, &opts->height)) {
                fprintf(stderr, "Invalid height: %s\n", optarg);
                return -1;
            }
            break;
        case 'h':
            usage(argv[0]);
            exit(0);
        case 1001:
            opts->drm_dev = optarg;
            break;
        default:
            return -1;
        }
    }

    if (optind != argc) {
        fprintf(stderr, "Unexpected argument: %s\n", argv[optind]);
        return -1;
    }
    return 0;
}

static void vertex(struct groad_context *ctx, float x, float y)
{
    groadVertex3f(ctx, x, y, 0.0f);
}

static void draw_quad(struct groad_context *ctx)
{
    groadColor4ub(ctx, 239, 178, 56, 255);
    groadBegin(ctx, GROAD_QUADS);
    vertex(ctx, -0.85f, 0.20f);
    vertex(ctx, -0.15f, 0.20f);
    vertex(ctx, -0.15f, 0.80f);
    vertex(ctx, -0.85f, 0.80f);
    groadEnd(ctx);
}

static void draw_strip(struct groad_context *ctx)
{
    groadColor4ub(ctx, 69, 190, 128, 255);
    groadBegin(ctx, GROAD_TRIANGLE_STRIP);
    vertex(ctx, 0.15f, 0.20f);
    vertex(ctx, 0.15f, 0.80f);
    vertex(ctx, 0.50f, 0.20f);
    vertex(ctx, 0.50f, 0.80f);
    vertex(ctx, 0.85f, 0.20f);
    vertex(ctx, 0.85f, 0.80f);
    groadEnd(ctx);
}

static void draw_fan(struct groad_context *ctx)
{
    groadColor4ub(ctx, 70, 144, 224, 255);
    groadBegin(ctx, GROAD_TRIANGLE_FAN);
    vertex(ctx, -0.50f, -0.50f);
    vertex(ctx, -0.18f, -0.50f);
    vertex(ctx, -0.34f, -0.22f);
    vertex(ctx, -0.66f, -0.22f);
    vertex(ctx, -0.82f, -0.50f);
    vertex(ctx, -0.66f, -0.78f);
    vertex(ctx, -0.34f, -0.78f);
    vertex(ctx, -0.18f, -0.50f);
    groadEnd(ctx);
}

static void draw_polygon(struct groad_context *ctx)
{
    groadColor4ub(ctx, 218, 91, 118, 255);
    groadBegin(ctx, GROAD_POLYGON);
    vertex(ctx, 0.82f, -0.50f);
    vertex(ctx, 0.66f, -0.22f);
    vertex(ctx, 0.34f, -0.22f);
    vertex(ctx, 0.18f, -0.50f);
    vertex(ctx, 0.34f, -0.78f);
    vertex(ctx, 0.66f, -0.78f);
    groadEnd(ctx);
}

static void draw_primitive_test(struct groad_context *ctx, int width, int height)
{
    groadViewport(ctx, 0, 0, width, height);
    groadClearColor(ctx, 19, 24, 30);
    groadClear(ctx);
    groadMatrixMode(ctx, GROAD_PROJECTION);
    groadLoadIdentity(ctx);
    groadMatrixMode(ctx, GROAD_MODELVIEW);
    groadLoadIdentity(ctx);

    draw_quad(ctx);
    draw_strip(ctx);
    draw_fan(ctx);
    draw_polygon(ctx);
}

int main(int argc, char **argv)
{
    struct options opts = {0};
    struct groad_window_config window_cfg = {0};
    struct groad_window *window = NULL;
    struct groad_framebuffer fb = {0};
    struct groad_context *ctx = NULL;
    int result = 1;

    if (parse_options(argc, argv, &opts) != 0) {
        usage(argv[0]);
        return 2;
    }

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);

    window_cfg.title = APP_TITLE;
    window_cfg.app_id = APP_ID;
    window_cfg.drm_dev = opts.drm_dev;
    window_cfg.width = opts.width;
    window_cfg.height = opts.height;
    if (groad_window_create(&window, &window_cfg) != 0) {
        return 1;
    }

    ctx = groad_create_context(opts.width, opts.height);
    if (!ctx) {
        perror("groad_create_context");
        goto out;
    }

#if PRIMITIVES_SOFTWARE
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

#if PRIMITIVES_SOFTWARE
    groad_context_begin_software_draw(ctx);
    groad_bind_framebuffer(ctx, &fb);
    draw_primitive_test(ctx, fb.width, fb.height);
    groad_context_end_software_draw(ctx);
#else
    groad_context_begin_build(ctx);
    if (groad_context_begin_scene(ctx) != 0) {
        fprintf(stderr, "Failed to begin primitive scene capture.\n");
        goto out;
    }
    draw_primitive_test(ctx, opts.width, opts.height);
    if (groad_context_end_scene(ctx) != 0) {
        fprintf(stderr, "Failed to capture primitive scene.\n");
        goto out;
    }
    groad_context_end_build(ctx);
    if (groad_context_present_captured_scene(ctx, window, &fb) != 0 ||
        groad_context_flush(ctx) != 0) {
        fprintf(stderr, "FPGA primitive queue/present failed.\n");
        goto out;
    }
#endif

#if PRIMITIVES_SOFTWARE
    if (groad_context_frame_ready(ctx, &fb) != 0) {
        goto out;
    }
    groad_context_submit_frame(ctx, window);
    groad_context_finish_frame(ctx, 1);
#endif

    if (groad_context_should_log_info(ctx)) {
        printf("Primitive assembly submitted: expected triangles=%u\n",
               EXPECTED_TRIANGLES);
        fflush(stdout);
    }
    if (!groad_context_should_stop(ctx)) {
        while (!groad_window_should_close(window) && !interrupted) {
            if (groad_window_wait_events(window) < 0) {
                break;
            }
        }
    }

    groad_context_finish(ctx, 1);
    result = 0;

out:
    groad_destroy_context(ctx);
    groad_window_destroy(window);
    return result;
}
