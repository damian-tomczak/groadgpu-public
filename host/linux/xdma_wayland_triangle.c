#define _GNU_SOURCE

#include "groad_umd.h"

#include <errno.h>
#include <getopt.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define APP_TITLE "KU5P XDMA FPGA Triangle"
#define APP_ID "ku5p-xdma-triangle"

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
    if (errno || end == text || *end != '\0' || value <= 0 ||
        value > 16384) {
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
            usage(argv[0]);
            return -1;
        }
    }

    if (optind != argc) {
        fprintf(stderr, "Unexpected argument: %s\n", argv[optind]);
        return -1;
    }

    return 0;
}

static void draw_triangle_fixed_pipeline(struct groad_context *ctx,
                                         int width, int height)
{
    if (!ctx || width <= 0 || height <= 0) {
        return;
    }

    groadViewport(ctx, 0, 0, width, height);
    groadClearColor(ctx, 16, 24, 32);
    groadClear(ctx);
    groadMatrixMode(ctx, GROAD_PROJECTION);
    groadLoadIdentity(ctx);
    groadMatrixMode(ctx, GROAD_MODELVIEW);
    groadLoadIdentity(ctx);
    groadBegin(ctx, GROAD_TRIANGLES);
    groadColor4ub(ctx, 232, 80, 48, 255);
    groadVertex3f(ctx, 0.0f, 0.72f, 0.0f);
    groadColor4ub(ctx, 232, 80, 48, 255);
    groadVertex3f(ctx, -0.72f, -0.68f, 0.0f);
    groadColor4ub(ctx, 232, 80, 48, 255);
    groadVertex3f(ctx, 0.72f, -0.68f, 0.0f);
    groadEnd(ctx);
}

int main(int argc, char **argv)
{
    struct options opts = {0};
    struct groad_window_config window_cfg = {0};
    struct groad_window *window = NULL;
    struct groad_framebuffer fb = {0};
    struct groad_context *ctx = NULL;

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
        groad_window_destroy(window);
        return 1;
    }
    if (groad_context_use_fpga(ctx, "triangle-fpga", false) != 0) {
        perror("groad_context_use_fpga");
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }

    if (groad_context_begin_window_frame(ctx, window, &fb) != 0) {
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }

    groad_context_begin_build(ctx);
    if (groad_context_begin_scene(ctx) != 0) {
        fprintf(stderr, "Failed to begin FPGA triangle scene capture.\n");
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }
    draw_triangle_fixed_pipeline(ctx, opts.width, opts.height);
    if (groad_context_end_scene(ctx) != 0) {
        fprintf(stderr, "Failed to capture triangle scene.\n");
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }
    groad_context_end_build(ctx);

    if (groad_context_present_captured_scene(ctx, window, &fb) != 0 ||
        groad_context_flush(ctx) != 0) {
        fprintf(stderr, "FPGA triangle queue/present failed.\n");
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }
    if (groad_context_should_log_info(ctx)) {
        printf("Frame submitted; close the window or press Ctrl-C to exit.\n");
        fflush(stdout);
    }
    if (groad_context_should_stop(ctx)) {
        groad_context_finish(ctx, 1);
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 0;
    }

    while (!groad_window_should_close(window) && !interrupted) {
        if (groad_window_wait_events(window) < 0) {
            break;
        }
    }

    groad_context_finish(ctx, 1);
    groad_destroy_context(ctx);
    groad_window_destroy(window);
    return 0;
}
