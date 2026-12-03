#define _POSIX_C_SOURCE 200809L

/* A preserved two-draw trace plus independently rendered software expectations.
 * The expected images use immediate rendering, never scene replay. Coordinates,
 * matrices, colors and depth ranges are exactly representable in the trace ABI.
 */
#include "groad_trace.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

enum { WIDTH = 32, HEIGHT = 24, PITCH = WIDTH + 3, PIXELS = WIDTH * HEIGHT };

static void draw_world(struct mygpu_pipeline *pipeline)
{
    mygpu_enable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_depth_mask(pipeline, true);
    mygpu_depth_range(pipeline, 0.125, 0.875);
    mygpu_color4ub(pipeline, 224, 48, 16, 255);
    mygpu_begin(pipeline, MYGPU_TRIANGLES);
    mygpu_vertex3f(pipeline, -0.75f, -0.75f, 0.0f);
    mygpu_vertex3f(pipeline, 0.75f, -0.75f, 0.0f);
    mygpu_vertex3f(pipeline, 0.0f, 0.75f, 0.0f);
    mygpu_end(pipeline);
}

static void draw_hud(struct mygpu_pipeline *pipeline)
{
    /* Behind the world geometry, but visible because depth testing is disabled.
     * Leaving the write mask enabled also exercises GL's no-depth-write rule. */
    mygpu_disable(pipeline, MYGPU_DEPTH_TEST);
    mygpu_depth_range(pipeline, 0.75, 1.0);
    mygpu_color4ub(pipeline, 24, 208, 80, 255);
    mygpu_begin(pipeline, MYGPU_QUADS);
    mygpu_vertex3f(pipeline, -0.5f, -0.25f, 0.5f);
    mygpu_vertex3f(pipeline, 0.5f, -0.25f, 0.5f);
    mygpu_vertex3f(pipeline, 0.5f, 0.25f, 0.5f);
    mygpu_vertex3f(pipeline, -0.5f, 0.25f, 0.5f);
    mygpu_end(pipeline);
}

static char *output_path(const char *directory, const char *name)
{
    size_t a = strlen(directory), b = strlen(name);
    if (a > SIZE_MAX - b - 2) { errno = EOVERFLOW; return NULL; }
    char *path = malloc(a + b + 2);
    if (!path) return NULL;
    memcpy(path, directory, a);
    path[a] = '/';
    memcpy(path + a + 1, name, b + 1);
    return path;
}

static int save_words(const char *directory, const char *name,
                      const void *pixels, size_t stride)
{
    char *path = output_path(directory, name);
    if (!path) return -1;
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    free(path);
    if (fd < 0) return -1;
    FILE *file = fdopen(fd, "wb");
    if (!file) {
        int error = errno;
        close(fd);
        errno = error;
        return -1;
    }
    int error = 0;
    for (size_t y = 0; y < HEIGHT && !error; ++y) {
        for (size_t x = 0; x < WIDTH; ++x) {
            uint32_t word;
            memcpy(&word, (const uint8_t *)pixels + (y * stride + x) * 4, 4);
            const uint8_t little[4] = {
                (uint8_t)word, (uint8_t)(word >> 8),
                (uint8_t)(word >> 16), (uint8_t)(word >> 24),
            };
            if (fwrite(little, sizeof(little), 1, file) != 1) {
                error = errno ? errno : EIO;
                break;
            }
        }
    }
    if (fclose(file) != 0 && !error) error = errno ? errno : EIO;
    if (error) { errno = error; return -1; }
    return 0;
}

int main(int argc, char **argv)
{
    uint32_t color[HEIGHT][PITCH], prefix_color[HEIGHT][PITCH];
    int32_t prefix_depth[PIXELS], full_depth[PIXELS];
    struct mygpu_framebuffer framebuffer = {
        .pixels = color, .stride = PITCH * sizeof(uint32_t),
        .width = WIDTH, .height = HEIGHT,
    };
    struct mygpu_pipeline *capture = NULL, *direct = NULL;
    struct mygpu_hw_scene scene;
    char *trace_path = NULL;
    int result = 1;
    mygpu_hw_scene_init(&scene);
    if (argc != 2 && (argc != 3 || strcmp(argv[2], "--many-draws") != 0)) {
        fprintf(stderr, "Usage: %s NEW_OUTPUT_DIRECTORY [--many-draws]\n", argv[0]);
        return 2;
    }
    if (mkdir(argv[1], 0700) != 0) {
        perror("fixture: create new output directory");
        return 1;
    }
    capture = mygpu_pipeline_create(WIDTH, HEIGHT);
    direct = mygpu_pipeline_create(WIDTH, HEIGHT);
    if (!capture || !direct) goto failure;
    mygpu_clear_color(capture, 16, 32, 48);
    if (mygpu_pipeline_begin_scene_capture(capture, &scene) != 0) goto failure;
    draw_world(capture);
    draw_hud(capture);
    if (mygpu_pipeline_end_scene_capture(capture) != 0) goto failure;
    if (scene.draw_count != 2 || scene.vertex_count != 7 || scene.triangle_count != 3) {
        errno = EDOM;
        goto failure;
    }
    trace_path = output_path(argv[1], "scene.gtrace");
    if (!trace_path) goto failure;
    /* Reserve our own name before the trace writer's atomic replacement. */
    int reserve = open(trace_path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (reserve < 0) goto failure;
    if (close(reserve) != 0 || groad_trace_save(trace_path, WIDTH, HEIGHT, &scene) != 0) goto failure;

    memset(color, 0xa5, sizeof(color));
    mygpu_pipeline_bind_framebuffer(direct, &framebuffer);
    mygpu_clear_color(direct, 16, 32, 48);
    mygpu_clear(direct);
    draw_world(direct);
    memcpy(prefix_color, color, sizeof(color));
    if (mygpu_pipeline_copy_depth_q24(direct, prefix_depth, PIXELS, WIDTH) != 0) goto failure;
    draw_hud(direct);
    if (mygpu_pipeline_copy_depth_q24(direct, full_depth, PIXELS, WIDTH) != 0) goto failure;

    size_t changed = 0, clear = 0, covered = 0;
    for (size_t y = 0; y < HEIGHT; ++y) {
        for (size_t x = 0; x < PITCH; ++x) {
            if (x >= WIDTH) {
                if (color[y][x] != UINT32_C(0xa5a5a5a5) ||
                    prefix_color[y][x] != UINT32_C(0xa5a5a5a5)) {
                    errno = EDOM;
                    goto failure;
                }
                continue;
            }
            changed += color[y][x] != prefix_color[y][x];
            clear += prefix_depth[y * WIDTH + x] == INT32_MAX;
            covered += prefix_depth[y * WIDTH + x] == INT32_C(8388608);
        }
    }
    if (!changed || !clear || !covered || clear + covered != PIXELS ||
        memcmp(prefix_depth, full_depth, sizeof(full_depth)) != 0) {
        errno = EDOM;
        goto failure;
    }
    if (save_words(argv[1], "full.xrgb8888", color, PITCH) != 0 ||
        save_words(argv[1], "prefix.xrgb8888", prefix_color, PITCH) != 0 ||
        save_words(argv[1], "full.depth.s32", full_depth, WIDTH) != 0 ||
        save_words(argv[1], "prefix.depth.s32", prefix_depth, WIDTH) != 0) goto failure;
    if (argc == 3) {
        /* Exercise a realistically large per-draw manifest cheaply: each draw
         * covers only a few pixels, but retains a distinct trace draw record. */
        mygpu_scalef(capture, 0.25f, 0.25f, 1.0f);
        if (mygpu_pipeline_begin_scene_capture(capture, &scene) != 0) goto failure;
        for (unsigned i = 0; i < 5000; ++i) draw_hud(capture);
        if (mygpu_pipeline_end_scene_capture(capture) != 0 || scene.draw_count != 5000) goto failure;
        free(trace_path);
        trace_path = output_path(argv[1], "many.gtrace");
        if (!trace_path) goto failure;
        reserve = open(trace_path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (reserve < 0) goto failure;
        if (close(reserve) != 0 || groad_trace_save(trace_path, WIDTH, HEIGHT, &scene) != 0) goto failure;
    }
    printf("Fixture %dx%d: 2 draws, prefix 1; %zu HUD color changes, %zu world depth samples, %zu clear samples\n",
           WIDTH, HEIGHT, changed, covered, clear);
    result = 0;
    goto cleanup;
failure:
    perror("fixture: generate trace and independent software expectations");
cleanup:
    free(trace_path);
    mygpu_pipeline_destroy(capture);
    mygpu_pipeline_destroy(direct);
    mygpu_hw_scene_destroy(&scene);
    return result;
}
