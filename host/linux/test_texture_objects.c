#include "groad_umd.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define TEST_WIDTH 64
#define TEST_HEIGHT 64

static void fill_rgba(uint8_t *pixels, uint32_t width, uint32_t height,
                      uint8_t r, uint8_t g, uint8_t b, uint8_t a)
{
    for (uint32_t i = 0; i < width * height; ++i) {
        pixels[i * 4u + 0u] = r;
        pixels[i * 4u + 1u] = g;
        pixels[i * 4u + 2u] = b;
        pixels[i * 4u + 3u] = a;
    }
}

static int test_public_object_limit(void)
{
    struct groad_context *ctx = groad_create_context(TEST_WIDTH, TEST_HEIGHT);
    uint32_t *names = NULL;
    uint32_t extra = 0;
    uint8_t pixels[4u * 4u * 4u];
    uint8_t update[4u * 2u * 4u];
    int result = -1;

    if (!ctx) {
        return -1;
    }
    names = calloc(MYGPU_TEXTURE_OBJECT_LIMIT, sizeof(*names));
    if (!names) {
        goto out;
    }
    if (groadGenTextures(ctx, (int)MYGPU_TEXTURE_OBJECT_LIMIT, names) != 0) {
        perror("groadGenTextures(4096)");
        goto out;
    }
    for (uint32_t i = 0; i < MYGPU_TEXTURE_OBJECT_LIMIT; ++i) {
        if (names[i] == 0 || (i != 0 && names[i] == names[i - 1u])) {
            fprintf(stderr, "invalid generated texture name at %u\n", i);
            goto out;
        }
    }
    fill_rgba(pixels, 4, 4, 200, 40, 20, 255);
    fill_rgba(update, 4, 2, 20, 40, 200, 255);
    if (groadBindTexture(ctx, GROAD_TEXTURE_2D, names[0]) != 0 ||
        groadTexImage2D(ctx, GROAD_TEXTURE_2D, 0, GROAD_RGBA,
                        4, 4, 0, GROAD_RGBA, GROAD_UNSIGNED_BYTE,
                        pixels) != 0 ||
        groadTexParameterf(ctx, GROAD_TEXTURE_2D,
                           GROAD_TEXTURE_MIN_FILTER,
                           (float)GROAD_LINEAR_MIPMAP_LINEAR) != 0 ||
        groadTexParameterf(ctx, GROAD_TEXTURE_2D,
                           GROAD_TEXTURE_MAG_FILTER,
                           (float)GROAD_LINEAR) != 0 ||
        groadPixelStorei(ctx, GROAD_UNPACK_ROW_LENGTH, 4) != 0 ||
        groadTexSubImage2D(ctx, GROAD_TEXTURE_2D, 0, 1, 1, 2, 2,
                           GROAD_RGBA, GROAD_UNSIGNED_BYTE, update) != 0 ||
        groadPixelStorei(ctx, GROAD_UNPACK_ROW_LENGTH, 0) != 0 ||
        groadGenerateMipmap(ctx, GROAD_TEXTURE_2D) != 0) {
        perror("public texture object API");
        goto out;
    }
    errno = 0;
    if (groadGenTextures(ctx, 1, &extra) == 0 || errno != ENOSPC) {
        fprintf(stderr, "texture object limit was not enforced\n");
        goto out;
    }
    result = 0;

out:
    free(names);
    groad_destroy_context(ctx);
    return result;
}

static int upload_texture(struct mygpu_pipeline *pipeline, uint32_t name,
                          uint32_t width, uint32_t height,
                          uint8_t r, uint8_t g, uint8_t b)
{
    uint8_t *pixels = malloc((size_t)width * height * 4u);
    int result;

    if (!pixels) {
        return -1;
    }
    fill_rgba(pixels, width, height, r, g, b, 255);
    result = mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, name);
    if (result == 0) {
        result = mygpu_tex_image_2d(
            pipeline, MYGPU_TEXTURE_2D, 0, MYGPU_RGBA,
            (int)width, (int)height, 0, MYGPU_RGBA,
            MYGPU_UNSIGNED_BYTE, pixels);
    }
    free(pixels);
    return result;
}

static void emit_textured_triangle(struct mygpu_pipeline *pipeline,
                                   float left, float right)
{
    mygpu_begin(pipeline, MYGPU_TRIANGLES);
    mygpu_tex_coord2f(pipeline, -0.25f, 0.0f);
    mygpu_vertex3f(pipeline, left, -0.8f, 0.0f);
    mygpu_tex_coord2f(pipeline, 1.25f, 0.0f);
    mygpu_vertex3f(pipeline, right, -0.8f, 0.0f);
    mygpu_tex_coord2f(pipeline, 0.5f, 1.0f);
    mygpu_vertex3f(pipeline, (left + right) * 0.5f, 0.8f, 0.0f);
    mygpu_end(pipeline);
}

static int test_mips_subimage_and_native_descriptors(void)
{
    struct mygpu_pipeline *pipeline =
        mygpu_pipeline_create(TEST_WIDTH, TEST_HEIGHT);
    struct mygpu_hw_scene scene;
    uint32_t names[2] = {0};
    uint8_t mip1[2u * 2u * 4u];
    uint8_t update[4u * 2u * 4u];
    uint8_t indexed_pixels[8u * 4u];
    uint8_t palette_rgba[256u * 4u];
    int result = -1;

    mygpu_hw_scene_init(&scene);
    if (!pipeline || mygpu_gen_textures(pipeline, 2, names) != 0 ||
        upload_texture(pipeline, names[0], 4, 4, 255, 0, 0) != 0) {
        goto out;
    }

    fill_rgba(mip1, 2, 2, 0, 255, 0, 255);
    if (mygpu_tex_image_2d(pipeline, MYGPU_TEXTURE_2D, 1, MYGPU_RGBA,
                           2, 2, 0, MYGPU_RGBA, MYGPU_UNSIGNED_BYTE,
                           mip1) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MIN_FILTER,
                             (float)MYGPU_LINEAR_MIPMAP_LINEAR) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MAG_FILTER,
                             (float)MYGPU_LINEAR) != 0) {
        goto out;
    }

    fill_rgba(update, 4, 2, 0, 0, 255, 255);
    for (uint32_t i = 0; i < 256u; ++i) {
        palette_rgba[i * 4u + 0u] = (uint8_t)i;
        palette_rgba[i * 4u + 1u] = (uint8_t)(255u - i);
        palette_rgba[i * 4u + 2u] = (uint8_t)(i ^ 0x55u);
        palette_rgba[i * 4u + 3u] = 255u;
    }
    for (uint32_t i = 0; i < sizeof(indexed_pixels); ++i) {
        indexed_pixels[i] = (uint8_t)(i * 7u);
    }
    if (mygpu_pixel_storei(pipeline, MYGPU_UNPACK_ROW_LENGTH, 4) != 0 ||
        mygpu_tex_sub_image_2d(pipeline, MYGPU_TEXTURE_2D, 0,
                               1, 1, 2, 2, MYGPU_RGBA,
                               MYGPU_UNSIGNED_BYTE, update) != 0 ||
        mygpu_pixel_storei(pipeline, MYGPU_UNPACK_ROW_LENGTH, 0) != 0 ||
        mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, names[1]) != 0 ||
        mygpu_tex_image_2d_indexed8(
            pipeline, MYGPU_TEXTURE_2D, 8, 4, 8, indexed_pixels,
            palette_rgba, 7) != 0) {
        goto out;
    }

    mygpu_enable(pipeline, MYGPU_TEXTURE_2D);
    if (mygpu_pipeline_begin_scene_capture(pipeline, &scene) != 0 ||
        mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, names[0]) != 0) {
        goto out;
    }
    emit_textured_triangle(pipeline, -0.9f, -0.1f);
    if (mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, names[1]) != 0) {
        goto out;
    }
    emit_textured_triangle(pipeline, 0.1f, 0.9f);
    if (mygpu_pipeline_end_scene_capture(pipeline) != 0) {
        perror("multi-texture scene capture");
        goto out;
    }

    if (!scene.texture_enabled || scene.texture_resource_count != 2u ||
        !scene.texture_resources || scene.texture_table_generation == 0 ||
        scene.texture_resources[0].width != 4u ||
        scene.texture_resources[0].height != 4u ||
        scene.texture_resources[0].mip_level_count < 2u ||
        scene.texture_resources[0].min_filter !=
            MYGPU_LINEAR_MIPMAP_LINEAR ||
        scene.texture_resources[0].format !=
            MYGPU_TEXTURE_ARGB8888_TILED_4X4 ||
        scene.texture_resources[1].width != 8u ||
        scene.texture_resources[1].height != 4u ||
        scene.texture_resources[1].format !=
            MYGPU_TEXTURE_INDEX8_TILED_4X4 ||
        scene.texture_resources[1].palette_key == 0 ||
        !scene.texture_resources[1].palette ||
        !scene.texture_resources[1].mip_indices[0] ||
        !scene.texture_resources[1].mip_indices[1] ||
        scene.texture_resources[1].mip_indices[0][3] !=
            indexed_pixels[3] ||
        scene.texture_resources[1].palette[7] != 0x0007f852u ||
        scene.triangle_count != 2u ||
        scene.draw_count != 2u ||
        !(scene.model_vertices[0].flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) ||
        !(scene.model_vertices[3].flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) ||
        ((scene.model_vertices[0].flags &
          MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK) >>
         MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT) != 0u ||
        ((scene.model_vertices[3].flags &
          MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK) >>
         MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT) != 1u ||
        scene.model_vertices[0].u_q17_15 ==
            scene.model_vertices[1].u_q17_15 ||
        scene.model_vertices[3].u_q17_15 ==
            scene.model_vertices[4].u_q17_15 ||
        scene.model_vertices[0].u_q17_15 !=
            scene.model_vertices[3].u_q17_15 ||
        scene.model_vertices[1].u_q17_15 !=
            scene.model_vertices[4].u_q17_15 ||
        scene.model_vertices[0].u_q17_15 != -8192 ||
        scene.model_vertices[1].u_q17_15 != 40960 ||
        scene.model_vertices[2].u_q17_15 != 16384) {
        fprintf(stderr, "native multi-texture descriptors are invalid\n");
        goto out;
    }
    result = 0;

out:
    mygpu_hw_scene_destroy(&scene);
    mygpu_pipeline_destroy(pipeline);
    return result;
}

static int test_scene_palette_identities(void)
{
    struct mygpu_pipeline *pipeline =
        mygpu_pipeline_create(TEST_WIDTH, TEST_HEIGHT);
    struct mygpu_hw_scene scene;
    uint32_t names[3] = {0};
    uint8_t indices[4u * 4u];
    uint8_t palette_a[256u * 4u];
    uint8_t palette_b[256u * 4u];
    int result = -1;

    mygpu_hw_scene_init(&scene);
    if (!pipeline || mygpu_gen_textures(pipeline, 3, names) != 0) {
        goto out;
    }
    for (uint32_t i = 0; i < 256u; ++i) {
        palette_a[i * 4u + 0u] = (uint8_t)i;
        palette_a[i * 4u + 1u] = (uint8_t)(i ^ 0x5au);
        palette_a[i * 4u + 2u] = (uint8_t)(255u - i);
        palette_a[i * 4u + 3u] = 255u;
    }
    memcpy(palette_b, palette_a, sizeof(palette_b));
    palette_b[17u * 4u + 1u] ^= 0x80u;
    for (uint32_t i = 0; i < sizeof(indices); ++i) {
        indices[i] = (uint8_t)i;
    }

    for (uint32_t i = 0; i < 3u; ++i) {
        const uint8_t *palette = i < 2u ? palette_a : palette_b;

        if (mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, names[i]) != 0 ||
            mygpu_tex_image_2d_indexed8(
                pipeline, MYGPU_TEXTURE_2D, 4, 4, 4, indices,
                palette, -1) != 0) {
            goto out;
        }
    }

    mygpu_enable(pipeline, MYGPU_TEXTURE_2D);
    if (mygpu_pipeline_begin_scene_capture(pipeline, &scene) != 0) {
        goto out;
    }
    for (uint32_t i = 0; i < 3u; ++i) {
        float left = -0.95f + (float)i * 0.65f;

        if (mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, names[i]) != 0) {
            goto out;
        }
        emit_textured_triangle(pipeline, left, left + 0.55f);
    }
    if (mygpu_pipeline_end_scene_capture(pipeline) != 0) {
        goto out;
    }

    if (scene.texture_resource_count != 3u ||
        scene.texture_resources[0].palette_key == 0 ||
        scene.texture_resources[0].palette_key !=
            scene.texture_resources[1].palette_key ||
        scene.texture_resources[2].palette_key == 0 ||
        scene.texture_resources[2].palette_key ==
            scene.texture_resources[0].palette_key) {
        fprintf(stderr, "scene palette identities do not match full palette contents\n");
        goto out;
    }
    result = 0;

out:
    mygpu_hw_scene_destroy(&scene);
    mygpu_pipeline_destroy(pipeline);
    return result;
}

static void draw_fullscreen_textured_quad(struct mygpu_pipeline *pipeline)
{
    mygpu_begin(pipeline, MYGPU_QUADS);
    mygpu_tex_coord2f(pipeline, 0.0f, 0.0f);
    mygpu_vertex3f(pipeline, -1.0f, -1.0f, 0.0f);
    mygpu_tex_coord2f(pipeline, 1.0f, 0.0f);
    mygpu_vertex3f(pipeline, 1.0f, -1.0f, 0.0f);
    mygpu_tex_coord2f(pipeline, 1.0f, 1.0f);
    mygpu_vertex3f(pipeline, 1.0f, 1.0f, 0.0f);
    mygpu_tex_coord2f(pipeline, 0.0f, 1.0f);
    mygpu_vertex3f(pipeline, -1.0f, 1.0f, 0.0f);
    mygpu_end(pipeline);
}

static int test_software_subimage(void)
{
    struct mygpu_pipeline *pipeline =
        mygpu_pipeline_create(TEST_WIDTH, TEST_HEIGHT);
    struct mygpu_framebuffer fb = {0};
    uint32_t name = 0;
    uint8_t base[2u * 2u * 4u];
    uint8_t source[4u * 2u * 4u];
    uint8_t gradient[2u * 4u] = {
        255, 0, 0, 255,
        0, 0, 255, 255,
    };
    int result = -1;

    fb.width = TEST_WIDTH;
    fb.height = TEST_HEIGHT;
    fb.stride = TEST_WIDTH * sizeof(uint32_t);
    fb.pixels = calloc(TEST_WIDTH * TEST_HEIGHT, sizeof(uint32_t));
    if (!pipeline || !fb.pixels || mygpu_gen_textures(pipeline, 1, &name) != 0 ||
        mygpu_bind_texture(pipeline, MYGPU_TEXTURE_2D, name) != 0) {
        goto out;
    }
    fill_rgba(base, 2, 2, 255, 0, 0, 255);
    fill_rgba(source, 4, 2, 0, 0, 255, 255);
    if (mygpu_tex_image_2d(pipeline, MYGPU_TEXTURE_2D, 0, MYGPU_RGBA,
                           2, 2, 0, MYGPU_RGBA, MYGPU_UNSIGNED_BYTE,
                           base) != 0 ||
        mygpu_pixel_storei(pipeline, MYGPU_UNPACK_ROW_LENGTH, 4) != 0 ||
        mygpu_tex_sub_image_2d(pipeline, MYGPU_TEXTURE_2D, 0,
                               0, 0, 2, 2, MYGPU_RGBA,
                               MYGPU_UNSIGNED_BYTE, source) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MIN_FILTER,
                             (float)MYGPU_NEAREST) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MAG_FILTER,
                             (float)MYGPU_NEAREST) != 0) {
        goto out;
    }

    mygpu_pipeline_bind_framebuffer(pipeline, &fb);
    mygpu_clear_color(pipeline, 0, 0, 0);
    mygpu_clear(pipeline);
    mygpu_enable(pipeline, MYGPU_TEXTURE_2D);
    draw_fullscreen_textured_quad(pipeline);
    if (((uint32_t *)fb.pixels)[TEST_HEIGHT / 2u * TEST_WIDTH +
                                TEST_WIDTH / 2u] != 0xff0000ffu) {
        fprintf(stderr, "TexSubImage2D did not update software sampling\n");
        goto out;
    }

    if (mygpu_pixel_storei(pipeline, MYGPU_UNPACK_ROW_LENGTH, 0) != 0 ||
        mygpu_tex_image_2d(pipeline, MYGPU_TEXTURE_2D, 0, MYGPU_RGBA,
                           2, 1, 0, MYGPU_RGBA, MYGPU_UNSIGNED_BYTE,
                           gradient) != 0 ||
        mygpu_tex_parameterf(pipeline, MYGPU_TEXTURE_2D,
                             MYGPU_TEXTURE_MAG_FILTER,
                             (float)MYGPU_LINEAR) != 0) {
        goto out;
    }
    mygpu_clear(pipeline);
    draw_fullscreen_textured_quad(pipeline);
    {
        uint32_t pixel = ((uint32_t *)fb.pixels)[
            TEST_HEIGHT / 2u * TEST_WIDTH + TEST_WIDTH / 2u];
        uint32_t red = (pixel >> 16) & 0xffu;
        uint32_t green = (pixel >> 8) & 0xffu;
        uint32_t blue = pixel & 0xffu;

        if (green != 0 || red < 100u || red > 155u ||
            blue < 100u || blue > 155u) {
            fprintf(stderr, "linear texture filter did not blend texels\n");
            goto out;
        }
    }
    result = 0;

out:
    free(fb.pixels);
    mygpu_pipeline_destroy(pipeline);
    return result;
}

int main(void)
{
    if (test_public_object_limit() != 0 ||
        test_mips_subimage_and_native_descriptors() != 0 ||
        test_scene_palette_identities() != 0 ||
        test_software_subimage() != 0) {
        return 1;
    }
    puts("PASS texture objects=4096 ARGB/INDEX8 descriptors palette identities mips filters subimage");
    return 0;
}
