#define _GNU_SOURCE

#include "groad_image.h"
#include "groad_umd.h"
#include "groad_demo_asset.h"

#include <errno.h>
#include <getopt.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define APP_TITLE "KU5P XDMA FPGA Textured Cube"
#define APP_ID "ku5p-xdma-textured-cube"
#define APP_LABEL "textured-cube-fpga"
#define DEFAULT_TEXTURE_PATH "assets/quake/qw/skins/player_base.png"

static volatile sig_atomic_t interrupted;

struct options {
    const char *drm_dev;
    const char *texture_path;
    int width;
    int height;
    int fps;
    unsigned frame_limit;
    bool no_frame_sleep;
    bool benchmark_mode;
};

struct textured_vertex {
    float x;
    float y;
    float z;
    float u;
    float v;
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
            "  -t, --texture PATH    PNG texture, default %s\n"
            "      --fps N           Animation FPS, default %d\n"
            "  -W, --width PX        Window/frame width, default %d\n"
            "  -H, --height PX       Window/frame height, default %d\n"
            "      --drm DEV         DRM render/card node, default auto\n"
            "      --frame-limit N   Stop after N displayed frames\n"
            "      --no-frame-sleep  Disable the animation FPS limiter\n"
            "      --benchmark-frames N\n"
            "                        Render N frames without sleep and report FPS\n"
            "  -h, --help            Show this help\n",
            argv0, DEFAULT_TEXTURE_PATH, MYGPU_DEFAULT_FPS,
            MYGPU_DEFAULT_WIDTH, MYGPU_DEFAULT_HEIGHT);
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
        {"texture", required_argument, NULL, 't'},
        {"fps", required_argument, NULL, 1001},
        {"width", required_argument, NULL, 'W'},
        {"height", required_argument, NULL, 'H'},
        {"drm", required_argument, NULL, 1002},
        {"frame-limit", required_argument, NULL, 1003},
        {"no-frame-sleep", no_argument, NULL, 1004},
        {"benchmark-frames", required_argument, NULL, 1005},
        {"help", no_argument, NULL, 'h'},
        {0, 0, 0, 0},
    };

    opts->width = MYGPU_DEFAULT_WIDTH;
    opts->height = MYGPU_DEFAULT_HEIGHT;
    opts->fps = MYGPU_DEFAULT_FPS;

    for (;;) {
        int c = getopt_long(argc, argv, "t:W:H:h", long_opts, NULL);

        if (c == -1) {
            break;
        }
        switch (c) {
        case 't':
            opts->texture_path = optarg;
            break;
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
            if (!parse_int(optarg, &opts->fps) || opts->fps > 240) {
                fprintf(stderr, "Invalid FPS: %s\n", optarg);
                return -1;
            }
            break;
        case 1002:
            opts->drm_dev = optarg;
            break;
        case 1003:
            if (!parse_unsigned(optarg, &opts->frame_limit)) {
                fprintf(stderr, "Invalid frame limit: %s\n", optarg);
                return -1;
            }
            break;
        case 1004:
            opts->no_frame_sleep = true;
            break;
        case 1005:
            if (!parse_unsigned(optarg, &opts->frame_limit) ||
                opts->frame_limit == 0) {
                fprintf(stderr, "Invalid benchmark frame count: %s\n",
                        optarg);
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

static void emit_textured_vertex(struct groad_context *ctx,
                                 const struct textured_vertex *vertex)
{
    groadTexCoord2f(ctx, vertex->u, vertex->v);
    groadVertex3f(ctx, vertex->x, vertex->y, vertex->z);
}

static void draw_textured_cube(struct groad_context *ctx,
                               int width, int height,
                               float angle_degrees)
{
    static const struct textured_vertex triangles[36] = {
        /* Back. */
        {-1, -1, -1, 0, 1}, { 1, -1, -1, 1, 1}, { 1,  1, -1, 1, 0},
        {-1, -1, -1, 0, 1}, { 1,  1, -1, 1, 0}, {-1,  1, -1, 0, 0},
        /* Front. */
        {-1, -1,  1, 0, 1}, { 1,  1,  1, 1, 0}, { 1, -1,  1, 1, 1},
        {-1, -1,  1, 0, 1}, {-1,  1,  1, 0, 0}, { 1,  1,  1, 1, 0},
        /* Left. */
        {-1, -1, -1, 0, 1}, {-1,  1, -1, 0, 0}, {-1,  1,  1, 1, 0},
        {-1, -1, -1, 0, 1}, {-1,  1,  1, 1, 0}, {-1, -1,  1, 1, 1},
        /* Right. */
        { 1, -1, -1, 0, 1}, { 1, -1,  1, 1, 1}, { 1,  1,  1, 1, 0},
        { 1, -1, -1, 0, 1}, { 1,  1,  1, 1, 0}, { 1,  1, -1, 0, 0},
        /* Top. */
        {-1,  1, -1, 0, 0}, { 1,  1, -1, 1, 0}, { 1,  1,  1, 1, 1},
        {-1,  1, -1, 0, 0}, { 1,  1,  1, 1, 1}, {-1,  1,  1, 0, 1},
        /* Bottom. */
        {-1, -1, -1, 0, 0}, {-1, -1,  1, 0, 1}, { 1, -1,  1, 1, 1},
        {-1, -1, -1, 0, 0}, { 1, -1,  1, 1, 1}, { 1, -1, -1, 1, 0},
    };
    float aspect;

    if (!ctx || width <= 0 || height <= 0) {
        return;
    }

    aspect = (float)width / (float)height;
    groadViewport(ctx, 0, 0, width, height);
    groadClearColor(ctx, 22, 26, 30);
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

    groadEnable(ctx, GROAD_TEXTURE_2D);
    groadColor4ub(ctx, 255, 255, 255, 255);
    groadBegin(ctx, GROAD_TRIANGLES);
    for (size_t i = 0; i < sizeof(triangles) / sizeof(triangles[0]); ++i) {
        emit_textured_vertex(ctx, &triangles[i]);
    }
    groadEnd(ctx);
    groadDisable(ctx, GROAD_TEXTURE_2D);
}

int main(int argc, char **argv)
{
    struct options opts = {0};
    struct groad_window_config window_cfg = {0};
    struct groad_window *window = NULL;
    struct groad_context *ctx = NULL;
    struct groad_image texture = {0};
    unsigned frame_count = 0;
    uint8_t phase = 0;

    if (parse_options(argc, argv, &opts) != 0) {
        usage(argv[0]);
        return 2;
    }
    char asset_path[PATH_MAX];
    opts.texture_path = groad_demo_asset(opts.texture_path, DEFAULT_TEXTURE_PATH, asset_path);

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

    if (groad_image_load_png(opts.texture_path, &texture) != 0) {
        perror(opts.texture_path);
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }
    if (groadTexImage2D(ctx, GROAD_TEXTURE_2D, 0, GROAD_RGBA,
                        texture.width, texture.height, 0, GROAD_RGBA,
                        GROAD_UNSIGNED_BYTE, texture.rgba) != 0) {
        fprintf(stderr, "Unsupported texture image %s (%dx%d): %s\n",
                opts.texture_path, texture.width, texture.height,
                strerror(errno));
        groad_image_destroy(&texture);
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }
    if (groad_context_should_log_info(ctx)) {
        printf("Loaded textured-cube image: %s (%dx%d)\n",
               opts.texture_path, texture.width, texture.height);
    }
    groad_image_destroy(&texture);

    if (groad_context_use_fpga(ctx, APP_LABEL, opts.benchmark_mode) != 0) {
        perror("groad_context_use_fpga");
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }
    if (groad_context_should_log_info(ctx)) {
        printf("Animating FPGA textured cube through GROAD UMD, FPS=%d\n",
               opts.fps);
        printf("Close the window or press Ctrl-C to exit.\n");
        fflush(stdout);
    }

    while (!groad_window_should_close(window) && !interrupted) {
        struct groad_framebuffer fb = {0};
        float angle = ((float)phase / 256.0f) * 360.0f;

        if (groad_context_begin_window_frame(ctx, window, &fb) != 0) {
            groad_destroy_context(ctx);
            groad_window_destroy(window);
            return 1;
        }

        groad_context_begin_build(ctx);
        if (groad_context_begin_scene(ctx) != 0) {
            fprintf(stderr, "Failed to begin FPGA textured-cube scene.\n");
            groad_destroy_context(ctx);
            groad_window_destroy(window);
            return 1;
        }
        draw_textured_cube(ctx, fb.width, fb.height, angle);
        if (groad_context_end_scene(ctx) != 0) {
            fprintf(stderr, "Failed to capture textured-cube scene.\n");
            groad_destroy_context(ctx);
            groad_window_destroy(window);
            return 1;
        }
        groad_context_end_build(ctx);

        if (groad_context_present_captured_scene(ctx, window, &fb) != 0) {
            fprintf(stderr, "FPGA textured-cube queue/present failed.\n");
            groad_destroy_context(ctx);
            groad_window_destroy(window);
            return 1;
        }

        if (groad_context_poll_events(ctx, window, frame_count + 1) < 0) {
            break;
        }
        ++frame_count;

        if (groad_context_should_stop(ctx) ||
            (opts.frame_limit != 0 && frame_count >= opts.frame_limit)) {
            break;
        }

        phase += 3;
        if (!opts.no_frame_sleep) {
            groad_sleep_for_frame(opts.fps, &interrupted);
        }
    }

    if (groad_context_flush(ctx) != 0) {
        fprintf(stderr, "FPGA textured-cube pipeline flush failed.\n");
        groad_destroy_context(ctx);
        groad_window_destroy(window);
        return 1;
    }
    groad_context_finish(ctx, frame_count);
    groad_destroy_context(ctx);
    groad_window_destroy(window);
    return 0;
}
