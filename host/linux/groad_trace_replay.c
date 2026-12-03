#define _POSIX_C_SOURCE 200809L

#include "groad_umd.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <getopt.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum replay_backend {
    REPLAY_SOFTWARE,
    REPLAY_FPGA,
};

struct replay_options {
    const char *trace_path;
    const char *window_drm;
    enum replay_backend backend;
    uint32_t draw_limit;
    bool draw_limit_set;
    bool info_only;
    bool no_wait;
    const char *render_scale;
};

static volatile sig_atomic_t interrupted;

static void handle_signal(int signo)
{
    (void)signo;
    interrupted = 1;
}

static void usage(const char *argv0)
{
    fprintf(stderr,
            "Usage: %s --trace FILE --backend software|fpga [options]\n"
            "\n"
            "Options:\n"
            "  -t, --trace FILE       One-frame UMD .gtrace file\n"
            "  -b, --backend NAME     software or fpga\n"
            "      --draw-limit N     Replay only the first N draw calls\n"
            "      --info-only        Validate and describe the trace, then exit\n"
            "      --no-wait          Exit after submitting and finishing one frame\n"
            "      --render-scale N   Software render divisor (1 or 2), then expand\n"
            "      --window-drm DEV   DRM node used to allocate Wayland buffers\n"
            "  -h, --help             Show this help\n",
            argv0);
}

static int parse_u32(const char *text, uint32_t *value)
{
    char *end = NULL;
    unsigned long long parsed;

    errno = 0;
    parsed = strtoull(text, &end, 0);
    if (errno != 0 || !end || end == text || *end != '\0' ||
        parsed > UINT32_MAX) {
        errno = EINVAL;
        return -1;
    }
    *value = (uint32_t)parsed;
    return 0;
}

static const char *topology_name(uint32_t topology)
{
    switch (topology) {
    case MYGPU_DRAW_TRIANGLES:
        return "triangles";
    case MYGPU_DRAW_QUADS:
        return "quads";
    case MYGPU_DRAW_TRIANGLE_STRIP:
        return "triangle-strip";
    case MYGPU_DRAW_TRIANGLE_FAN:
        return "triangle-fan";
    case MYGPU_DRAW_POLYGON:
        return "polygon";
    default:
        return "unknown";
    }
}

static void print_draw_inputs(const struct mygpu_hw_scene *scene, uint32_t index)
{
    const struct mygpu_hw_draw *draw = &scene->draws[index];

    printf("GROAD draw MVP Q16.16:");
    for (unsigned i = 0; i < 16; ++i) {
        printf(" %d", draw->mvp_q16_16[i]);
    }
    printf("\nGROAD draw depth range Q16.16: %d %d\n",
           draw->depth_range_near_q16_16, draw->depth_range_far_q16_16);
    for (uint32_t i = 0; i < draw->vertex_count; ++i) {
        uint32_t vertex_index = draw->first_vertex + i;
        const struct mygpu_hw_model_vertex *v = &scene->model_vertices[vertex_index];

        printf("GROAD draw vertex: index=%u xyz_q16_16=(%d,%d,%d) "
               "uv_q17_15=(%d,%d) color=0x%08x flags=0x%08x\n",
               vertex_index, v->x_q16_16, v->y_q16_16, v->z_q16_16,
               v->u_q17_15, v->v_q17_15, v->color, v->flags);
        if (v->flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) {
            uint32_t slot = (v->flags & MYGPU_PRIMITIVE_TEXTURE_SLOT_MASK) >>
                MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;
            const struct mygpu_hw_texture_resource *t = &scene->texture_resources[slot];

            printf("GROAD draw texture: vertex=%u texture_index=%u object=%u "
                   "generation=%u size=%ux%u format=%u mip_levels=%u "
                   "min_filter=%u mag_filter=%u wrap_s=%u wrap_t=%u\n",
                   vertex_index, slot, t->object_name, t->generation,
                   t->width, t->height, t->format, t->mip_level_count,
                   t->min_filter, t->mag_filter, t->wrap_s, t->wrap_t);
        }
    }
}

static int parse_options(int argc, char **argv, struct replay_options *opts)
{
    static const struct option long_options[] = {
        {"trace", required_argument, NULL, 't'},
        {"backend", required_argument, NULL, 'b'},
        {"window-drm", required_argument, NULL, 1000},
        {"draw-limit", required_argument, NULL, 1001},
        {"info-only", no_argument, NULL, 1002},
        {"no-wait", no_argument, NULL, 1003},
        {"render-scale", required_argument, NULL, 1004},
        {"help", no_argument, NULL, 'h'},
        {0, 0, 0, 0},
    };
    bool backend_set = false;

    for (;;) {
        int option = getopt_long(argc, argv, "t:b:h", long_options, NULL);

        if (option == -1) {
            break;
        }
        switch (option) {
        case 't':
            opts->trace_path = optarg;
            break;
        case 'b':
            if (strcmp(optarg, "software") == 0) {
                opts->backend = REPLAY_SOFTWARE;
            } else if (strcmp(optarg, "fpga") == 0) {
                opts->backend = REPLAY_FPGA;
            } else {
                fprintf(stderr, "Unknown replay backend: %s\n", optarg);
                return -1;
            }
            backend_set = true;
            break;
        case 1000:
            opts->window_drm = optarg;
            break;
        case 1001:
            if (parse_u32(optarg, &opts->draw_limit) != 0) {
                fprintf(stderr, "Invalid draw limit: %s\n", optarg);
                return -1;
            }
            opts->draw_limit_set = true;
            break;
        case 1002:
            opts->info_only = true;
            break;
        case 1003:
            opts->no_wait = true;
            break;
        case 1004:
            if (strcmp(optarg, "1") != 0 && strcmp(optarg, "2") != 0) {
                fprintf(stderr, "Render scale must be 1 or 2\n");
                return -1;
            }
            opts->render_scale = optarg;
            break;
        case 'h':
            usage(argv[0]);
            exit(0);
        default:
            return -1;
        }
    }
    if (!opts->trace_path || (!opts->info_only && !backend_set) ||
        optind != argc || (opts->render_scale && opts->backend == REPLAY_FPGA)) {
        return -1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    struct replay_options options = {0};
    struct groad_trace_info info;
    struct groad_trace *trace = NULL;
    struct groad_window_config window_config = {0};
    struct groad_window *window = NULL;
    struct groad_context *context = NULL;
    struct groad_framebuffer framebuffer = {0};
    struct mygpu_hw_scene replay_scene;
    uint32_t draw_limit;
    const char *backend_name;
    int rc = 1;

    if (parse_options(argc, argv, &options) != 0) {
        usage(argv[0]);
        return 2;
    }
    if (options.render_scale &&
        setenv("GROAD_REPLAY_RENDER_SCALE", options.render_scale, 1) != 0) {
        perror("set replay render scale");
        return 1;
    }
    if (groad_trace_load(options.trace_path, &trace) != 0) {
        fprintf(stderr, "Cannot load UMD trace %s: %s\n",
                options.trace_path, strerror(errno));
        return 1;
    }
    if (groad_trace_get_info(trace, &info) != 0) {
        goto out;
    }
    backend_name = options.info_only ? "info" :
        (options.backend == REPLAY_FPGA ? "fpga" : "software");
    printf("GROAD UMD trace: file=%s version=%u command_abi=0x%08x "
           "size=%ux%u vertices=%u "
           "triangles=%u draws=%u textures=%u body=%llu "
           "hash=0x%016llx backend=%s\n",
           options.trace_path, info.format_version, info.command_abi_version,
           info.width, info.height,
           info.vertex_count, info.triangle_count, info.draw_count,
           info.texture_count, (unsigned long long)info.body_bytes,
           (unsigned long long)info.body_hash, backend_name);
    draw_limit = options.draw_limit_set ? options.draw_limit : info.draw_count;
    if (draw_limit > info.draw_count ||
        groad_trace_get_scene_prefix(trace, draw_limit, &replay_scene) != 0) {
        fprintf(stderr, "Invalid draw prefix: %u (trace has %u draws)\n",
                draw_limit, info.draw_count);
        goto out;
    }
    printf("GROAD replay prefix: draws=%u/%u vertices=%u triangles=%u\n",
           draw_limit, info.draw_count, replay_scene.vertex_count,
           replay_scene.triangle_count);
    if (draw_limit != 0) {
        const struct mygpu_hw_draw *draw =
            &replay_scene.draws[draw_limit - 1u];

        printf("GROAD replay last draw: index=%u first_vertex=%u "
               "vertices=%u topology=%s pipeline=0x%08x "
               "viewport=%d,%d %dx%d\n",
               draw_limit - 1u, draw->first_vertex, draw->vertex_count,
               topology_name(draw->topology), draw->pipeline_state,
               draw->viewport_x, draw->viewport_y,
               draw->viewport_width, draw->viewport_height);
    }
    fflush(stdout);

    if (options.info_only) {
        if (draw_limit != 0) {
            print_draw_inputs(&replay_scene, draw_limit - 1u);
        }
        rc = 0;
        goto out;
    }

    if (options.backend == REPLAY_SOFTWARE) {
        printf("GROAD software reference: %s\n", MYGPU_SOFTWARE_REFERENCE_ID);
        fflush(stdout);
    }

    signal(SIGINT, handle_signal);
    signal(SIGTERM, handle_signal);
    window_config.title = options.backend == REPLAY_FPGA ?
        "GROAD UMD Trace - FPGA" : "GROAD UMD Trace - Software";
    window_config.app_id = options.backend == REPLAY_FPGA ?
        "groad-trace-fpga" : "groad-trace-software";
    window_config.drm_dev = options.window_drm;
    window_config.width = (int)info.width;
    window_config.height = (int)info.height;
    if (groad_window_create(&window, &window_config) != 0) {
        perror("groad_window_create");
        goto out;
    }
    context = groad_create_context((int)info.width, (int)info.height);
    if (!context) {
        perror("groad_create_context");
        goto out;
    }
    if (options.backend == REPLAY_FPGA) {
        if (groad_context_use_fpga(context, "trace-fpga", false) != 0) {
            perror("groad_context_use_fpga");
            goto out;
        }
    } else if (groad_context_use_software(context, "trace-software", false) !=
               0) {
        perror("groad_context_use_software");
        goto out;
    }

    if (groad_context_begin_window_frame(context, window, &framebuffer) != 0) {
        perror("groad_context_begin_window_frame");
        goto out;
    }
    if (groad_context_replay_trace_prefix(context, window, trace,
                                          draw_limit,
                                          &framebuffer) != 0) {
        perror("groad_context_replay_trace_prefix");
        goto out;
    }
    if (options.backend == REPLAY_SOFTWARE) {
        groad_context_finish_frame(context, 1);
    }
    if (!options.no_wait && !groad_context_should_stop(context)) {
        printf("Trace frame submitted; close the window or press Ctrl-C to exit.\n");
        fflush(stdout);
        while (!interrupted && !groad_window_should_close(window)) {
            if (groad_window_wait_events(window) < 0) {
                break;
            }
        }
    }
    groad_context_finish(context, 1);
    rc = 0;

out:
    if (context) {
        groad_destroy_context(context);
    }
    if (window) {
        groad_window_destroy(window);
    }
    groad_trace_destroy(trace);
    return rc;
}
