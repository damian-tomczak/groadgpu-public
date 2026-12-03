#include "mygpu.h"
#include "mygpu_cmd.h"
#include "groad_raster_caps.h"

#include <drm/groad_drm.h>

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define TEST_PIPELINE_STATE                                             \
    (MYGPU_PIPELINE_DEPTH_TEST_ENABLE |                                \
     MYGPU_PIPELINE_ALPHA_TEST_ENABLE |                                \
     MYGPU_PIPELINE_BLEND_ENABLE |                                     \
     (MYGPU_COMPARE_GEQUAL << MYGPU_PIPELINE_DEPTH_FUNC_SHIFT) |       \
     (MYGPU_COMPARE_GREATER << MYGPU_PIPELINE_ALPHA_FUNC_SHIFT) |      \
     (MYGPU_TEX_ENV_DECAL << MYGPU_PIPELINE_TEX_ENV_SHIFT) |           \
     (MYGPU_BLEND_MODE_DST_COLOR << MYGPU_PIPELINE_BLEND_MODE_SHIFT) | \
     (0x5au << MYGPU_PIPELINE_ALPHA_REF_SHIFT))

static uint32_t get_u32_le(const uint8_t *src)
{
    return (uint32_t)src[0] |
           ((uint32_t)src[1] << 8) |
           ((uint32_t)src[2] << 16) |
           ((uint32_t)src[3] << 24);
}

static uint16_t get_u16_le(const uint8_t *src)
{
    return (uint16_t)src[0] | ((uint16_t)src[1] << 8);
}

static uint64_t get_u64_le(const uint8_t *src)
{
    return (uint64_t)get_u32_le(src) |
           ((uint64_t)get_u32_le(src + 4) << 32);
}

static int validate_relocatable_commands(
    const struct mygpu_submission_blob *blob,
    uint32_t expected_vertex_stride,
    uint32_t expected_vertex_format,
    uint32_t expected_index_count,
    uint32_t expected_index_format,
    uint32_t expected_draw_index_count)
{
    uint32_t expected[] = {
        MYGPU_CMD_CLEAR_COLOR,
        MYGPU_CMD_SET_FRAMEBUFFER,
        MYGPU_CMD_SET_PRESENT_TARGET,
        MYGPU_CMD_BIND_VERTEX_BUFFER,
        MYGPU_CMD_BIND_INDEX_BUFFER,
        MYGPU_CMD_BIND_TEXTURE_TABLE,
        MYGPU_CMD_DRAW_INDEXED,
        MYGPU_CMD_END,
    };
    uint32_t total_size;
    uint32_t command_count;
    size_t offset = sizeof(struct mygpu_cmd_buffer_header);

    if (blob->command_size < offset ||
        get_u32_le(blob->command) != MYGPU_CMD_MAGIC ||
        get_u32_le(blob->command + 4) != MYGPU_CMD_ABI_VERSION) {
        fprintf(stderr, "invalid relocatable command header\n");
        return -1;
    }
    total_size = get_u32_le(blob->command + 8);
    command_count = get_u32_le(blob->command + 12);
    if (total_size != blob->command_size ||
        command_count != sizeof(expected) / sizeof(expected[0])) {
        fprintf(stderr, "unexpected command size/count: %u/%u\n",
                total_size, command_count);
        return -1;
    }

    for (uint32_t i = 0; i < command_count; ++i) {
        const uint8_t *command;
        uint32_t type;
        uint32_t size;

        if (offset + 8 > blob->command_size) {
            fprintf(stderr, "truncated command %u\n", i);
            return -1;
        }
        command = blob->command + offset;
        type = get_u32_le(command);
        size = get_u32_le(command + 4);
        if (type != expected[i] || size < 16 || (size & 15u) != 0 ||
            size > blob->command_size - offset) {
            fprintf(stderr, "invalid command %u: type=%u size=%u\n",
                    i, type, size);
            return -1;
        }
        if ((type == MYGPU_CMD_SET_FRAMEBUFFER ||
             type == MYGPU_CMD_SET_PRESENT_TARGET ||
             type == MYGPU_CMD_BIND_VERTEX_BUFFER ||
             type == MYGPU_CMD_BIND_INDEX_BUFFER ||
             type == MYGPU_CMD_BIND_TEXTURE_TABLE) &&
            get_u64_le(command + 8) != 0) {
            fprintf(stderr, "userspace leaked an absolute address in command %u\n",
                    type);
            return -1;
        }
        if (type == MYGPU_CMD_BIND_VERTEX_BUFFER &&
            (get_u32_le(command + 16) != expected_vertex_stride ||
             get_u32_le(command + 24) != expected_vertex_format)) {
            fprintf(stderr, "unexpected vertex binding\n");
            return -1;
        }
        if (type == MYGPU_CMD_BIND_INDEX_BUFFER &&
            (get_u32_le(command + 16) != expected_index_count ||
             get_u32_le(command + 20) != expected_index_format)) {
            fprintf(stderr, "unexpected index/draw binding\n");
            return -1;
        }
        if (type == MYGPU_CMD_DRAW_INDEXED &&
            get_u32_le(command + 12) != expected_draw_index_count) {
            fprintf(stderr, "unexpected generated index count\n");
            return -1;
        }
        offset += size;
    }
    return offset == blob->command_size ? 0 : -1;
}

static int test_native_render_sizes(void)
{
    static const unsigned sizes[][2] = {
        {640, 360}, {800, 450}, {960, 540}, {1280, 720}, {1600, 900},
    };
    /* Test both firmware families: the Fury path retains model-space draws. */
    static const uint32_t versions[] = {
        GROAD_NATIVE_TARGET_STABLE_VERSION, GROAD_NATIVE_TARGET_FURY_VERSION,
    };
    const uint32_t fill = 0xff2468acu, corner = 0xfff03010u;
    const uint32_t sentinel = 0xa5a5a5a5u;
    struct mygpu_hw_model_vertex vertices[8] = {0};
    struct mygpu_hw_draw draws[2] = {0};
    struct mygpu_hw_scene scene = {
        .clear_color = 0xff102030u,
        .indexed_draw = true, .model_space = true,
        .vertex_count = 8, .triangle_count = 4, .draw_count = 2,
        .model_vertex_capacity = 8, .draw_capacity = 2,
        .model_vertices = vertices, .draws = draws,
    };

    for (unsigned i = 0; i < 8; ++i) {
        /* Larger than clip space: all four viewport edges require clipping. */
        vertices[i].x_q16_16 = (i % 4 == 0 || i % 4 == 3) ? -131072 : 131072;
        vertices[i].y_q16_16 = i % 4 < 2 ? -131072 : 131072;
        vertices[i].color = i < 4 ? fill : corner;
    }
    for (unsigned i = 0; i < 2; ++i) {
        draws[i].first_vertex = i * 4;
        draws[i].vertex_count = 4;
        draws[i].topology = MYGPU_DRAW_QUADS;
        draws[i].pipeline_state = MYGPU_PIPELINE_STATE_DEFAULT &
            ~(MYGPU_PIPELINE_DEPTH_TEST_ENABLE | MYGPU_PIPELINE_DEPTH_WRITE_ENABLE);
        draws[i].mvp_q16_16[0] = 65536;
        draws[i].mvp_q16_16[5] = 65536;
        draws[i].mvp_q16_16[10] = 65536;
        draws[i].mvp_q16_16[15] = 65536;
        draws[i].depth_range_far_q16_16 = 65536;
    }
    draws[1].viewport_width = 1;
    draws[1].viewport_height = 1;

    for (unsigned mode = 0; mode < sizeof(sizes) / sizeof(sizes[0]); ++mode) {
        unsigned width = sizes[mode][0], height = sizes[mode][1];
        unsigned backing_height = (height + 15u) & ~15u;
        unsigned pitch = width + 16u;
        size_t allocation_words = (size_t)pitch * (backing_height + 2u);
        uint32_t *pixels = malloc(allocation_words * sizeof(*pixels));
        struct mygpu_pipeline *pipeline = mygpu_pipeline_create(width, height);
        struct mygpu_framebuffer framebuffer = {
            .pixels = pixels ? pixels + pitch : NULL,
            .width = (int)width, .height = (int)height,
            .stride = pitch * sizeof(*pixels),
        };
        int failed = 0;

        if (!pixels || !pipeline) {
            free(pixels);
            mygpu_pipeline_destroy(pipeline);
            return -1;
        }
        draws[0].viewport_width = width;
        draws[0].viewport_height = height;
        draws[1].viewport_x = width - 1u;
        draws[1].viewport_y = height - 1u;

        for (unsigned family = 0; family < sizeof(versions) / sizeof(versions[0]); ++family) {
            struct mygpu_submission_blob blob;

            if (mygpu_build_relocatable_submission_scaled_for_version(
                    &scene, 1u, versions[family], &blob) != 0) {
                perror("native-resolution submission");
                failed = 1;
                break;
            }
            if (blob.index_size != 2u * sizeof(struct mygpu_draw_arrays) ||
                get_u32_le(blob.indices + 88u) != width ||
                get_u32_le(blob.indices + 92u) != height ||
                get_u32_le(blob.indices + sizeof(struct mygpu_draw_arrays) + 80u) != width - 1u ||
                get_u32_le(blob.indices + sizeof(struct mygpu_draw_arrays) + 84u) != height - 1u ||
                get_u32_le(blob.indices + sizeof(struct mygpu_draw_arrays) + 88u) != 1u ||
                get_u32_le(blob.indices + sizeof(struct mygpu_draw_arrays) + 92u) != 1u ||
                (int32_t)get_u32_le(blob.vertices) != -131072 ||
                (int32_t)get_u32_le(blob.vertices + sizeof(struct mygpu_model_vertex)) != 131072) {
                fprintf(stderr, "native %ux%u viewport/vertex altered for ABI 0x%08x\n",
                        width, height, versions[family]);
                failed = 1;
            }
            mygpu_submission_blob_destroy(&blob);
            if (failed) break;
        }

        for (size_t i = 0; i < allocation_words; ++i) pixels[i] = sentinel;
        mygpu_pipeline_bind_framebuffer(pipeline, &framebuffer);
        if (!failed && mygpu_pipeline_render_scene_scaled(pipeline, &scene, 1u) != 0) {
            perror("native-resolution software render");
            failed = 1;
        }
        /* Check the whole frame, the one-pixel corner, row padding, rounded
         * backing rows, and guard rows before/after the surface. */
        for (unsigned y = 0; !failed && y < backing_height + 2u; ++y) {
            for (unsigned x = 0; x < pitch; ++x) {
                uint32_t expected = sentinel;
                if (y >= 1u && y <= height && x < width)
                    expected = y == height && x == width - 1u ? corner : fill;
                if (pixels[(size_t)y * pitch + x] != expected) {
                    fprintf(stderr, "native %ux%u frame/guard mismatch at %u,%u: %08x != %08x\n",
                            width, height, x, y,
                            pixels[(size_t)y * pitch + x], expected);
                    failed = 1;
                    break;
                }
            }
        }
        mygpu_pipeline_destroy(pipeline);
        free(pixels);
        if (failed) return -1;
    }
    puts("PASS five native render sizes: exact viewport, clipped full frame, single-pixel corner and padding guards");
    return 0;
}

int main(void)
{
    uint32_t texels[4] = {
        0xffff0000u, 0xff00ff00u,
        0xff0000ffu, 0xffffffffu,
    };
    uint32_t indexed_palette[256];
    uint8_t indexed_texels[4] = {0, 1, 2, 3};
    uint32_t npot_texels[6] = {
        0xff110000u, 0xff220000u, 0xff330000u,
        0xff440000u, 0xff550000u, 0xff660000u,
    };
    struct mygpu_hw_texture_resource texture = {
        .object_name = 1,
        .generation = 3,
        .width = 2,
        .height = 2,
        .mip_level_count = 1,
        .min_filter = MYGPU_NEAREST,
        .mag_filter = MYGPU_NEAREST,
        .wrap_s = MYGPU_REPEAT,
        .wrap_t = MYGPU_REPEAT,
        .mip_pixels = {texels},
    };
    struct mygpu_hw_vertex vertices[3] = {
        {.x = 8, .y = 8, .z = 1, .u = 0, .v = 0},
        {.x = 96, .y = 8, .z = 1, .u = 65535, .v = 0},
        {.x = 48, .y = 96, .z = 1, .u = 32768, .v = 65535},
    };
    struct mygpu_hw_primitive primitive = {
        .i0 = 0,
        .i1 = 1,
        .i2 = 2,
        .pipeline_state_low = (uint16_t)TEST_PIPELINE_STATE,
        .color = 0xffffffffu,
        .flags = (TEST_PIPELINE_STATE & 0xffff0000u) |
                 MYGPU_PRIMITIVE_FLAG_TEXTURE0,
    };
    struct mygpu_hw_scene scene = {
        .clear_color = 0xff101010u,
        .indexed_draw = true,
        .texture_enabled = true,
        .vertex_count = 3,
        .triangle_count = 1,
        .vertex_capacity = 3,
        .primitive_capacity = 1,
        .texture_table_generation = 3,
        .texture_resource_count = 1,
        .texture_resource_capacity = 1,
        .texture_resources = &texture,
        .vertices = vertices,
        .primitives = &primitive,
    };
    struct mygpu_hw_model_vertex model_vertices[4] = {
        {.x_q16_16 = -65536, .y_q16_16 = -65536,
         .color = 0xffffffffu, .flags = MYGPU_PRIMITIVE_FLAG_TEXTURE0},
        {.x_q16_16 = 65536, .y_q16_16 = -65536,
         .u_q17_15 = 32768, .color = 0xffffffffu,
         .flags = MYGPU_PRIMITIVE_FLAG_TEXTURE0},
        {.x_q16_16 = 65536, .y_q16_16 = 65536,
         .u_q17_15 = 32768, .v_q17_15 = 32768,
         .color = 0xffffffffu,
         .flags = MYGPU_PRIMITIVE_FLAG_TEXTURE0},
        {.x_q16_16 = -65536, .y_q16_16 = 65536,
         .v_q17_15 = 32768, .color = 0xffffffffu,
         .flags = MYGPU_PRIMITIVE_FLAG_TEXTURE0},
    };
    struct mygpu_hw_draw model_draw = {
        .first_vertex = 0,
        .vertex_count = 4,
        .topology = MYGPU_DRAW_QUADS,
        .pipeline_state = TEST_PIPELINE_STATE,
        .mvp_q16_16 = {
            65536, 0, 0, 0,
            0, 65536, 0, 0,
            0, 0, 65536, 0,
            0, 0, 0, 65536,
        },
        .viewport_width = MYGPU_DEFAULT_WIDTH,
        .viewport_height = MYGPU_DEFAULT_HEIGHT,
        .depth_range_near_q16_16 = 8192,
        .depth_range_far_q16_16 = 57344,
    };
    struct mygpu_hw_scene model_scene = {
        .clear_color = 0xff101010u,
        .indexed_draw = true,
        .model_space = true,
        .texture_enabled = true,
        .vertex_count = 4,
        .triangle_count = 2,
        .model_vertex_capacity = 4,
        .texture_table_generation = 3,
        .texture_resource_count = 1,
        .texture_resource_capacity = 1,
        .draw_count = 1,
        .draw_capacity = 1,
        .texture_resources = &texture,
        .model_vertices = model_vertices,
        .draws = &model_draw,
    };
    struct mygpu_submission_blob blob;

    if (GROAD_DRM_UAPI_MAJOR != 1u ||
        GROAD_DRM_UAPI_MINOR != 22u || GROAD_DRM_DRAW_MIN_MINOR != 21u ||
        sizeof(struct drm_groad_light_vertex) != 904u ||
        GROAD_CAP_DIRECT_HOST_TARGET != (1ull << 3) ||
        GROAD_CAP_DIRECT_HOST_RESOURCES != (1ull << 4) ||
        GROAD_CAP_VRAM_RENDER_TARGET != (1ull << 5) ||
        GROAD_CAP_VRAM_RESOURCES != (1ull << 6) ||
        GROAD_CAP_JOB_PROFILING != (1ull << 7) ||
        GROAD_CAP_VARIABLE_RENDER_TARGET != (1ull << 8) ||
        GROAD_CAP_GEOMETRY_TRACE != (1ull << 9) ||
        GROAD_CAP_FRAGMENT_PROBE != (1ull << 10) ||
        GROAD_CAP_HW_COUNTERS != (1ull << 11) ||
        GROAD_CAP_DESCRIPTOR_TRACE != (1ull << 12) ||
        GROAD_CAP_NATIVE_RENDER_TARGET != (1ull << 13) ||
        GROAD_BO_GEOMETRY_TRACE != (1u << 6) ||
        GROAD_EXEC_CAPTURE_GEOMETRY != (1u << 1) ||
        GROAD_EXEC_FRAGMENT_PROBE != (1u << 2) ||
        GROAD_EXEC_COLLECT_STATS != (1u << 3) ||
        GROAD_EXEC_CAPTURE_DESCRIPTORS != (1u << 4) ||
        GROAD_FRAGMENT_STATUS_CONFIGURED != (1u << 16) ||
        GROAD_FRAGMENT_STATUS_TILE_DISPATCH != (1u << 17) ||
        GROAD_FRAGMENT_STATUS_COORDINATE != (1u << 18) ||
        GROAD_FRAGMENT_STATUS_BOUNDS_PASS != (1u << 19) ||
        GROAD_FRAGMENT_STATUS_INV_W_PASS != (1u << 20) ||
        GROAD_FRAGMENT_STATUS_COVERAGE_PASS != (1u << 21) ||
        GROAD_FRAGMENT_STATUS_DEPTH_PASS != (1u << 22) ||
        GROAD_FRAGMENT_STATUS_PERSPECTIVE != (1u << 23) ||
        GROAD_FRAGMENT_STATUS_TEXTURE_RSP != (1u << 24) ||
        GROAD_FRAGMENT_STATUS_FRAGMENT_OUT != (1u << 25) ||
        GROAD_FRAGMENT_STATUS_TILE_WRITE != (1u << 26) ||
        GROAD_GEOMETRY_TRACE_BUFFER_BYTES != 0x00601000u ||
        sizeof(struct drm_groad_gem_cpu_access) != 32u ||
        sizeof(struct drm_groad_geometry_trace) != 96u ||
        sizeof(struct drm_groad_descriptor_trace) != 64u ||
        sizeof(struct drm_groad_exec) != 128u ||
        sizeof(struct drm_groad_hw_counters) != 588u ||
        offsetof(struct drm_groad_job_stats, fragment_inputs) != 832u ||
        sizeof(struct drm_groad_job_stats) != 896u) {
        fprintf(stderr,
                "unexpected DRM UAPI constants: cpu=%zu trace=%zu "
                "exec=%zu counters=%zu stats=%zu\n",
                sizeof(struct drm_groad_gem_cpu_access),
                sizeof(struct drm_groad_geometry_trace),
                sizeof(struct drm_groad_exec),
                sizeof(struct drm_groad_hw_counters),
                sizeof(struct drm_groad_job_stats));
        return 1;
    }
    if (mygpu_build_relocatable_submission(&scene, &blob) != 0) {
        perror("mygpu_build_relocatable_submission");
        return 1;
    }
    if (blob.vertex_size != 3u * sizeof(struct mygpu_screen_vertex) ||
        blob.index_size != sizeof(struct mygpu_indexed_primitive) ||
        (get_u32_le(blob.indices + 4) >> 16) !=
            (TEST_PIPELINE_STATE & 0xffffu) ||
        (get_u32_le(blob.indices + 12) & 0xffff0000u) !=
            (TEST_PIPELINE_STATE & 0xffff0000u) ||
        blob.texture_descriptor_size != 16u || blob.texture_size == 0 ||
        get_u64_le(blob.texture_descriptors) >= blob.texture_size ||
        validate_relocatable_commands(
            &blob, sizeof(struct mygpu_screen_vertex),
            MYGPU_VERTEX_SCREEN_XYZI32, 3,
            MYGPU_INDEX_TRI16_COLOR32, 3) != 0) {
        mygpu_submission_blob_destroy(&blob);
        return 1;
    }
    mygpu_submission_blob_destroy(&blob);

    if (mygpu_build_relocatable_submission_scaled_for_version(
            &scene, 2u, 0x000f008du, &blob) != 0) {
        perror("Fury-layout mygpu_build_relocatable_submission");
        return 1;
    }
    {
        uint64_t resource_offset = get_u64_le(blob.texture_descriptors);

        // A 2x2 POT texture has one reserved 4x4 tail level. FuryGPU stores
        // that smallest level first, so level zero begins one 64-byte tile in.
        if (blob.texture_size < resource_offset + 128u ||
            get_u32_le(blob.texture_data + resource_offset) != 0u ||
            get_u32_le(blob.texture_data + resource_offset + 64u) !=
                texels[0] ||
            get_u32_le(blob.texture_data + resource_offset + 68u) !=
                texels[1] ||
            get_u32_le(blob.texture_data + resource_offset + 80u) !=
                texels[2] ||
            get_u32_le(blob.texture_data + resource_offset + 84u) !=
                texels[3]) {
            fprintf(stderr, "invalid Fury smallest-to-largest mip layout\n");
            mygpu_submission_blob_destroy(&blob);
            return 1;
        }
    }
    mygpu_submission_blob_destroy(&blob);

    texture.width = 3;
    texture.height = 2;
    texture.mip_pixels[0] = npot_texels;
    {
        struct mygpu_submission_texture_cache texture_cache = {0};
        uint8_t *cached_descriptors;
        uint8_t *cached_data;
        uint64_t cached_signature;

        if (mygpu_build_relocatable_submission_scaled_for_version_cached(
                &model_scene, 2u,
                MYGPU_RASTER_SETUP_CACHE_WAITER_FIX_CLOCK_VERSION,
                &texture_cache, &blob) != 0) {
            perror("Fury NPOT texture normalization");
            return 1;
        }
        if (blob.texture_cache_hit || !blob.texture_storage_borrowed ||
            !texture_cache.valid ||
            blob.texture_descriptors != texture_cache.descriptors ||
            blob.texture_data != texture_cache.data) {
            fprintf(stderr, "invalid initial packed texture cache state\n");
            mygpu_submission_blob_destroy(&blob);
            mygpu_submission_texture_cache_destroy(&texture_cache);
            return 1;
        }
        cached_descriptors = blob.texture_descriptors;
        cached_data = blob.texture_data;
        cached_signature = blob.texture_signature;

        uint64_t resource_offset = get_u64_le(blob.texture_descriptors);
        const uint8_t *base = blob.texture_data + resource_offset + 128u;

        if (get_u16_le(blob.texture_descriptors + 8u) != 4u ||
            get_u16_le(blob.texture_descriptors + 10u) != 2u ||
            blob.texture_descriptors[12] != 1u ||
            blob.texture_size < resource_offset + 192u ||
            get_u32_le(base + 0u) != npot_texels[0] ||
            get_u32_le(base + 4u) != npot_texels[1] ||
            get_u32_le(base + 8u) != npot_texels[1] ||
            get_u32_le(base + 12u) != npot_texels[2] ||
            get_u32_le(base + 16u) != npot_texels[3] ||
            get_u32_le(base + 20u) != npot_texels[4] ||
            get_u32_le(base + 24u) != npot_texels[4] ||
            get_u32_le(base + 28u) != npot_texels[5]) {
            fprintf(stderr,
                    "invalid Fury NPOT-to-POT texture normalization\n");
            mygpu_submission_blob_destroy(&blob);
            mygpu_submission_texture_cache_destroy(&texture_cache);
            return 1;
        }

        mygpu_submission_blob_destroy(&blob);
        if (mygpu_build_relocatable_submission_scaled_for_version_cached(
                &model_scene, 2u,
                MYGPU_RASTER_SETUP_CACHE_WAITER_FIX_CLOCK_VERSION,
                &texture_cache, &blob) != 0) {
            perror("Fury packed texture cache hit");
            mygpu_submission_texture_cache_destroy(&texture_cache);
            return 1;
        }
        if (!blob.texture_cache_hit || !blob.texture_storage_borrowed ||
            blob.texture_signature != cached_signature ||
            blob.texture_descriptors != cached_descriptors ||
            blob.texture_data != cached_data) {
            fprintf(stderr, "packed texture cache did not hit\n");
            mygpu_submission_blob_destroy(&blob);
            mygpu_submission_texture_cache_destroy(&texture_cache);
            return 1;
        }

        mygpu_submission_blob_destroy(&blob);
        texture.generation++;
        model_scene.texture_table_generation++;
        if (mygpu_build_relocatable_submission_scaled_for_version_cached(
                &model_scene, 2u,
                MYGPU_RASTER_SETUP_CACHE_WAITER_FIX_CLOCK_VERSION,
                &texture_cache, &blob) != 0) {
            perror("Fury packed texture cache invalidation");
            mygpu_submission_texture_cache_destroy(&texture_cache);
            return 1;
        }
        if (blob.texture_cache_hit ||
            blob.texture_signature == cached_signature ||
            texture_cache.signature != blob.texture_signature) {
            fprintf(stderr, "packed texture cache was not invalidated\n");
            mygpu_submission_blob_destroy(&blob);
            mygpu_submission_texture_cache_destroy(&texture_cache);
            return 1;
        }
        mygpu_submission_blob_destroy(&blob);
        mygpu_submission_texture_cache_destroy(&texture_cache);
        texture.generation--;
        model_scene.texture_table_generation--;
    }
    texture.width = 2;
    texture.height = 2;
    texture.mip_pixels[0] = texels;

    {
        const size_t skin_pixel_count = 1024u * 672u;
        uint32_t *skin_texels = malloc(skin_pixel_count * sizeof(*skin_texels));

        if (!skin_texels) {
            perror("allocate 1024x672 Fury texture fixture");
            return 1;
        }
        for (size_t i = 0; i < skin_pixel_count; ++i) {
            skin_texels[i] = 0xff5a3c1eu;
        }
        texture.width = 1024;
        texture.height = 672;
        texture.mip_pixels[0] = skin_texels;
        if (mygpu_build_relocatable_submission_scaled_for_version(
                &model_scene, 2u,
                MYGPU_RASTER_SETUP_CACHE_WAITER_FIX_CLOCK_VERSION,
                &blob) != 0 ||
            get_u16_le(blob.texture_descriptors + 8u) != 1024u ||
            get_u16_le(blob.texture_descriptors + 10u) != 1024u ||
            blob.texture_size != 5592512u) {
            fprintf(stderr,
                    "default 1024x672 skin did not become a valid Fury "
                    "1024x1024 resource\n");
            mygpu_submission_blob_destroy(&blob);
            free(skin_texels);
            return 1;
        }
        mygpu_submission_blob_destroy(&blob);
        free(skin_texels);
        texture.width = 2;
        texture.height = 2;
        texture.mip_pixels[0] = texels;
    }

    errno = 0;
    if (mygpu_build_relocatable_submission_scaled_for_version(
            &scene, 1u,
            MYGPU_RASTER_FURY_GEOMETRY_ONLY_CLOCK_VERSION, &blob) == 0) {
        fprintf(stderr,
                "Fury geometry-only ABI accepted a screen-space submission\n");
        mygpu_submission_blob_destroy(&blob);
        return 1;
    }
    if (errno != EOPNOTSUPP) {
        fprintf(stderr,
                "Fury geometry-only ABI returned errno=%d, expected %d\n",
                errno, EOPNOTSUPP);
        return 1;
    }

    if (mygpu_build_relocatable_submission_scaled(&scene, 2u, &blob) != 0) {
        perror("scaled mygpu_build_relocatable_submission");
        return 1;
    }
    if ((int16_t)(get_u32_le(blob.vertices) & 0xffffu) != 4 ||
        (int16_t)(get_u32_le(blob.vertices) >> 16) != 4 ||
        (int16_t)(get_u32_le(blob.vertices + 16u) & 0xffffu) != 48 ||
        (int16_t)(get_u32_le(blob.vertices + 16u) >> 16) != 4) {
        fprintf(stderr, "screen-space render scale was not applied\n");
        mygpu_submission_blob_destroy(&blob);
        return 1;
    }
    mygpu_submission_blob_destroy(&blob);

    if (mygpu_build_relocatable_submission(&model_scene, &blob) != 0) {
        perror("model-space mygpu_build_relocatable_submission");
        return 1;
    }
    if (blob.vertex_size != 4u * sizeof(struct mygpu_model_vertex) ||
        blob.index_size != sizeof(struct mygpu_draw_arrays) ||
        (int32_t)get_u32_le(blob.vertices + 12) != 0 ||
        (int32_t)get_u32_le(blob.vertices + 32 + 12) != 32768 ||
        (int32_t)get_u32_le(blob.vertices + 64 + 16) != 32768 ||
        get_u32_le(blob.vertices + 64 + 20) != 0xffffffffu ||
        get_u32_le(blob.vertices + 64 + 24) !=
            MYGPU_PRIMITIVE_FLAG_TEXTURE0 ||
        get_u32_le(blob.indices + 12) != TEST_PIPELINE_STATE ||
        get_u32_le(blob.indices + 96) != 8192u ||
        get_u32_le(blob.indices + 100) != 57344u ||
        validate_relocatable_commands(
            &blob, sizeof(struct mygpu_model_vertex),
            MYGPU_VERTEX_MODEL_XYZ_Q16_16, 1,
            MYGPU_INDEX_DRAW_ARRAYS_V1, 6) != 0) {
        mygpu_submission_blob_destroy(&blob);
        return 1;
    }
    mygpu_submission_blob_destroy(&blob);

    if (mygpu_build_relocatable_submission_scaled_for_version(
            &model_scene, 1u,
            MYGPU_RASTER_FURY_GEOMETRY_ONLY_CLOCK_VERSION, &blob) != 0) {
        perror("Fury geometry-only model-space submission");
        return 1;
    }
    if (validate_relocatable_commands(
            &blob, sizeof(struct mygpu_model_vertex),
            MYGPU_VERTEX_MODEL_XYZ_Q16_16, 1,
            MYGPU_INDEX_DRAW_ARRAYS_V1, 6) != 0) {
        mygpu_submission_blob_destroy(&blob);
        return 1;
    }
    mygpu_submission_blob_destroy(&blob);

    if (mygpu_build_relocatable_submission_scaled(
            &model_scene, 2u, &blob) != 0) {
        perror("scaled model-space mygpu_build_relocatable_submission");
        return 1;
    }
    if ((int32_t)get_u32_le(blob.indices + 80u) != 0 ||
        (int32_t)get_u32_le(blob.indices + 84u) != 0 ||
        (int32_t)get_u32_le(blob.indices + 88u) !=
            MYGPU_DEFAULT_WIDTH / 2 ||
        (int32_t)get_u32_le(blob.indices + 92u) !=
            MYGPU_DEFAULT_HEIGHT / 2) {
        fprintf(stderr, "model-space viewport render scale was not applied\n");
        mygpu_submission_blob_destroy(&blob);
        return 1;
    }
    mygpu_submission_blob_destroy(&blob);

    for (uint32_t i = 0; i < 256u; ++i) {
        indexed_palette[i] = 0xff000000u | (i << 16) |
                             ((255u - i) << 8) | (i ^ 0x55u);
    }
    texture.format = MYGPU_TEXTURE_INDEX8_TILED_4X4;
    texture.palette_key = 0x1234u;
    texture.palette = indexed_palette;
    texture.mip_indices[0] = indexed_texels;
    if (mygpu_build_relocatable_submission(&model_scene, &blob) != 0) {
        perror("INDEX8 mygpu_build_relocatable_submission");
        return 1;
    }
    {
        uint64_t resource_offset = get_u64_le(blob.texture_descriptors);
        uint32_t descriptor_tail =
            get_u32_le(blob.texture_descriptors + 12u);

        if (blob.texture_descriptor_size != 16u ||
            resource_offset > blob.texture_size ||
            blob.texture_size - resource_offset < 1040u ||
            (descriptor_tail >> 16) != 0x9234u ||
            get_u32_le(blob.texture_data + resource_offset) !=
                indexed_palette[0] ||
            get_u32_le(blob.texture_data + resource_offset + 4u) !=
                indexed_palette[1] ||
            blob.texture_data[resource_offset + 1024u] != 0u ||
            blob.texture_data[resource_offset + 1025u] != 1u ||
            blob.texture_data[resource_offset + 1028u] != 2u ||
            blob.texture_data[resource_offset + 1029u] != 3u) {
            fprintf(stderr, "invalid native INDEX8 texture payload\n");
            mygpu_submission_blob_destroy(&blob);
            return 1;
        }
    }
    mygpu_submission_blob_destroy(&blob);

    primitive.i2 = 3;
    errno = 0;
    if (mygpu_build_relocatable_submission(&scene, &blob) == 0 ||
        errno != EINVAL) {
        fprintf(stderr, "invalid index was not rejected\n");
        mygpu_submission_blob_destroy(&blob);
        return 1;
    }

    if (test_native_render_sizes() != 0) return 1;
    printf("PASS legacy/model scaled DRM submissions and native INDEX8 payload are relocatable\n");
    return 0;
}
