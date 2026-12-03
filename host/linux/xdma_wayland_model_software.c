#define _GNU_SOURCE

#include "groad_umd.h"
#include "groad_demo_asset.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <float.h>
#include <getopt.h>
#include <math.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define APP_TITLE "KU5P Software Model"
#define APP_ID "ku5p-model-software"
#define MODEL_GETOPT_SHORT "m:W:H:h"

#define DEFAULT_MODEL_PATH "assets/models/stanford_bunny_res3.ply"
#define DEPTH_SCALE 16777216.0f
#define MODEL_INDEX_CACHE_SIZE 4u
#define MYGPU_PI 3.14159265358979323846f

struct model_vertex {
    float x;
    float y;
    float z;
};

struct model_triangle {
    uint32_t i0;
    uint32_t i1;
    uint32_t i2;
};

struct model_mesh {
    struct model_vertex *vertices;
    struct model_triangle *triangles;
    uint32_t vertex_count;
    uint32_t triangle_count;
    float center_x;
    float center_y;
    float center_z;
    float scale;
};

struct index_cache_stats {
    uint64_t hits;
    uint64_t misses;
    uint64_t refs;
};

struct projected_vertex {
    float sx;
    float sy;
    float depth;
    bool valid;
};

struct options {
    const char *drm_dev;
    const char *model_path;
    unsigned max_triangles;
    unsigned frame_limit;
    int width;
    int height;
    int fps;
    bool benchmark_mode;
    bool no_frame_sleep;
};

struct software_renderer {
    float *depth;
    size_t depth_count;
};

static volatile sig_atomic_t interrupted;

static void on_signal(int signo)
{
    (void)signo;
    interrupted = 1;
}

static int clamp_int(int value, int low, int high)
{
    if (value < low) {
        return low;
    }
    if (value > high) {
        return high;
    }
    return value;
}

static int16_t screen_coord(float value)
{
    return (int16_t)clamp_int((int)lrintf(value), -32768, 32767);
}

static int32_t depth_coord(float value)
{
    double scaled = (double)value * (double)DEPTH_SCALE;

    if (scaled < (double)INT32_MIN) {
        return INT32_MIN;
    }
    if (scaled > (double)INT32_MAX) {
        return INT32_MAX;
    }
    return (int32_t)llround(scaled);
}

static bool parse_unsigned(const char *text, unsigned *out)
{
    char *end = NULL;
    unsigned long value;

    errno = 0;
    value = strtoul(text, &end, 0);
    if (errno || end == text || *end != '\0' || value > 1000000000ul) {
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

static void usage(const char *argv0)
{
    fprintf(stderr,
            "Usage: %s [options]\n"
            "\n"
            "Options:\n"
            "  -m, --model PATH       ASCII PLY model, default %s\n"
            "      --max-triangles N  Use first N visible triangles, 0 means all\n"
            "      --fps N            Animation FPS, default %d\n"
            "  -W, --width PX         Window/frame width, default %d\n"
            "  -H, --height PX        Window/frame height, default %d\n"
            "      --drm DEV          DRM render/card node, default auto\n"
            "      --frame-limit N    Stop after N displayed frames, default unlimited\n"
            "      --no-frame-sleep   Disable the animation FPS sleep limiter\n"
            "      --benchmark-frames N\n"
            "                         Render N frames without FPS sleep and print final FPS\n"
            "  -h, --help             Show this help\n",
            argv0, DEFAULT_MODEL_PATH, MYGPU_DEFAULT_FPS,
            MYGPU_DEFAULT_WIDTH, MYGPU_DEFAULT_HEIGHT);
}

static int parse_options(int argc, char **argv, struct options *opts)
{
    static const struct option long_opts[] = {
        {"model", required_argument, NULL, 'm'},
        {"max-triangles", required_argument, NULL, 1004},
        {"fps", required_argument, NULL, 1005},
        {"width", required_argument, NULL, 'W'},
        {"height", required_argument, NULL, 'H'},
        {"drm", required_argument, NULL, 1006},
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
        int c = getopt_long(argc, argv, MODEL_GETOPT_SHORT, long_opts, NULL);

        if (c == -1) {
            break;
        }
        switch (c) {
        case 'm':
            opts->model_path = optarg;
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
        case 1004:
            if (!parse_unsigned(optarg, &opts->max_triangles)) {
                fprintf(stderr, "Invalid max triangle count: %s\n", optarg);
                return -1;
            }
            break;
        case 1005:
            if (!parse_int(optarg, &opts->fps) || opts->fps > 240) {
                fprintf(stderr, "Invalid FPS: %s\n", optarg);
                return -1;
            }
            break;
        case 1006:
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

static void software_renderer_destroy(struct software_renderer *renderer)
{
    if (!renderer) {
        return;
    }
    free(renderer->depth);
    memset(renderer, 0, sizeof(*renderer));
}

static int software_renderer_prepare(struct software_renderer *renderer,
                                     const struct groad_framebuffer *fb)
{
    size_t count;
    float *depth;

    if (!renderer || !fb || fb->width <= 0 || fb->height <= 0) {
        errno = EINVAL;
        return -1;
    }

    count = (size_t)fb->width * (size_t)fb->height;
    if (count == renderer->depth_count && renderer->depth) {
        return 0;
    }

    depth = realloc(renderer->depth, count * sizeof(*depth));
    if (!depth) {
        return -1;
    }
    renderer->depth = depth;
    renderer->depth_count = count;
    return 0;
}

static void clear_software_frame(struct software_renderer *renderer,
                                 const struct groad_framebuffer *fb,
                                 uint32_t clear_color)
{
    for (int y = 0; y < fb->height; ++y) {
        uint32_t *row =
            (uint32_t *)((uint8_t *)fb->pixels + (size_t)y * fb->stride);

        for (int x = 0; x < fb->width; ++x) {
            row[x] = clear_color;
        }
    }

    for (size_t i = 0; i < renderer->depth_count; ++i) {
        renderer->depth[i] = FLT_MAX;
    }
}

static float edgef(float ax, float ay, float bx, float by,
                   float px, float py)
{
    return (px - ax) * (by - ay) - (py - ay) * (bx - ax);
}

static void raster_software_triangle(struct software_renderer *renderer,
                                     const struct groad_framebuffer *fb,
                                     const groad_triangle *tri)
{
    float ax = (float)tri->x0;
    float ay = (float)tri->y0;
    float az = (float)tri->z0;
    float bx = (float)tri->x1;
    float by = (float)tri->y1;
    float bz = (float)tri->z1;
    float cx = (float)tri->x2;
    float cy = (float)tri->y2;
    float cz = (float)tri->z2;
    float min_x = fminf(ax, fminf(bx, cx));
    float max_x = fmaxf(ax, fmaxf(bx, cx));
    float min_y = fminf(ay, fminf(by, cy));
    float max_y = fmaxf(ay, fmaxf(by, cy));
    int x0 = clamp_int((int)floorf(min_x), 0, fb->width - 1);
    int x1 = clamp_int((int)ceilf(max_x), 0, fb->width - 1);
    int y0 = clamp_int((int)floorf(min_y), 0, fb->height - 1);
    int y1 = clamp_int((int)ceilf(max_y), 0, fb->height - 1);
    float area = edgef(ax, ay, bx, by, cx, cy);

    if (fabsf(area) < 0.00001f) {
        return;
    }

    for (int y = y0; y <= y1; ++y) {
        uint32_t *row =
            (uint32_t *)((uint8_t *)fb->pixels + (size_t)y * fb->stride);

        for (int x = x0; x <= x1; ++x) {
            float px = (float)x + 0.5f;
            float py = (float)y + 0.5f;
            float e0 = edgef(bx, by, cx, cy, px, py);
            float e1 = edgef(cx, cy, ax, ay, px, py);
            float e2 = edgef(ax, ay, bx, by, px, py);
            bool inside = area >= 0.0f
                              ? (e0 >= 0.0f && e1 >= 0.0f && e2 >= 0.0f)
                              : (e0 <= 0.0f && e1 <= 0.0f && e2 <= 0.0f);

            if (inside) {
                float w0 = e0 / area;
                float w1 = e1 / area;
                float w2 = e2 / area;
                float depth = w0 * az + w1 * bz + w2 * cz;
                size_t offset = (size_t)y * (size_t)fb->width + (size_t)x;

                if (depth < renderer->depth[offset]) {
                    renderer->depth[offset] = depth;
                    row[x] = tri->color;
                }
            }
        }
    }
}

static int draw_software_scene(struct software_renderer *renderer,
                               const struct groad_framebuffer *fb,
                               const groad_scene *scene)
{
    if (software_renderer_prepare(renderer, fb) != 0) {
        return -1;
    }

    clear_software_frame(renderer, fb, scene->clear_color);
    for (uint32_t i = 0; i < scene->triangle_count; ++i) {
        raster_software_triangle(renderer, fb, &scene->triangles[i]);
    }
    return 0;
}

static void free_model(struct model_mesh *mesh)
{
    if (!mesh) {
        return;
    }
    free(mesh->vertices);
    free(mesh->triangles);
    memset(mesh, 0, sizeof(*mesh));
}

static int grow_triangles(struct model_mesh *mesh, uint32_t *capacity)
{
    struct model_triangle *new_tris;
    uint32_t new_capacity = *capacity ? *capacity * 2u : 1024u;

    if (new_capacity < *capacity) {
        errno = EOVERFLOW;
        return -1;
    }
    new_tris = realloc(mesh->triangles,
                       (size_t)new_capacity * sizeof(*new_tris));
    if (!new_tris) {
        return -1;
    }
    mesh->triangles = new_tris;
    *capacity = new_capacity;
    return 0;
}

static int add_triangle(struct model_mesh *mesh, uint32_t *capacity,
                        uint32_t i0, uint32_t i1, uint32_t i2)
{
    if (mesh->triangle_count >= *capacity &&
        grow_triangles(mesh, capacity) != 0) {
        return -1;
    }
    mesh->triangles[mesh->triangle_count].i0 = i0;
    mesh->triangles[mesh->triangle_count].i1 = i1;
    mesh->triangles[mesh->triangle_count].i2 = i2;
    ++mesh->triangle_count;
    return 0;
}

static int parse_face_line(struct model_mesh *mesh, uint32_t *capacity,
                           const char *line)
{
    char *end = NULL;
    const char *p = line;
    unsigned long count;
    uint32_t first = 0;
    uint32_t previous = 0;

    errno = 0;
    count = strtoul(p, &end, 10);
    if (errno || end == p || count < 3) {
        return 0;
    }
    p = end;

    for (unsigned long i = 0; i < count; ++i) {
        unsigned long value;

        errno = 0;
        value = strtoul(p, &end, 10);
        if (errno || end == p || value >= mesh->vertex_count ||
            value > UINT16_MAX) {
            errno = EINVAL;
            return -1;
        }
        p = end;

        if (i == 0) {
            first = (uint32_t)value;
        } else if (i == 1) {
            previous = (uint32_t)value;
        } else {
            uint32_t current = (uint32_t)value;

            if (add_triangle(mesh, capacity, first, previous, current) != 0) {
                return -1;
            }
            previous = current;
        }
    }
    return 0;
}

static int load_ascii_ply(const char *path, struct model_mesh *mesh)
{
    FILE *fp;
    char line[1024];
    uint32_t vertex_count = 0;
    uint32_t face_count = 0;
    uint32_t tri_capacity = 0;
    bool have_ascii = false;
    bool have_header_end = false;
    float min_x = 0.0f;
    float min_y = 0.0f;
    float min_z = 0.0f;
    float max_x = 0.0f;
    float max_y = 0.0f;
    float max_z = 0.0f;

    memset(mesh, 0, sizeof(*mesh));
    fp = fopen(path, "r");
    if (!fp) {
        return -1;
    }

    while (fgets(line, sizeof(line), fp)) {
        if (strncmp(line, "format ascii 1.0", 16) == 0) {
            have_ascii = true;
        } else if (sscanf(line, "element vertex %u", &vertex_count) == 1) {
            continue;
        } else if (sscanf(line, "element face %u", &face_count) == 1) {
            continue;
        } else if (strncmp(line, "end_header", 10) == 0) {
            have_header_end = true;
            break;
        }
    }

    if (!have_ascii || !have_header_end || vertex_count == 0 ||
        face_count == 0 || vertex_count > UINT16_MAX) {
        fclose(fp);
        errno = EINVAL;
        return -1;
    }

    mesh->vertices = calloc(vertex_count, sizeof(*mesh->vertices));
    if (!mesh->vertices) {
        fclose(fp);
        return -1;
    }
    mesh->vertex_count = vertex_count;

    for (uint32_t i = 0; i < vertex_count; ++i) {
        struct model_vertex *v = &mesh->vertices[i];

        if (!fgets(line, sizeof(line), fp) ||
            sscanf(line, "%f %f %f", &v->x, &v->y, &v->z) != 3) {
            fclose(fp);
            free_model(mesh);
            errno = EINVAL;
            return -1;
        }
        if (i == 0) {
            min_x = max_x = v->x;
            min_y = max_y = v->y;
            min_z = max_z = v->z;
        } else {
            if (v->x < min_x) min_x = v->x;
            if (v->y < min_y) min_y = v->y;
            if (v->z < min_z) min_z = v->z;
            if (v->x > max_x) max_x = v->x;
            if (v->y > max_y) max_y = v->y;
            if (v->z > max_z) max_z = v->z;
        }
    }

    tri_capacity = face_count;
    mesh->triangles = malloc((size_t)tri_capacity * sizeof(*mesh->triangles));
    if (!mesh->triangles) {
        fclose(fp);
        free_model(mesh);
        return -1;
    }

    for (uint32_t i = 0; i < face_count; ++i) {
        if (!fgets(line, sizeof(line), fp) ||
            parse_face_line(mesh, &tri_capacity, line) != 0) {
            fclose(fp);
            free_model(mesh);
            return -1;
        }
    }
    fclose(fp);

    mesh->center_x = (min_x + max_x) * 0.5f;
    mesh->center_y = (min_y + max_y) * 0.5f;
    mesh->center_z = (min_z + max_z) * 0.5f;
    {
        float dx = max_x - min_x;
        float dy = max_y - min_y;
        float dz = max_z - min_z;
        float max_dim = fmaxf(dx, fmaxf(dy, dz));

        mesh->scale = max_dim > 0.000001f ? 2.0f / max_dim : 1.0f;
    }

    return 0;
}

static bool index_cache_contains(const uint32_t *tags,
                                 const bool *valid,
                                 unsigned cache_size,
                                 uint32_t index)
{
    for (unsigned i = 0; i < cache_size; ++i) {
        if (valid[i] && tags[i] == index) {
            return true;
        }
    }
    return false;
}

static void index_cache_touch(uint32_t *tags,
                              bool *valid,
                              unsigned cache_size,
                              unsigned *replace,
                              uint32_t index,
                              struct index_cache_stats *stats)
{
    if (index_cache_contains(tags, valid, cache_size, index)) {
        ++stats->hits;
        ++stats->refs;
        return;
    }

    tags[*replace] = index;
    valid[*replace] = true;
    *replace = (*replace + 1u) % cache_size;
    ++stats->misses;
    ++stats->refs;
}

static void index_cache_touch_triangle(uint32_t *tags,
                                       bool *valid,
                                       unsigned cache_size,
                                       unsigned *replace,
                                       const struct model_triangle *tri,
                                       struct index_cache_stats *stats)
{
    index_cache_touch(tags, valid, cache_size, replace, tri->i0, stats);
    index_cache_touch(tags, valid, cache_size, replace, tri->i1, stats);
    index_cache_touch(tags, valid, cache_size, replace, tri->i2, stats);
}

static struct index_cache_stats
model_index_cache_stats(const struct model_mesh *mesh, unsigned cache_size)
{
    struct index_cache_stats stats = {0};
    uint32_t tags[MODEL_INDEX_CACHE_SIZE] = {0};
    bool valid[MODEL_INDEX_CACHE_SIZE] = {false};
    unsigned replace = 0;

    if (!mesh || !mesh->triangles || cache_size > MODEL_INDEX_CACHE_SIZE) {
        return stats;
    }

    for (uint32_t i = 0; i < mesh->triangle_count; ++i) {
        index_cache_touch_triangle(tags, valid, cache_size, &replace,
                                   &mesh->triangles[i], &stats);
    }
    return stats;
}

static int triangle_cache_score(const struct model_triangle *tri,
                                const uint32_t *tags,
                                const bool *valid,
                                unsigned cache_size)
{
    int score = 0;

    if (index_cache_contains(tags, valid, cache_size, tri->i0)) {
        score += 1;
    }
    if (index_cache_contains(tags, valid, cache_size, tri->i1)) {
        score += 1;
    }
    if (index_cache_contains(tags, valid, cache_size, tri->i2)) {
        score += 1;
    }
    return score;
}

static void add_vertex_triangle_candidates(uint32_t vertex,
                                           const uint32_t *offsets,
                                           const uint32_t *adjacency,
                                           const bool *used,
                                           uint32_t *seen,
                                           uint32_t seen_mark,
                                           uint32_t *candidates,
                                           uint32_t *candidate_count)
{
    for (uint32_t p = offsets[vertex]; p < offsets[vertex + 1u]; ++p) {
        uint32_t tri_index = adjacency[p];

        if (!used[tri_index] && seen[tri_index] != seen_mark) {
            seen[tri_index] = seen_mark;
            candidates[(*candidate_count)++] = tri_index;
        }
    }
}

static int optimize_model_triangle_order(struct model_mesh *mesh,
                                         unsigned cache_size,
                                         struct index_cache_stats *before,
                                         struct index_cache_stats *after)
{
    uint32_t *degree = NULL;
    uint32_t *offsets = NULL;
    uint32_t *cursor = NULL;
    uint32_t *adjacency = NULL;
    uint32_t *candidates = NULL;
    uint32_t *seen = NULL;
    struct model_triangle *ordered = NULL;
    bool *used = NULL;
    uint32_t tags[MODEL_INDEX_CACHE_SIZE] = {0};
    bool valid[MODEL_INDEX_CACHE_SIZE] = {false};
    unsigned replace = 0;
    uint32_t total_refs;
    uint32_t emitted = 0;
    uint32_t next_unused = 0;
    uint32_t seen_mark = 1;
    int rc = -1;

    if (!mesh || !mesh->triangles || cache_size == 0 ||
        cache_size > MODEL_INDEX_CACHE_SIZE) {
        errno = EINVAL;
        return -1;
    }
    if (mesh->triangle_count == 0) {
        return 0;
    }

    if (before) {
        *before = model_index_cache_stats(mesh, cache_size);
    }

    if (mesh->triangle_count > UINT32_MAX / 3u) {
        errno = EOVERFLOW;
        return -1;
    }
    total_refs = mesh->triangle_count * 3u;

    degree = calloc(mesh->vertex_count, sizeof(*degree));
    offsets = calloc((size_t)mesh->vertex_count + 1u, sizeof(*offsets));
    cursor = calloc(mesh->vertex_count, sizeof(*cursor));
    adjacency = malloc((size_t)total_refs * sizeof(*adjacency));
    candidates = malloc((size_t)mesh->triangle_count * sizeof(*candidates));
    seen = calloc(mesh->triangle_count, sizeof(*seen));
    ordered = malloc((size_t)mesh->triangle_count * sizeof(*ordered));
    used = calloc(mesh->triangle_count, sizeof(*used));
    if (!degree || !offsets || !cursor || !adjacency || !candidates ||
        !seen || !ordered || !used) {
        errno = ENOMEM;
        goto out;
    }

    for (uint32_t i = 0; i < mesh->triangle_count; ++i) {
        const struct model_triangle *tri = &mesh->triangles[i];

        ++degree[tri->i0];
        ++degree[tri->i1];
        ++degree[tri->i2];
    }
    for (uint32_t i = 0; i < mesh->vertex_count; ++i) {
        offsets[i + 1u] = offsets[i] + degree[i];
        cursor[i] = offsets[i];
    }
    for (uint32_t i = 0; i < mesh->triangle_count; ++i) {
        const struct model_triangle *tri = &mesh->triangles[i];

        adjacency[cursor[tri->i0]++] = i;
        adjacency[cursor[tri->i1]++] = i;
        adjacency[cursor[tri->i2]++] = i;
    }

    while (emitted < mesh->triangle_count) {
        uint32_t candidate_count = 0;
        uint32_t best = UINT32_MAX;
        int best_score = -1;
        struct index_cache_stats ignored = {0};

        if (seen_mark == UINT32_MAX) {
            memset(seen, 0, (size_t)mesh->triangle_count * sizeof(*seen));
            seen_mark = 1;
        } else {
            ++seen_mark;
        }

        for (unsigned i = 0; i < cache_size; ++i) {
            if (valid[i] && tags[i] < mesh->vertex_count) {
                add_vertex_triangle_candidates(tags[i], offsets, adjacency,
                                               used, seen, seen_mark,
                                               candidates, &candidate_count);
            }
        }

        for (uint32_t i = 0; i < candidate_count; ++i) {
            uint32_t tri_index = candidates[i];
            int score = triangle_cache_score(&mesh->triangles[tri_index],
                                             tags, valid, cache_size);

            if (score > best_score ||
                (score == best_score && tri_index < best)) {
                best = tri_index;
                best_score = score;
            }
        }

        if (best == UINT32_MAX) {
            while (next_unused < mesh->triangle_count && used[next_unused]) {
                ++next_unused;
            }
            if (next_unused >= mesh->triangle_count) {
                break;
            }
            best = next_unused;
        }

        ordered[emitted++] = mesh->triangles[best];
        used[best] = true;
        index_cache_touch_triangle(tags, valid, cache_size, &replace,
                                   &mesh->triangles[best], &ignored);
    }

    if (emitted != mesh->triangle_count) {
        errno = EINVAL;
        goto out;
    }

    memcpy(mesh->triangles, ordered,
           (size_t)mesh->triangle_count * sizeof(*mesh->triangles));

    if (after) {
        *after = model_index_cache_stats(mesh, cache_size);
    }
    rc = 0;

out:
    free(degree);
    free(offsets);
    free(cursor);
    free(adjacency);
    free(candidates);
    free(seen);
    free(ordered);
    free(used);
    return rc;
}

static double index_cache_hit_rate(const struct index_cache_stats *stats)
{
    if (!stats || stats->refs == 0) {
        return 0.0;
    }
    return 100.0 * (double)stats->hits / (double)stats->refs;
}

static struct projected_vertex project_model_vertex(const struct model_mesh *mesh,
                                                    const struct model_vertex *v,
                                                    int width, int height,
                                                    float angle_degrees)
{
    struct projected_vertex out = {0};
    float aspect = (float)width / (float)height;
    float f = 1.0f / tanf((48.0f * MYGPU_PI / 180.0f) * 0.5f);
    float yaw = angle_degrees * MYGPU_PI / 180.0f;
    float pitch = -18.0f * MYGPU_PI / 180.0f;
    float cy = cosf(yaw);
    float sy = sinf(yaw);
    float cp = cosf(pitch);
    float sp = sinf(pitch);
    float x = (v->x - mesh->center_x) * mesh->scale;
    float y = (v->y - mesh->center_y) * mesh->scale;
    float z = (v->z - mesh->center_z) * mesh->scale;
    float rx = x * cy + z * sy;
    float rz = -x * sy + z * cy;
    float ry = y * cp - rz * sp;
    float rz2 = y * sp + rz * cp;
    float view_z = rz2 - 4.0f;
    float near_z = 0.1f;
    float far_z = 100.0f;
    float a;
    float b;
    float ndc_x;
    float ndc_y;
    float ndc_z;

    if (view_z > -near_z) {
        return out;
    }

    ndc_x = (rx * f / aspect) / -view_z;
    ndc_y = (ry * f) / -view_z;
    a = (far_z + near_z) / (near_z - far_z);
    b = (2.0f * far_z * near_z) / (near_z - far_z);
    ndc_z = (a * view_z + b) / -view_z;

    if (ndc_x < -2.0f || ndc_x > 2.0f ||
        ndc_y < -2.0f || ndc_y > 2.0f ||
        ndc_z < -2.0f || ndc_z > 2.0f) {
        return out;
    }

    out.sx = (ndc_x * 0.5f + 0.5f) * (float)width;
    out.sy = (0.5f - ndc_y * 0.5f) * (float)height;
    out.depth = ndc_z;
    out.valid = true;
    return out;
}

static uint32_t triangle_color(const struct model_mesh *mesh,
                               const struct model_triangle *tri,
                               uint32_t index)
{
    const struct model_vertex *a = &mesh->vertices[tri->i0];
    const struct model_vertex *b = &mesh->vertices[tri->i1];
    const struct model_vertex *c = &mesh->vertices[tri->i2];
    float ux = b->x - a->x;
    float uy = b->y - a->y;
    float uz = b->z - a->z;
    float vx = c->x - a->x;
    float vy = c->y - a->y;
    float vz = c->z - a->z;
    float nx = uy * vz - uz * vy;
    float ny = uz * vx - ux * vz;
    float nz = ux * vy - uy * vx;
    float len = sqrtf(nx * nx + ny * ny + nz * nz);
    float shade;
    uint8_t r;
    uint8_t g;
    uint8_t bch;

    if (len > 0.000001f) {
        nx /= len;
        ny /= len;
        nz /= len;
    }
    shade = fabsf(nx * 0.35f + ny * 0.70f + nz * 0.20f);
    shade = 0.35f + 0.55f * shade;
    r = (uint8_t)clamp_int((int)(shade * (96 + (index * 37u) % 120u)), 0, 255);
    g = (uint8_t)clamp_int((int)(shade * (128 + (index * 17u) % 96u)), 0, 255);
    bch = (uint8_t)clamp_int((int)(shade * (150 + (index * 29u) % 80u)), 0, 255);
    return 0xff000000u | ((uint32_t)r << 16) | ((uint32_t)g << 8) |
           (uint32_t)bch;
}

static int build_model_scene(const struct model_mesh *mesh,
                             groad_scene *scene,
                             int width, int height,
                             float angle_degrees,
                             unsigned max_triangles)
{
    struct projected_vertex *projected;
    uint32_t out_triangles = 0;
    uint32_t triangle_limit = mesh->triangle_count;

    if (max_triangles != 0 && max_triangles < triangle_limit) {
        triangle_limit = max_triangles;
    }

    projected = calloc(mesh->vertex_count, sizeof(*projected));
    if (!projected) {
        return -1;
    }

    groad_scene_reset(scene);
    if (groad_scene_reserve(scene, mesh->vertex_count, triangle_limit) != 0) {
        free(projected);
        return -1;
    }

    scene->clear_color = 0xff111418u;
    scene->indexed_draw = true;
    scene->vertex_count = mesh->vertex_count;

    for (uint32_t i = 0; i < mesh->vertex_count; ++i) {
        projected[i] = project_model_vertex(mesh, &mesh->vertices[i],
                                            width, height, angle_degrees);
        scene->vertices[i].x = screen_coord(projected[i].sx);
        scene->vertices[i].y = screen_coord(projected[i].sy);
        scene->vertices[i].z = depth_coord(projected[i].depth);
        scene->vertices[i].u = 0;
        scene->vertices[i].v = 0;
    }

    for (uint32_t i = 0; i < mesh->triangle_count; ++i) {
        const struct model_triangle *tri = &mesh->triangles[i];
        const struct projected_vertex *a = &projected[tri->i0];
        const struct projected_vertex *b = &projected[tri->i1];
        const struct projected_vertex *c = &projected[tri->i2];
        groad_primitive_ref *prim;
        groad_triangle *hw_tri;

        if (max_triangles != 0 && out_triangles >= max_triangles) {
            break;
        }
        if (!a->valid || !b->valid || !c->valid) {
            continue;
        }

        prim = &scene->primitives[out_triangles];
        hw_tri = &scene->triangles[out_triangles];
        prim->i0 = (uint16_t)tri->i0;
        prim->i1 = (uint16_t)tri->i1;
        prim->i2 = (uint16_t)tri->i2;
        prim->pipeline_state_low =
            (uint16_t)MYGPU_PIPELINE_STATE_DEFAULT;
        prim->color = triangle_color(mesh, tri, i);
        prim->flags = MYGPU_PIPELINE_STATE_DEFAULT & 0xffff0000u;

        hw_tri->x0 = scene->vertices[tri->i0].x;
        hw_tri->y0 = scene->vertices[tri->i0].y;
        hw_tri->z0 = scene->vertices[tri->i0].z;
        hw_tri->x1 = scene->vertices[tri->i1].x;
        hw_tri->y1 = scene->vertices[tri->i1].y;
        hw_tri->z1 = scene->vertices[tri->i1].z;
        hw_tri->x2 = scene->vertices[tri->i2].x;
        hw_tri->y2 = scene->vertices[tri->i2].y;
        hw_tri->z2 = scene->vertices[tri->i2].z;
        hw_tri->color = prim->color;
        ++out_triangles;
    }

    scene->triangle_count = out_triangles;
    free(projected);
    return out_triangles ? 0 : -1;
}

static void fill_framebuffer(const struct groad_framebuffer *fb,
                             uint32_t color)
{
    for (int y = 0; y < fb->height; ++y) {
        uint32_t *row =
            (uint32_t *)((uint8_t *)fb->pixels + (size_t)y * fb->stride);

        for (int x = 0; x < fb->width; ++x) {
            row[x] = color;
        }
    }
}

static int submit_initial_frame(struct groad_window *window)
{
    struct groad_framebuffer fb = {0};

    if (groad_window_begin_frame(window, &fb) != 0) {
        return -1;
    }
    fill_framebuffer(&fb, 0xff111418u);
    groad_window_swap_buffers(window);
    if (groad_window_poll_events(window) < 0) {
        return -1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    struct options opts = {0};
    struct model_mesh mesh = {0};
    struct index_cache_stats index_cache_before = {0};
    struct index_cache_stats index_cache_after = {0};
    struct groad_window_config window_cfg = {0};
    struct groad_window *window = NULL;
    struct groad_context *ctx = NULL;
    groad_scene scene;
    struct software_renderer software = {0};
    unsigned frame_count = 0;
    int rc = 0;

    if (parse_options(argc, argv, &opts) != 0) {
        usage(argv[0]);
        return 2;
    }
    char asset_path[PATH_MAX];
    opts.model_path = groad_demo_asset(opts.model_path, DEFAULT_MODEL_PATH, asset_path);
    if (load_ascii_ply(opts.model_path, &mesh) != 0) {
        perror(opts.model_path);
        return 1;
    }
    if (optimize_model_triangle_order(&mesh, MODEL_INDEX_CACHE_SIZE,
                                      &index_cache_before,
                                      &index_cache_after) != 0) {
        perror("model index cache optimization");
        free_model(&mesh);
        return 1;
    }

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    groad_scene_init(&scene);

    window_cfg.title = APP_TITLE;
    window_cfg.app_id = APP_ID;
    window_cfg.drm_dev = opts.drm_dev;
    window_cfg.width = opts.width;
    window_cfg.height = opts.height;
    if (groad_window_create(&window, &window_cfg) != 0) {
        rc = 1;
        goto out;
    }
    if (submit_initial_frame(window) != 0) {
        rc = 1;
        goto out;
    }

    ctx = groad_create_context(opts.width, opts.height);
    if (!ctx) {
        perror("groad_create_context");
        rc = 1;
        goto out;
    }
    if (groad_context_use_software(ctx, "model-software",
                                   opts.benchmark_mode) != 0) {
        perror("groad_context_use_software");
        rc = 1;
        goto out;
    }
    if (groad_context_should_log_info(ctx)) {
        printf("Loaded model: %s vertices=%u triangles=%u scale=%.5f "
               "index_cache%u=%.2f%%->%.2f%%\n",
               opts.model_path, mesh.vertex_count, mesh.triangle_count,
               mesh.scale, MODEL_INDEX_CACHE_SIZE,
               index_cache_hit_rate(&index_cache_before),
               index_cache_hit_rate(&index_cache_after));
        if (opts.max_triangles) {
            printf("Triangle cap for this run: %u\n", opts.max_triangles);
        }
        printf("Animating software model: model=%s FPS=%d\n",
               opts.model_path, opts.fps);
        printf("Close the window or press Ctrl-C to exit.\n");
        fflush(stdout);
    }

    while (!groad_window_should_close(window) && !interrupted) {
        struct groad_framebuffer fb = {0};
        float angle = (float)(frame_count % 720u) * 0.5f;

        if (groad_context_begin_window_frame(ctx, window, &fb) != 0) {
            rc = 1;
            goto out;
        }

        groad_context_begin_build(ctx);
        if (build_model_scene(&mesh, &scene, opts.width, opts.height,
                              angle, opts.max_triangles) != 0) {
            perror("build_model_scene");
            rc = 1;
            goto out;
        }
        groad_context_end_build(ctx);

        if (groad_context_should_log_info(ctx) && frame_count == 0) {
            printf("First model frame scene: uploaded vertices=%u visible triangles=%u source triangles=%u\n",
                   scene.vertex_count, scene.triangle_count,
                   mesh.triangle_count);
            fflush(stdout);
        }

        groad_context_begin_software_draw(ctx);
        if (draw_software_scene(&software, &fb, &scene) != 0) {
            perror("draw_software_scene");
            rc = 1;
            goto out;
        }
        groad_context_end_software_draw(ctx);

        if (groad_context_frame_ready(ctx, &fb) != 0) {
            perror("groad_context_frame_ready");
            rc = 1;
            goto out;
        }

        groad_context_submit_frame(ctx, window);

        if (groad_context_poll_events(ctx, window, frame_count + 1) < 0) {
            rc = 1;
            goto out;
        }
        ++frame_count;
        groad_context_finish_frame(ctx, frame_count);

        if (groad_context_should_stop(ctx)) {
            break;
        }
        if (opts.frame_limit && frame_count >= opts.frame_limit) {
            break;
        }
        if (!opts.no_frame_sleep) {
            groad_sleep_for_frame(opts.fps, &interrupted);
        }
    }

out:
    groad_context_finish(ctx, frame_count);
    groad_destroy_context(ctx);
    groad_scene_destroy(&scene);
    software_renderer_destroy(&software);
    groad_window_destroy(window);
    free_model(&mesh);
    return rc;
}
