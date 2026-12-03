#define _POSIX_C_SOURCE 200809L

#include "groad_trace.h"
#include "mygpu_cmd.h"
#include "mygpu_geometry_trace.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define TEST_WIDTH 64
#define TEST_HEIGHT 64

static int build_test_scene(struct mygpu_hw_scene *scene)
{
    static const int32_t positions[3][3] = {
        {0, 32768, 0},
        {-32768, -32768, 0},
        {32768, -32768, 0},
    };
    static const int32_t texcoords[3][2] = {
        {16384, 0},
        {0, 32768},
        {32768, 32768},
    };
    static const uint32_t texture_pixels[4] = {
        0xffff0000u, 0xff00ff00u,
        0xff0000ffu, 0xffffffffu,
    };
    static const uint8_t texture_indices[4] = {0, 1, 2, 3};
    static const uint32_t texture_palette[256] = {
        [0] = 0xffff0000u,
        [1] = 0xff00ff00u,
        [2] = 0xff0000ffu,
        [3] = 0xffffffffu,
    };
    struct mygpu_hw_draw *draw;

    mygpu_hw_scene_init(scene);
    if (mygpu_hw_scene_reserve_model(scene, 3, 1) != 0) {
        return -1;
    }
    scene->texture_resources =
        calloc(1, sizeof(*scene->texture_resources));
    if (!scene->texture_resources) {
        return -1;
    }
    scene->texture_resource_capacity = 1;
    scene->texture_resource_count = 1;
    scene->clear_color = 0xff102030u;
    scene->indexed_draw = true;
    scene->model_space = true;
    scene->texture_enabled = true;
    scene->texture_table_generation = 0x12345678u;
    scene->vertex_count = 3;
    scene->triangle_count = 1;
    scene->draw_count = 1;

    for (uint32_t i = 0; i < 3; ++i) {
        scene->model_vertices[i].x_q16_16 = positions[i][0];
        scene->model_vertices[i].y_q16_16 = positions[i][1];
        scene->model_vertices[i].z_q16_16 = positions[i][2];
        scene->model_vertices[i].u_q17_15 = texcoords[i][0];
        scene->model_vertices[i].v_q17_15 = texcoords[i][1];
        scene->model_vertices[i].color = 0xffffffffu;
        scene->model_vertices[i].flags = MYGPU_PRIMITIVE_FLAG_TEXTURE0;
    }

    draw = &scene->draws[0];
    memset(draw, 0, sizeof(*draw));
    draw->first_vertex = 0;
    draw->vertex_count = 3;
    draw->topology = MYGPU_DRAW_TRIANGLES;
    draw->pipeline_state = MYGPU_PIPELINE_STATE_DEFAULT;
    draw->mvp_q16_16[0] = 65536;
    draw->mvp_q16_16[5] = 65536;
    draw->mvp_q16_16[10] = 65536;
    draw->mvp_q16_16[15] = 65536;
    draw->viewport_width = TEST_WIDTH;
    draw->viewport_height = TEST_HEIGHT;
    draw->depth_range_far_q16_16 = 65536;

    scene->texture_resources[0].object_name = 7;
    scene->texture_resources[0].generation = 3;
    scene->texture_resources[0].format =
        MYGPU_TEXTURE_INDEX8_TILED_4X4;
    scene->texture_resources[0].palette_key = 0x2345u;
    scene->texture_resources[0].width = 2;
    scene->texture_resources[0].height = 2;
    scene->texture_resources[0].mip_level_count = 1;
    scene->texture_resources[0].min_filter = MYGPU_NEAREST;
    scene->texture_resources[0].mag_filter = MYGPU_NEAREST;
    scene->texture_resources[0].wrap_s = MYGPU_REPEAT;
    scene->texture_resources[0].wrap_t = MYGPU_REPEAT;
    scene->texture_resources[0].palette = texture_palette;
    scene->texture_resources[0].mip_pixels[0] = texture_pixels;
    scene->texture_resources[0].mip_indices[0] = texture_indices;
    return 0;
}

static int test_scaled_replay(const struct mygpu_hw_scene *source)
{
    enum { W = TEST_WIDTH, H = TEST_HEIGHT, PITCH = W + 5 };
    uint32_t expanded[H][PITCH], native[H / 2][W / 2];
    struct mygpu_hw_scene reference = *source;
    struct mygpu_hw_draw draw = source->draws[0];
    struct mygpu_hw_draw original = source->draws[0];
    struct mygpu_framebuffer full_fb = {
        .pixels = expanded, .width = W, .height = H,
        .stride = PITCH * sizeof(uint32_t),
    };
    struct mygpu_framebuffer low_fb = {
        .pixels = native, .width = W / 2, .height = H / 2,
        .stride = W / 2 * sizeof(uint32_t),
    };
    struct mygpu_pipeline *full = mygpu_pipeline_create(W, H);
    struct mygpu_pipeline *low = mygpu_pipeline_create(W / 2, H / 2);
    struct mygpu_geometry_trace_header header;
    char path[] = "/tmp/groad-scaled-trace-XXXXXX";
    FILE *file = NULL;
    int fd = mkstemp(path);
    int rc = -1;

    if (fd < 0) goto out;
    close(fd);
    if (!full || !low) goto out;
    memset(expanded, 0xa5, sizeof(expanded));
    draw.viewport_x /= 2;
    draw.viewport_y /= 2;
    draw.viewport_width /= 2;
    draw.viewport_height /= 2;
    reference.draws = &draw;
    mygpu_pipeline_bind_framebuffer(full, &full_fb);
    mygpu_pipeline_bind_framebuffer(low, &low_fb);
    if (mygpu_pipeline_begin_geometry_trace_scaled(full, path, 2) != 0 ||
        mygpu_pipeline_render_scene_scaled(full, source, 2) != 0 ||
        mygpu_pipeline_end_geometry_trace(full) != 0 ||
        mygpu_pipeline_render_scene(low, &reference) != 0) goto out;
    file = fopen(path, "rb");
    if (!file || fread(&header, sizeof(header), 1, file) != 1 ||
        header.version != MYGPU_GEOMETRY_TRACE_VERSION ||
        header.render_scale != 2 || header.width != W || header.height != H ||
        header.render_width != W / 2 || header.render_height != H / 2 ||
        header.triangle_count != 1) goto out;
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < PITCH; ++x) {
            uint32_t expected = x < W ? native[y / 2][x / 2] : 0xa5a5a5a5u;
            if (expanded[y][x] != expected) {
                fprintf(stderr, "scaled replay/padding mismatch at %d,%d\n", x, y);
                goto out;
            }
        }
    }
    if (memcmp(source->draws, &original, sizeof(original)) != 0 ||
        mygpu_pipeline_render_scene_scaled(full, source, 0) != -1 ||
        mygpu_pipeline_render_scene_scaled(full, source, 3) != -1) goto out;
    reference.draws = &draw;
    draw.topology = UINT32_MAX;
    if (mygpu_pipeline_render_scene_scaled(full, &reference, 2) != -1)
        goto out;
    /* A failed scaled replay must leave the normal framebuffer usable. */
    if (mygpu_pipeline_render_scene_scaled(full, source, 1) != 0)
        goto out;
    full_fb.width = W - 1;
    mygpu_pipeline_bind_framebuffer(full, &full_fb);
    if (mygpu_pipeline_render_scene_scaled(full, source, 2) != -1)
        goto out;
    puts("PASS scaled software replay, trace grid, padding, immutable scene and errors");
    rc = 0;
out:
    if (file) fclose(file);
    unlink(path);
    mygpu_pipeline_destroy(full);
    mygpu_pipeline_destroy(low);
    return rc;
}

int main(void)
{
    struct mygpu_hw_scene source;
    struct groad_trace *trace = NULL;
    struct groad_trace *corrupt_trace = NULL;
    struct groad_trace_info info;
    struct mygpu_hw_scene prefix;
    struct mygpu_pipeline *pipeline = NULL;
    struct mygpu_framebuffer framebuffer = {0};
    const struct mygpu_fragment_probe_request probe_request = {
        .enabled = true,
        .x = TEST_WIDTH / 2,
        .y = TEST_HEIGHT / 2,
    };
    struct mygpu_fragment_probe_result probe_result;
    const struct mygpu_hw_scene *loaded_scene;
    uint32_t *pixels = NULL;
    char path[] = "/tmp/groad-trace-test-XXXXXX";
    size_t changed = 0;
    int fd;
    int rc = 1;

    fd = mkstemp(path);
    if (fd < 0) {
        perror("mkstemp");
        return 1;
    }
    close(fd);
    unlink(path);

    if (build_test_scene(&source) != 0 ||
        groad_trace_save(path, TEST_WIDTH, TEST_HEIGHT, &source) != 0 ||
        groad_trace_load(path, &trace) != 0 ||
        groad_trace_get_info(trace, &info) != 0) {
        perror("gtrace round trip");
        goto out;
    }
    if (info.command_abi_version != MYGPU_CMD_ABI_VERSION ||
        info.width != TEST_WIDTH || info.height != TEST_HEIGHT ||
        info.vertex_count != 3 || info.triangle_count != 1 ||
        info.draw_count != 1 || info.texture_count != 1 ||
        info.body_bytes == 0 || info.body_hash == 0) {
        fprintf(stderr, "gtrace metadata mismatch\n");
        goto out;
    }
    loaded_scene = groad_trace_get_scene(trace);
    if (test_scaled_replay(loaded_scene) != 0) {
        fprintf(stderr, "scaled software replay regression failed\n");
        goto out;
    }
    {
        struct mygpu_hw_scene offset_scene = *loaded_scene;
        struct mygpu_hw_draw offset_draw = loaded_scene->draws[0];
        offset_draw.viewport_x = -3;
        offset_draw.viewport_y = 5;
        offset_draw.viewport_width = TEST_WIDTH - 1;
        offset_draw.viewport_height = TEST_HEIGHT - 3;
        offset_scene.draws = &offset_draw;
        if (test_scaled_replay(&offset_scene) != 0) {
            fprintf(stderr, "signed/odd viewport scaling regression failed\n");
            goto out;
        }
    }
    if (!loaded_scene || loaded_scene->texture_resource_count != 1u ||
        loaded_scene->texture_resources[0].format !=
            MYGPU_TEXTURE_INDEX8_TILED_4X4 ||
        loaded_scene->texture_resources[0].palette_key != 0x2345u ||
        !loaded_scene->texture_resources[0].palette ||
        !loaded_scene->texture_resources[0].mip_indices[0] ||
        memcmp(loaded_scene->texture_resources[0].palette,
               source.texture_resources[0].palette,
               256u * sizeof(uint32_t)) != 0 ||
        memcmp(loaded_scene->texture_resources[0].mip_indices[0],
               source.texture_resources[0].mip_indices[0], 4u) != 0 ||
        memcmp(loaded_scene->texture_resources[0].mip_pixels[0],
               source.texture_resources[0].mip_pixels[0],
               4u * sizeof(uint32_t)) != 0) {
        fprintf(stderr, "gtrace INDEX8 texture round trip mismatch\n");
        goto out;
    }
    if (groad_trace_get_scene_prefix(trace, 0, &prefix) != 0 ||
        prefix.draw_count != 0 || prefix.vertex_count != 0 ||
        prefix.triangle_count != 0 ||
        groad_trace_get_scene_prefix(trace, 1, &prefix) != 0 ||
        prefix.draw_count != 1 || prefix.vertex_count != 3 ||
        prefix.triangle_count != 1 ||
        !prefix.model_vertices || !prefix.draws) {
        fprintf(stderr, "gtrace draw prefix mismatch\n");
        goto out;
    }
    errno = 0;
    if (groad_trace_get_scene_prefix(trace, 2, &prefix) == 0 ||
        errno != EINVAL) {
        fprintf(stderr, "invalid gtrace draw prefix was not rejected\n");
        goto out;
    }

    fd = open(path, O_RDWR);
    if (fd < 0) {
        perror("open trace for corruption test");
        goto out;
    }
    {
        unsigned char byte;
        off_t offset = lseek(fd, -1, SEEK_END);

        if (offset < 0 || pread(fd, &byte, 1, offset) != 1) {
            perror("read trace corruption byte");
            close(fd);
            goto out;
        }
        byte ^= 0x01u;
        if (pwrite(fd, &byte, 1, offset) != 1) {
            perror("write trace corruption byte");
            close(fd);
            goto out;
        }
        if (close(fd) != 0) {
            perror("close corrupted trace");
            goto out;
        }
    }
    errno = 0;
    if (groad_trace_load(path, &corrupt_trace) == 0 || errno != EPROTO) {
        fprintf(stderr, "gtrace corruption was not rejected\n");
        goto out;
    }

    pipeline = mygpu_pipeline_create(TEST_WIDTH, TEST_HEIGHT);
    pixels = calloc((size_t)TEST_WIDTH * TEST_HEIGHT, sizeof(*pixels));
    if (!pipeline || !pixels) {
        perror("software replay allocation");
        goto out;
    }
    framebuffer.pixels = pixels;
    framebuffer.stride = TEST_WIDTH * sizeof(*pixels);
    framebuffer.width = TEST_WIDTH;
    framebuffer.height = TEST_HEIGHT;
    mygpu_pipeline_bind_framebuffer(pipeline, &framebuffer);
    mygpu_pipeline_set_fragment_probe(pipeline, &probe_request);
    if (mygpu_pipeline_render_scene(
            pipeline, groad_trace_get_scene(trace)) != 0) {
        perror("software trace replay");
        goto out;
    }
    if (!mygpu_pipeline_get_fragment_probe(pipeline, &probe_result) ||
        !probe_result.valid || !probe_result.output_enabled ||
        !probe_result.textured ||
        !probe_result.texture_debug_valid ||
        probe_result.texture_linear ||
        probe_result.texture_mip_blend ||
        probe_result.texture_mip0 != 0 ||
        probe_result.texture_mip1 != 0 ||
        probe_result.texture_lod_fraction != 0 ||
        probe_result.texture_min_filter != MYGPU_TEXTURE_FILTER_NEAREST ||
        probe_result.x != probe_request.x ||
        probe_result.y != probe_request.y) {
        fprintf(stderr, "software fragment probe did not capture center pixel\n");
        goto out;
    }
    for (size_t i = 0; i < (size_t)TEST_WIDTH * TEST_HEIGHT; ++i) {
        if (pixels[i] != source.clear_color) {
            changed++;
        }
    }
    if (changed == 0) {
        fprintf(stderr, "software trace replay produced only clear color\n");
        goto out;
    }

    printf("PASS: INDEX8 gtrace round trip and software replay, body=%llu "
           "hash=0x%016llx changed_pixels=%zu\n",
           (unsigned long long)info.body_bytes,
           (unsigned long long)info.body_hash, changed);
    rc = 0;

out:
    unlink(path);
    free(pixels);
    mygpu_pipeline_destroy(pipeline);
    groad_trace_destroy(trace);
    groad_trace_destroy(corrupt_trace);
    mygpu_hw_scene_destroy(&source);
    return rc;
}
