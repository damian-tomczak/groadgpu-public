#define _GNU_SOURCE

#include "groad_umd.h"

#include <errno.h>
#include <getopt.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define APP_TITLE "KU5P XDMA FPGA Cube"
#define APP_ID "ku5p-xdma-cube"

#define CUBE_GETOPT_SHORT "W:H:h"

static volatile sig_atomic_t interrupted;

struct options {
    const char *drm_dev;
    int width;
    int height;
    int fps;
    unsigned frame_limit;
    bool no_frame_sleep;
    bool benchmark_mode;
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
            "      --fps N            Animation FPS, default %d\n"
            "  -W, --width PX         Window/frame width, default %d\n"
            "  -H, --height PX        Window/frame height, default %d\n"
            "      --drm DEV          DRM render/card node, default auto\n"
            "      --frame-limit N    Stop after N displayed frames, default unlimited\n"
            "      --no-frame-sleep   Disable the animation FPS sleep limiter\n"
            "      --benchmark-frames N\n"
            "                         Render N frames without FPS sleep and print FPS at end\n"
            "  -h, --help             Show this help\n",
            argv0, MYGPU_DEFAULT_FPS, MYGPU_DEFAULT_WIDTH,
            MYGPU_DEFAULT_HEIGHT);
}

static bool parse_unsigned(const char *text, unsigned *out)
{
    char *end = NULL;
    unsigned long value;

    errno = 0;
    value = strtoul(text, &end, 0);
    if (errno || end == text || *end != '\0' || value > 1000000ul) {
        return false;
    }
    *out = (unsigned)value;
    return true;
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
        {"fps", required_argument, NULL, 1003},
        {"width", required_argument, NULL, 'W'},
        {"height", required_argument, NULL, 'H'},
        {"drm", required_argument, NULL, 1004},
        {"frame-limit", required_argument, NULL, 1010},
        {"no-frame-sleep", no_argument, NULL, 1012},
        {"benchmark-frames", required_argument, NULL, 1013},
        {"help", no_argument, NULL, 'h'},
        {0, 0, 0, 0},
    };

    opts->width = MYGPU_DEFAULT_WIDTH;
    opts->height = MYGPU_DEFAULT_HEIGHT;
    opts->fps = MYGPU_DEFAULT_FPS;

    for (;;) {
        int c = getopt_long(argc, argv, CUBE_GETOPT_SHORT, long_opts, NULL);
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
        case 1003:
            if (!parse_int(optarg, &opts->fps) || opts->fps > 240) {
                fprintf(stderr, "Invalid FPS: %s\n", optarg);
                return -1;
            }
            break;
        case 1004:
            opts->drm_dev = optarg;
            break;
        case 1010:
            if (!parse_unsigned(optarg, &opts->frame_limit)) {
                fprintf(stderr, "Invalid frame limit: %s\n", optarg);
                return -1;
            }
            break;
        case 1012:
            opts->no_frame_sleep = true;
            break;
        case 1013:
            if (!parse_unsigned(optarg, &opts->frame_limit) ||
                opts->frame_limit == 0) {
                fprintf(stderr, "Invalid benchmark frame count: %s\n", optarg);
                return -1;
            }
            opts->benchmark_mode = true;
            opts->no_frame_sleep = true;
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

static void set_xrgb(struct groad_context *ctx, uint32_t color)
{
    groadColor4ub(ctx, (uint8_t)((color >> 16) & 0xffu),
                  (uint8_t)((color >> 8) & 0xffu),
                  (uint8_t)(color & 0xffu),
                  (uint8_t)((color >> 24) & 0xffu));
}

static void draw_cube_fixed_pipeline(struct groad_context *ctx,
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
    float aspect;

    if (!ctx || width <= 0 || height <= 0) {
        return;
    }

    aspect = (float)width / (float)height;
    groadViewport(ctx, 0, 0, width, height);
    groadClearColor(ctx, 32, 32, 32);
    groadClear(ctx);
    groadMatrixMode(ctx, GROAD_PROJECTION);
    groadLoadIdentity(ctx);
    groadPerspective(ctx, 42.0f, aspect, 0.1f, 100.0f);
    groadMatrixMode(ctx, GROAD_MODELVIEW);
    groadLoadIdentity(ctx);
    groadLookAt(ctx, 0.0f, 2.6f, 5.2f,
                0.0f, 0.0f, 0.0f,
                0.0f, 1.0f, 0.0f);
    groadRotatef(ctx, angle_degrees, 0.0f, 1.0f, 0.0f);

    groadBegin(ctx, GROAD_TRIANGLES);
    for (size_t i = 0; i < 12; ++i) {
        set_xrgb(ctx, colors[i]);
        for (size_t j = 0; j < 3; ++j) {
            const float *v = vertices[triangles[i][j]];

            groadVertex3f(ctx, v[0], v[1], v[2]);
        }
    }
    groadEnd(ctx);
}

int main(int argc, char **argv)
{
    struct options opts = {0};
    struct groad_window_config window_cfg = {0};
    struct groad_window *window = NULL;
    struct groad_context *pipe = NULL;
    unsigned frame_count = 0;
    uint8_t phase = 0;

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

    pipe = groad_create_context(opts.width, opts.height);
    if (!pipe) {
        perror("groad_create_context");
        groad_window_destroy(window);
        return 1;
    }

    if (groad_context_use_fpga(pipe, "cube-fpga",
                               opts.benchmark_mode) != 0) {
        perror("groad_context_use_fpga");
        groad_destroy_context(pipe);
        groad_window_destroy(window);
        return 1;
    }
    if (groad_context_should_log_info(pipe)) {
        printf("Animating FPGA cube through GROAD UMD, FPS=%d\n",
               opts.fps);
        printf("Close the window or press Ctrl-C to exit.\n");
        fflush(stdout);
    }

    while (!groad_window_should_close(window) && !interrupted) {
        struct groad_framebuffer fb = {0};
        float angle = ((float)phase / 256.0f) * 360.0f;

        if (groad_context_begin_window_frame(pipe, window, &fb) != 0) {
            groad_destroy_context(pipe);
            groad_window_destroy(window);
            return 1;
        }

        groad_context_begin_build(pipe);
        if (groad_context_begin_scene(pipe) != 0) {
            fprintf(stderr, "Failed to begin FPGA cube scene capture.\n");
            groad_destroy_context(pipe);
            groad_window_destroy(window);
            return 1;
        }
        draw_cube_fixed_pipeline(pipe, opts.width, opts.height, angle);
        if (groad_context_end_scene(pipe) != 0) {
            fprintf(stderr,
                    "Failed to capture cube scene through groad fixed pipeline.\n");
            groad_destroy_context(pipe);
            groad_window_destroy(window);
            return 1;
        }
        groad_context_end_build(pipe);

        if (groad_context_present_captured_scene(pipe, window, &fb) != 0) {
            fprintf(stderr, "FPGA cube queue/present failed.\n");
            groad_destroy_context(pipe);
            groad_window_destroy(window);
            return 1;
        }

        if (groad_context_poll_events(pipe, window, frame_count + 1) < 0) {
            break;
        }
        ++frame_count;

        if (groad_context_should_stop(pipe)) {
            break;
        }

        if (opts.frame_limit != 0 && frame_count >= opts.frame_limit) {
            break;
        }

        phase += 3;
        if (!opts.no_frame_sleep) {
            groad_sleep_for_frame(opts.fps, &interrupted);
        }
    }

    if (groad_context_flush(pipe) != 0) {
        fprintf(stderr, "FPGA cube pipeline flush failed.\n");
        groad_destroy_context(pipe);
        groad_window_destroy(window);
        return 1;
    }
    groad_context_finish(pipe, frame_count);
    groad_destroy_context(pipe);
    groad_window_destroy(window);
    return 0;
}
