#define _POSIX_C_SOURCE 200809L

/* Headless, software-only replay export. No window, device, UMD backend
 * selection or render-scale environment variable participates in this path. */
#include "groad_trace.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define EXPORT_MAX_AXIS 8192u
#define EXPORT_MAX_PIXELS UINT64_C(4194304)

struct options {
    const char *trace;
    const char *directory;
    uint32_t draw_limit;
    bool draw_limit_set;
};

static void usage(FILE *output, const char *program)
{
    fprintf(output, "Usage: %s --trace FILE --output-dir NEW [--draw-limit N]\n"
                    "Export software replay color/depth at native trace dimensions, without a window.\n"
                    "NEW must not exist. N is a decimal draw-prefix count (default: every draw).\n",
            program);
}

static int parse_u32(const char *text, uint32_t *value)
{
    char *end;
    unsigned long long parsed;
    if (!text || !text[0]) return -1;
    for (const unsigned char *p = (const unsigned char *)text; *p; ++p)
        if (*p < '0' || *p > '9') return -1;
    errno = 0;
    parsed = strtoull(text, &end, 10);
    if (errno || *end || parsed > UINT32_MAX) return -1;
    *value = (uint32_t)parsed;
    return 0;
}

static int parse_options(int argc, char **argv, struct options *options)
{
    static const struct option long_options[] = {
        {"trace", required_argument, NULL, 't'},
        {"output-dir", required_argument, NULL, 'o'},
        {"draw-limit", required_argument, NULL, 'n'},
        {"help", no_argument, NULL, 'h'},
        {NULL, 0, NULL, 0},
    };
    int option;
    memset(options, 0, sizeof(*options));
    opterr = 0;
    while ((option = getopt_long(argc, argv, "t:o:n:h", long_options, NULL)) != -1) {
        switch (option) {
        case 't':
            if (options->trace || !optarg[0]) return -1;
            options->trace = optarg;
            break;
        case 'o':
            if (options->directory || !optarg[0]) return -1;
            options->directory = optarg;
            break;
        case 'n':
            if (options->draw_limit_set || parse_u32(optarg, &options->draw_limit)) return -1;
            options->draw_limit_set = true;
            break;
        case 'h':
            usage(stdout, argv[0]);
            return 1;
        default: return -1;
        }
    }
    return options->trace && options->directory && optind == argc ? 0 : -1;
}

/* JSON filenames preserve UTF-8 exactly. Reject invalid byte sequences rather
 * than silently change the path's meaning or emit invalid JSON. */
static bool utf8_valid(const char *text)
{
    const unsigned char *p = (const unsigned char *)text;
    while (*p) {
        unsigned char lead = *p++;
        unsigned following;
        if (lead < 0x80) continue;
        if (lead >= 0xc2 && lead <= 0xdf) following = 1;
        else if (lead >= 0xe0 && lead <= 0xef) following = 2;
        else if (lead >= 0xf0 && lead <= 0xf4) following = 3;
        else return false;
        if ((lead == 0xe0 && *p < 0xa0) || (lead == 0xed && *p >= 0xa0) ||
            (lead == 0xf0 && *p < 0x90) || (lead == 0xf4 && *p >= 0x90)) return false;
        while (following--) {
            if ((*p & 0xc0) != 0x80) return false;
            ++p;
        }
    }
    return true;
}

static void json_string(FILE *file, const char *text)
{
    fputc('"', file);
    for (const unsigned char *p = (const unsigned char *)text; *p; ++p) {
        if (*p == '"' || *p == '\\') {
            fputc('\\', file);
            fputc(*p, file);
        } else if (*p < 0x20) fprintf(file, "\\u%04x", (unsigned)*p);
        else fputc(*p, file);
    }
    fputc('"', file);
}

static FILE *create_file(int directory_fd, const char *name)
{
    int fd = openat(directory_fd, name,
                    O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return NULL;
    FILE *file = fdopen(fd, "wb");
    if (!file) {
        int saved_errno = errno;
        close(fd);
        errno = saved_errno;
    }
    return file;
}

static int finish_file(FILE *file)
{
    int error = 0;
    if (ferror(file)) error = errno ? errno : EIO;
    if (fflush(file) != 0 && !error) error = errno ? errno : EIO;
    if (!error && fsync(fileno(file)) != 0) error = errno ? errno : EIO;
    if (fclose(file) != 0 && !error) error = errno ? errno : EIO;
    if (error) { errno = error; return -1; }
    return 0;
}

static int write_words(int directory_fd, const char *name, const void *words, size_t count)
{
    uint8_t buffer[16384];
    FILE *file = create_file(directory_fd, name);
    if (!file) return -1;
    for (size_t position = 0; position < count;) {
        size_t chunk = count - position;
        if (chunk > sizeof(buffer) / 4) chunk = sizeof(buffer) / 4;
        for (size_t i = 0; i < chunk; ++i) {
            uint32_t value;
            memcpy(&value, (const uint8_t *)words + (position + i) * 4, sizeof(value));
            buffer[i * 4] = (uint8_t)value;
            buffer[i * 4 + 1] = (uint8_t)(value >> 8);
            buffer[i * 4 + 2] = (uint8_t)(value >> 16);
            buffer[i * 4 + 3] = (uint8_t)(value >> 24);
        }
        if (fwrite(buffer, 4, chunk, file) != chunk) {
            int error = errno ? errno : EIO;
            fclose(file);
            errno = error;
            return -1;
        }
        position += chunk;
    }
    return finish_file(file);
}

static int write_manifest(int directory_fd, const struct options *options,
                          const struct groad_trace_info *info,
                          const struct mygpu_hw_scene *scene, uint64_t bytes)
{
    const char *temporary = ".scene.json.tmp";
    FILE *file = create_file(directory_fd, temporary);
    bool uniform = true;
    if (!file) return -1;
    for (uint32_t i = 1; i < scene->draw_count; ++i)
        if (scene->draws[i].depth_range_near_q16_16 != scene->draws[0].depth_range_near_q16_16 ||
            scene->draws[i].depth_range_far_q16_16 != scene->draws[0].depth_range_far_q16_16) uniform = false;

    fputs("{\n  \"schema\": \"groad-trace-software-export-v1\",\n"
          "  \"complete\": true,\n  \"trace\": ", file);
    json_string(file, options->trace);
    fprintf(file, ",\n  \"trace_format_version\": %" PRIu32 ",\n"
                  "  \"command_abi_version\": %" PRIu32 ",\n"
                  "  \"trace_body_bytes\": %" PRIu64 ",\n"
                  "  \"trace_body_hash\": \"0x%016" PRIx64 "\",\n"
                  "  \"width\": %" PRIu32 ", \"height\": %" PRIu32 ",\n"
                  "  \"render_width\": %" PRIu32 ", \"render_height\": %" PRIu32 ",\n"
                  "  \"render_scale\": 1,\n"
                  "  \"total_draw_count\": %" PRIu32 ", \"rendered_draw_count\": %" PRIu32 ",\n"
                  "  \"total_vertex_count\": %" PRIu32 ", \"rendered_vertex_count\": %" PRIu32 ",\n"
                  "  \"total_triangle_count\": %" PRIu32 ", \"rendered_triangle_count\": %" PRIu32 ",\n"
                  "  \"texture_count\": %" PRIu32 ",\n"
                  "  \"clear_color_xrgb\": \"0x%08" PRIx32 "\",\n"
                  "  \"depth_ranges_uniform\": %s,\n"
                  "  \"software_reference_id\": ",
            info->format_version, info->command_abi_version, info->body_bytes, info->body_hash,
            info->width, info->height, info->width, info->height,
            info->draw_count, scene->draw_count, info->vertex_count, scene->vertex_count,
            info->triangle_count, scene->triangle_count, info->texture_count, scene->clear_color,
            uniform ? "true" : "false");
    json_string(file, MYGPU_SOFTWARE_REFERENCE_ID);
    fputs(",\n  \"backend\": \"software\",\n"
          "  \"headless\": true,\n"
          "  \"hardware_execution_verified\": false,\n"
          "  \"temporal_inputs_valid\": false,\n"
          "  \"opaque_static_world_verified\": false,\n"
          "  \"clear_policy\": \"unconditional full color and depth clear before replay\",\n"
          "  \"row_order\": \"top-left, row-major\",\n"
          "  \"byte_order\": \"little-endian\",\n", file);
    fprintf(file, "  \"color\": {\"file\": \"color.xrgb8888\", \"format\": \"XRGB8888\", "
                  "\"x_bits_preserved\": true, \"stride_bytes\": %" PRIu32 ", \"bytes\": %" PRIu64 "},\n"
                  "  \"depth\": {\"file\": \"depth.s32\", \"format\": \"signed window depth times 2^24\", "
                  "\"clear_value\": 2147483647, \"stride_bytes\": %" PRIu32 ", \"bytes\": %" PRIu64 "},\n"
                  "  \"draws\": [",
            info->width * 4, bytes, info->width * 4, bytes);
    for (uint32_t i = 0; i < scene->draw_count; ++i) {
        const struct mygpu_hw_draw *draw = &scene->draws[i];
        fprintf(file, "%s\n    {\"index\": %" PRIu32 ", \"first_vertex\": %" PRIu32 ", "
                      "\"vertex_count\": %" PRIu32 ", \"topology\": %" PRIu32 ", "
                      "\"pipeline_state\": %" PRIu32 ", \"depth_test_enabled\": %s, \"depth_write_enabled\": %s, "
                      "\"depth_range_near_q16_16\": %" PRId32 ", \"depth_range_far_q16_16\": %" PRId32 ", "
                      "\"viewport_top_left\": [%" PRId32 ", %" PRId32 ", %" PRId32 ", %" PRId32 "]}",
                i ? "," : "", i, draw->first_vertex, draw->vertex_count, draw->topology, draw->pipeline_state,
                draw->pipeline_state & MYGPU_PIPELINE_DEPTH_TEST_ENABLE ? "true" : "false",
                draw->pipeline_state & MYGPU_PIPELINE_DEPTH_WRITE_ENABLE ? "true" : "false",
                draw->depth_range_near_q16_16, draw->depth_range_far_q16_16,
                draw->viewport_x, draw->viewport_y, draw->viewport_width, draw->viewport_height);
    }
    fputs("\n  ],\n  \"limitations\": [\"software replay is not a KU5P depth capture\", "
          "\"trace replay does not preserve live clear history\", "
          "\"draw prefix does not establish static-world or transparency classification\", "
          "\"replay uses per-draw quantized MVP and depth range\"]\n}\n", file);
    if (finish_file(file) != 0) return -1;
    /* Publish the completed record atomically without ever replacing a name. */
    if (linkat(directory_fd, temporary, directory_fd, "scene.json", 0) != 0) return -1;
    if (unlinkat(directory_fd, temporary, 0) != 0 || fsync(directory_fd) != 0) {
        int error = errno;
        (void)unlinkat(directory_fd, "scene.json", 0);
        errno = error;
        return -1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    struct options options;
    struct groad_trace *trace = NULL;
    struct groad_trace_info info;
    struct mygpu_hw_scene scene;
    struct mygpu_pipeline *pipeline = NULL;
    struct mygpu_framebuffer framebuffer = {0};
    struct stat existing;
    uint32_t *color = NULL;
    int32_t *depth = NULL;
    uint32_t draw_limit;
    uint64_t pixels;
    int directory_fd = -1, rc = 1;
    int parsed = parse_options(argc, argv, &options);
    if (parsed > 0) return 0;
    if (parsed < 0) { usage(stderr, argv[0]); return 2; }
    if (!utf8_valid(options.trace)) {
        fprintf(stderr, "groad_trace_export: trace path must be valid UTF-8 for JSON provenance\n");
        return 2;
    }
    if (lstat(options.directory, &existing) == 0) {
        fprintf(stderr, "groad_trace_export: output path already exists: %s\n", options.directory);
        return 1;
    }
    if (errno != ENOENT) { perror("groad_trace_export: inspect output path"); return 1; }
    if (groad_trace_load(options.trace, &trace) != 0 || groad_trace_get_info(trace, &info) != 0) {
        perror("groad_trace_export: load trace"); goto out;
    }
    pixels = (uint64_t)info.width * info.height;
    if (!info.width || !info.height || info.width > EXPORT_MAX_AXIS || info.height > EXPORT_MAX_AXIS ||
        pixels > EXPORT_MAX_PIXELS || pixels > SIZE_MAX / sizeof(uint32_t)) {
        fprintf(stderr, "groad_trace_export: unsupported dimensions %" PRIu32 "x%" PRIu32 "\n", info.width, info.height);
        goto out;
    }
    draw_limit = options.draw_limit_set ? options.draw_limit : info.draw_count;
    if (draw_limit > info.draw_count || groad_trace_get_scene_prefix(trace, draw_limit, &scene) != 0) {
        fprintf(stderr, "groad_trace_export: invalid draw prefix %" PRIu32 " (trace has %" PRIu32 ")\n", draw_limit, info.draw_count);
        goto out;
    }
    color = calloc((size_t)pixels, sizeof(*color));
    depth = malloc((size_t)pixels * sizeof(*depth));
    pipeline = mygpu_pipeline_create((int)info.width, (int)info.height);
    if (!color || !depth || !pipeline) { perror("groad_trace_export: allocate software surfaces"); goto out; }
    framebuffer = (struct mygpu_framebuffer){.pixels = color, .stride = info.width * 4,
        .width = (int)info.width, .height = (int)info.height};
    mygpu_pipeline_bind_framebuffer(pipeline, &framebuffer);
    if (mygpu_pipeline_render_scene(pipeline, &scene) != 0 ||
        mygpu_pipeline_copy_depth_q24(pipeline, depth, (size_t)pixels, info.width) != 0) {
        perror("groad_trace_export: render/copy software frame"); goto out;
    }
    if (mkdir(options.directory, 0700) != 0) { perror("groad_trace_export: create output directory"); goto out; }
    directory_fd = open(options.directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (directory_fd < 0) { perror("groad_trace_export: open output directory"); goto out; }
    if (write_words(directory_fd, "color.xrgb8888", color, (size_t)pixels) != 0 ||
        write_words(directory_fd, "depth.s32", depth, (size_t)pixels) != 0 ||
        write_manifest(directory_fd, &options, &info, &scene, pixels * 4) != 0) {
        perror("groad_trace_export: write output"); goto out;
    }
    printf("Exported software trace prefix %" PRIu32 "/%" PRIu32 " draws, %" PRIu32 "x%" PRIu32 " pixels to %s\n",
           draw_limit, info.draw_count, info.width, info.height, options.directory);
    rc = 0;
out:
    if (directory_fd >= 0 && close(directory_fd) != 0 && rc == 0) {
        perror("groad_trace_export: close output directory"); rc = 1;
    }
    mygpu_pipeline_destroy(pipeline);
    free(color); free(depth);
    groad_trace_destroy(trace);
    return rc;
}
