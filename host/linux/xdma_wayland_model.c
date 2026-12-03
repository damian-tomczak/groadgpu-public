#define _GNU_SOURCE

#include "groad_umd.h"
#include "groad_demo_asset.h"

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

#define APP_TITLE "KU5P XDMA FPGA Model"
#define APP_ID "ku5p-xdma-model"
#define MODEL_GETOPT_SHORT "m:W:H:h"

#define DEFAULT_MODEL_PATH "assets/models/stanford_bunny_res3.ply"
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
            argv0, DEFAULT_MODEL_PATH, MYGPU_DEFAULT_FPS, MYGPU_DEFAULT_WIDTH,
            MYGPU_DEFAULT_HEIGHT);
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

static bool model_vertex_visible(const struct model_mesh *mesh,
                                 const struct model_vertex *v,
                                 int width, int height, float angle_degrees)
{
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
        return false;
    }

    ndc_x = (rx * f / aspect) / -view_z;
    ndc_y = (ry * f) / -view_z;
    a = (far_z + near_z) / (near_z - far_z);
    b = (2.0f * far_z * near_z) / (near_z - far_z);
    ndc_z = (a * view_z + b) / -view_z;

    return ndc_x >= -2.0f && ndc_x <= 2.0f &&
           ndc_y >= -2.0f && ndc_y <= 2.0f &&
           ndc_z >= -2.0f && ndc_z <= 2.0f;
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

static int capture_model_scene(struct groad_context *ctx,
                               const struct model_mesh *mesh,
                               int width, int height, float angle_degrees,
                               unsigned max_triangles, uint32_t *submitted)
{
    bool *visible = NULL;
    uint32_t count = 0;

    /* Preserve --max-triangles' selection of the first visible faces. */
    if (max_triangles) {
        visible = malloc((size_t)mesh->vertex_count * sizeof(*visible));
        if (!visible) {
            return -1;
        }
        for (uint32_t i = 0; i < mesh->vertex_count; ++i) {
            visible[i] = model_vertex_visible(mesh, &mesh->vertices[i],
                                               width, height, angle_degrees);
        }
    }
    if (groad_context_begin_scene(ctx) != 0) {
        free(visible);
        return -1;
    }

    groadViewport(ctx, 0, 0, width, height);
    groadClearColor(ctx, 0x11, 0x14, 0x18);
    groadClear(ctx);
    groadMatrixMode(ctx, GROAD_PROJECTION);
    groadLoadIdentity(ctx);
    groadPerspective(ctx, 48.0f, (float)width / (float)height, 0.1f, 100.0f);
    groadMatrixMode(ctx, GROAD_MODELVIEW);
    groadLoadIdentity(ctx);
    groadTranslatef(ctx, 0.0f, 0.0f, -4.0f);
    groadRotatef(ctx, -18.0f, 1.0f, 0.0f, 0.0f);
    groadRotatef(ctx, angle_degrees, 0.0f, 1.0f, 0.0f);

    groadBegin(ctx, GROAD_TRIANGLES);
    for (uint32_t i = 0; i < mesh->triangle_count; ++i) {
        const struct model_triangle *tri = &mesh->triangles[i];
        const uint32_t indices[] = {tri->i0, tri->i1, tri->i2};

        if (visible && (!visible[tri->i0] || !visible[tri->i1] ||
                        !visible[tri->i2])) {
            continue;
        }
        uint32_t color = triangle_color(mesh, tri, i);
        groadColor4ub(ctx, (uint8_t)(color >> 16), (uint8_t)(color >> 8),
                      (uint8_t)color, 255);
        for (unsigned j = 0; j < 3; ++j) {
            const struct model_vertex *v = &mesh->vertices[indices[j]];
            groadVertex3f(ctx, (v->x - mesh->center_x) * mesh->scale,
                          (v->y - mesh->center_y) * mesh->scale,
                          (v->z - mesh->center_z) * mesh->scale);
        }
        ++count;
        if (count == max_triangles) {
            break;
        }
    }
    groadEnd(ctx);
    free(visible);
    *submitted = count;
    return groad_context_end_scene(ctx);
}

static void hold_window_until_close(struct groad_window *window)
{
    while (!groad_window_should_close(window) && !interrupted) {
        if (groad_window_wait_events(window) < 0) {
            break;
        }
    }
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

    window_cfg.title = APP_TITLE;
    window_cfg.app_id = APP_ID;
    window_cfg.drm_dev = opts.drm_dev;
    window_cfg.width = opts.width;
    window_cfg.height = opts.height;
    if (groad_window_create(&window, &window_cfg) != 0) {
        rc = 1;
        goto out;
    }

    ctx = groad_create_context(opts.width, opts.height);
    if (!ctx) {
        perror("groad_create_context");
        rc = 1;
        goto out;
    }
    if (groad_context_use_fpga(ctx, "model-fpga",
                               opts.benchmark_mode) != 0) {
        perror("groad_context_use_fpga");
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
        printf("Animating FPGA model through GROAD UMD\n");
        printf("Close the window or press Ctrl-C to exit.\n");
        fflush(stdout);
    }

    while (!groad_window_should_close(window) && !interrupted) {
        struct groad_framebuffer fb = {0};
        float angle = (float)(frame_count % 720u) * 0.5f;

        if (groad_context_begin_window_frame(ctx, window, &fb) != 0) {
            perror("groad_context_begin_window_frame");
            rc = 1;
            goto out;
        }

        uint32_t submitted;
        groad_context_begin_build(ctx);
        if (capture_model_scene(ctx, &mesh, opts.width, opts.height,
                                angle, opts.max_triangles, &submitted) != 0) {
            perror("capture_model_scene");
            rc = 1;
            goto out;
        }
        groad_context_end_build(ctx);

        if (groad_context_should_log_info(ctx) && frame_count == 0) {
            printf("First model frame scene: model vertices=%u submitted triangles=%u source triangles=%u\n",
                   mesh.vertex_count, submitted, mesh.triangle_count);
            fflush(stdout);
        }
        if (groad_context_present_captured_scene(ctx, window, &fb) != 0) {
            perror("FPGA model queue/present");
            if (!opts.benchmark_mode && !opts.frame_limit) {
                fprintf(stderr,
                        "Keeping the window open after FPGA render failure; close it or press Ctrl-C.\n");
                hold_window_until_close(window);
            }
            rc = 1;
            goto out;
        }

        if (groad_context_poll_events(ctx, window, frame_count + 1) < 0) {
            rc = 1;
            goto out;
        }
        ++frame_count;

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

    if (groad_context_flush(ctx) != 0) {
        fprintf(stderr, "FPGA model pipeline flush failed.\n");
        rc = 1;
    }

out:
    groad_context_finish(ctx, frame_count);
    groad_destroy_context(ctx);
    groad_window_destroy(window);
    free_model(&mesh);
    return rc;
}
