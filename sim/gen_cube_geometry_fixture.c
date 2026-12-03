#include "mygpu.h"
#include "mygpu_cmd.h"
#include "mygpu_geometry_trace.h"

#include <errno.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FIXTURE_VERTEX_BASE 0x1000u
#define FIXTURE_DRAW_BASE 0x4000u
#define FIXTURE_RENDER_SCALE 2u
#define FIXTURE_WIDTH (MYGPU_DEFAULT_WIDTH / FIXTURE_RENDER_SCALE)
#define FIXTURE_HEIGHT (MYGPU_DEFAULT_HEIGHT / FIXTURE_RENDER_SCALE)
#define FIXTURE_TRIANGLES 12u
#define SEQUENCE_RENDER_SCALE 2u
#define SEQUENCE_VIEWPORT_DIVISOR 4u
#define SEQUENCE_FRAME_SLOT_BYTES 0x1000u
#define SEQUENCE_DRAW_OFFSET_BYTES 0x0800u
#define SEQUENCE_PHASE_STEP 3u
#define SEQUENCE_MAX_FRAMES 256u

static void put_u64_le(uint8_t *dst, uint64_t value)
{
    for (unsigned i = 0; i < 8u; ++i) {
        dst[i] = (uint8_t)(value >> (i * 8u));
    }
}

static int write_hex_word(FILE *file, const uint8_t *bytes, size_t size)
{
    uint8_t padded[32] = {0};

    if (!file || !bytes || size > sizeof(padded)) {
        errno = EINVAL;
        return -1;
    }
    memcpy(padded, bytes, size);
    for (size_t i = sizeof(padded); i > 0; --i) {
        if (fprintf(file, "%02x", padded[i - 1u]) < 0) {
            return -1;
        }
    }
    return fputc('\n', file) == EOF ? -1 : 0;
}

static int write_memory_region(FILE *file, uint32_t byte_address,
                               const uint8_t *data, size_t size)
{
    uint8_t beat[16];

    if (!file || !data || (byte_address & 15u)) {
        errno = EINVAL;
        return -1;
    }
    if (fprintf(file, "@%x\n", byte_address >> 4) < 0) {
        return -1;
    }
    for (size_t offset = 0; offset < size; offset += sizeof(beat)) {
        size_t remaining = size - offset;
        size_t count = remaining < sizeof(beat) ? remaining : sizeof(beat);

        memset(beat, 0, sizeof(beat));
        memcpy(beat, data + offset, count);
        for (size_t i = sizeof(beat); i > 0; --i) {
            if (fprintf(file, "%02x", beat[i - 1u]) < 0) {
                return -1;
            }
        }
        if (fputc('\n', file) == EOF) {
            return -1;
        }
    }
    return 0;
}

static int write_fixture_memory(const char *path,
                                const struct mygpu_submission_blob *blob)
{
    FILE *file = fopen(path, "w");

    if (!file) {
        return -1;
    }
    if (write_memory_region(file, FIXTURE_VERTEX_BASE, blob->vertices,
                            blob->vertex_size) != 0 ||
        write_memory_region(file, FIXTURE_DRAW_BASE, blob->indices,
                            blob->index_size) != 0) {
        int saved_errno = errno ? errno : EIO;

        (void)fclose(file);
        errno = saved_errno;
        return -1;
    }
    if (fclose(file) != 0) {
        return -1;
    }
    return 0;
}

static int write_header_token(FILE *file,
                              const struct mygpu_geometry_triangle *triangle,
                              uint32_t source_triangle)
{
    uint8_t token[32] = {0};
    uint64_t low = triangle->primitive.color |
        ((uint64_t)(triangle->primitive.pipeline_state & 0x007fffffu) << 32);
    uint64_t next = (uint64_t)source_triangle << 4;

    if (triangle->primitive.flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) {
        uint32_t texture_index =
            (triangle->primitive.flags &
             MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK) >>
            MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;

        low |= 1ull << 55;
        low |= (uint64_t)(texture_index & 0xffu) << 56;
        next |= (uint64_t)(texture_index >> 8);
    }
    put_u64_le(token, low);
    put_u64_le(token + 8, next);
    return write_hex_word(file, token, sizeof(token));
}

static int write_vertex_token(FILE *file,
                              const struct mygpu_geometry_vertex *vertex)
{
    uint8_t token[32] = {0};
    uint64_t xy_z = (uint16_t)vertex->x |
        ((uint64_t)(uint16_t)vertex->y << 16) |
        ((uint64_t)(uint32_t)vertex->z << 32);
    uint64_t uv = (uint32_t)vertex->u_over_w |
        ((uint64_t)(uint32_t)vertex->v_over_w << 32);
    uint64_t iw_color = (uint32_t)vertex->inv_w |
        ((uint64_t)vertex->color << 32);

    put_u64_le(token, xy_z);
    put_u64_le(token + 8, uv);
    put_u64_le(token + 16, iw_color);
    return write_hex_word(file, token, sizeof(token));
}

static int write_expected_tokens(const char *trace_path,
                                 const char *token_path)
{
    struct mygpu_geometry_trace_header header;
    struct mygpu_geometry_triangle triangle;
    FILE *trace = NULL;
    FILE *tokens = NULL;
    int rc = -1;

    trace = fopen(trace_path, "rb");
    if (!trace || fread(&header, sizeof(header), 1, trace) != 1 ||
        header.magic != MYGPU_GEOMETRY_TRACE_MAGIC ||
        header.version != MYGPU_GEOMETRY_TRACE_VERSION ||
        header.header_size != sizeof(header) ||
        header.record_size != sizeof(triangle) ||
        header.triangle_count != FIXTURE_TRIANGLES) {
        errno = EPROTO;
        goto out;
    }
    tokens = fopen(token_path, "w");
    if (!tokens) {
        goto out;
    }
    for (uint32_t i = 0; i < header.triangle_count; ++i) {
        if (fread(&triangle, sizeof(triangle), 1, trace) != 1 ||
            write_header_token(tokens, &triangle, i) != 0) {
            goto out;
        }
        for (unsigned vertex = 0; vertex < 3u; ++vertex) {
            if (write_vertex_token(tokens, &triangle.vertices[vertex]) != 0) {
                goto out;
            }
        }
    }
    rc = 0;
out:
    if (tokens && fclose(tokens) != 0) {
        rc = -1;
    }
    if (trace && fclose(trace) != 0) {
        rc = -1;
    }
    return rc;
}

static int generate_reference_trace(const char *path,
                                    struct mygpu_hw_scene *scene)
{
    struct mygpu_pipeline *pipeline = NULL;
    struct mygpu_framebuffer framebuffer = {0};
    uint32_t *pixels = NULL;
    int rc = -1;

    for (uint32_t i = 0; i < scene->draw_count; ++i) {
        scene->draws[i].viewport_x /= (int32_t)FIXTURE_RENDER_SCALE;
        scene->draws[i].viewport_y /= (int32_t)FIXTURE_RENDER_SCALE;
        scene->draws[i].viewport_width /= (int32_t)FIXTURE_RENDER_SCALE;
        scene->draws[i].viewport_height /= (int32_t)FIXTURE_RENDER_SCALE;
    }

    pixels = calloc((size_t)FIXTURE_WIDTH * FIXTURE_HEIGHT, sizeof(*pixels));
    pipeline = mygpu_pipeline_create(FIXTURE_WIDTH, FIXTURE_HEIGHT);
    if (!pixels || !pipeline) {
        goto out;
    }
    framebuffer.pixels = pixels;
    framebuffer.stride = FIXTURE_WIDTH * sizeof(*pixels);
    framebuffer.width = FIXTURE_WIDTH;
    framebuffer.height = FIXTURE_HEIGHT;
    mygpu_pipeline_bind_framebuffer(pipeline, &framebuffer);
    if (mygpu_pipeline_begin_geometry_trace(pipeline, path) != 0 ||
        mygpu_pipeline_render_scene(pipeline, scene) != 0 ||
        mygpu_pipeline_end_geometry_trace(pipeline) != 0) {
        goto out;
    }
    rc = 0;
out:
    mygpu_pipeline_destroy(pipeline);
    free(pixels);
    return rc;
}

static int build_cube_submission(float angle, unsigned render_scale,
                                 unsigned viewport_divisor,
                                 struct mygpu_hw_scene *scene,
                                 struct mygpu_submission_blob *blob)
{
    struct mygpu_pipeline *pipeline = NULL;
    int rc = -1;

    mygpu_hw_scene_init(scene);
    memset(blob, 0, sizeof(*blob));
    pipeline = mygpu_pipeline_create(MYGPU_DEFAULT_WIDTH,
                                     MYGPU_DEFAULT_HEIGHT);
    if (!pipeline || mygpu_pipeline_begin_scene_capture(pipeline, scene) != 0) {
        goto out;
    }
    mygpu_draw_demo_cube(pipeline, angle);
    if (mygpu_pipeline_end_scene_capture(pipeline) != 0 ||
        !scene->model_space || scene->vertex_count != 36u ||
        scene->draw_count != 1u ||
        scene->triangle_count != FIXTURE_TRIANGLES) {
        errno = EPROTO;
        goto out;
    }
    if (viewport_divisor == 0u) {
        errno = EINVAL;
        goto out;
    }
    for (uint32_t i = 0; i < scene->draw_count; ++i) {
        scene->draws[i].viewport_x /= (int32_t)viewport_divisor;
        scene->draws[i].viewport_y /= (int32_t)viewport_divisor;
        scene->draws[i].viewport_width /= (int32_t)viewport_divisor;
        scene->draws[i].viewport_height /= (int32_t)viewport_divisor;
    }
    if (mygpu_build_relocatable_submission_scaled_for_version(
            scene, render_scale,
            MYGPU_RASTER_FURY_FAULT_SYNDROME_CLOCK_VERSION, blob) != 0 ||
        blob->vertex_size != 36u * sizeof(struct mygpu_model_vertex) ||
        blob->index_size != sizeof(struct mygpu_draw_arrays)) {
        goto out;
    }
    rc = 0;
out:
    mygpu_pipeline_destroy(pipeline);
    return rc;
}

static int write_sequence_memory(const char *path, unsigned frame_count)
{
    FILE *file = NULL;
    int rc = -1;

    if (frame_count == 0u || frame_count > SEQUENCE_MAX_FRAMES) {
        errno = EINVAL;
        return -1;
    }
    file = fopen(path, "w");
    if (!file) {
        return -1;
    }

    for (unsigned frame = 0; frame < frame_count; ++frame) {
        struct mygpu_hw_scene scene;
        struct mygpu_submission_blob blob;
        unsigned phase = (frame * SEQUENCE_PHASE_STEP) & 0xffu;
        float angle = ((float)phase / 256.0f) * 360.0f;
        uint32_t frame_base = frame * SEQUENCE_FRAME_SLOT_BYTES;

        if (build_cube_submission(angle, SEQUENCE_RENDER_SCALE,
                                  SEQUENCE_VIEWPORT_DIVISOR,
                                  &scene, &blob) != 0 ||
            blob.vertex_size > SEQUENCE_DRAW_OFFSET_BYTES ||
            SEQUENCE_DRAW_OFFSET_BYTES + blob.index_size >
                SEQUENCE_FRAME_SLOT_BYTES) {
            goto frame_out;
        }
        if (write_memory_region(file, frame_base, blob.vertices,
                                blob.vertex_size) != 0 ||
            write_memory_region(file,
                                frame_base + SEQUENCE_DRAW_OFFSET_BYTES,
                                blob.indices, blob.index_size) != 0) {
            goto frame_out;
        }

        mygpu_submission_blob_destroy(&blob);
        mygpu_hw_scene_destroy(&scene);
        continue;

frame_out:
        mygpu_submission_blob_destroy(&blob);
        mygpu_hw_scene_destroy(&scene);
        goto out;
    }

    rc = 0;
out:
    if (fclose(file) != 0) {
        rc = -1;
    }
    if (rc == 0) {
        printf("cube sequence fixture: frames=%u phase_step=%u viewport=%ux%u\n",
               frame_count, SEQUENCE_PHASE_STEP,
               MYGPU_DEFAULT_WIDTH /
                   (SEQUENCE_RENDER_SCALE * SEQUENCE_VIEWPORT_DIVISOR),
               MYGPU_DEFAULT_HEIGHT /
                   (SEQUENCE_RENDER_SCALE * SEQUENCE_VIEWPORT_DIVISOR));
    }
    return rc;
}

int main(int argc, char **argv)
{
    struct mygpu_hw_scene scene;
    struct mygpu_submission_blob blob;
    char *end = NULL;
    float angle;
    int rc = 1;

    if (argc == 4 && strcmp(argv[1], "--sequence") == 0) {
        char *count_end = NULL;
        unsigned long count;

        errno = 0;
        count = strtoul(argv[3], &count_end, 0);
        if (errno || count_end == argv[3] || *count_end != '\0' ||
            count > SEQUENCE_MAX_FRAMES ||
            write_sequence_memory(argv[2], (unsigned)count) != 0) {
            fprintf(stderr, "cube sequence generation failed: %s\n",
                    strerror(errno ? errno : EIO));
            return 1;
        }
        return 0;
    }

    if (argc != 5) {
        fprintf(stderr,
                "usage: %s MEMORY.mem EXPECTED.mem REFERENCE.ggeo ANGLE\n"
                "       %s --sequence MEMORY.mem FRAME_COUNT\n",
                argv[0], argv[0]);
        return 2;
    }
    errno = 0;
    angle = strtof(argv[4], &end);
    if (errno || end == argv[4] || *end != '\0') {
        fprintf(stderr, "invalid cube angle: %s\n", argv[4]);
        return 2;
    }

    if (build_cube_submission(angle, FIXTURE_RENDER_SCALE, 1u,
                              &scene, &blob) != 0) {
        goto out;
    }
    if (write_fixture_memory(argv[1], &blob) != 0 ||
        generate_reference_trace(argv[3], &scene) != 0 ||
        write_expected_tokens(argv[3], argv[2]) != 0) {
        goto out;
    }

    printf("cube fixture: angle=%.5f vertices=%u draws=%u triangles=%u viewport=%ux%u\n",
           angle, scene.vertex_count, scene.draw_count, scene.triangle_count,
           FIXTURE_WIDTH, FIXTURE_HEIGHT);
    rc = 0;
out:
    if (rc != 0) {
        fprintf(stderr, "cube fixture generation failed: %s\n",
                strerror(errno ? errno : EIO));
    }
    mygpu_submission_blob_destroy(&blob);
    mygpu_hw_scene_destroy(&scene);
    return rc;
}
