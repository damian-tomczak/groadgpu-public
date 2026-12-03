#include "groad_trace.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define COMMAND_BASE UINT64_C(0x08000000)
#define VERTEX_BASE UINT64_C(0x10000000)
#define DRAW_BASE UINT64_C(0x11000000)
#define FRAMEBUFFER_BASE UINT64_C(0x90000000)
#define PRESENT_BASE UINT64_C(0x93000000)
#define DESCRIPTOR_BASE UINT64_C(0x92000000)
#define TEXTURE_BASE UINT64_C(0x98000000)
#define PROFILE_RASTER_VERSION UINT32_C(0x000f00a2)

static uint32_t read32(const uint8_t *data)
{
    return (uint32_t)data[0] | ((uint32_t)data[1] << 8) |
        ((uint32_t)data[2] << 16) | ((uint32_t)data[3] << 24);
}

static uint64_t read64(const uint8_t *data)
{
    return read32(data) | ((uint64_t)read32(data + 4) << 32);
}

static void write32(uint8_t *data, uint32_t value)
{
    for (unsigned i = 0; i < 4; ++i)
        data[i] = (uint8_t)(value >> (8 * i));
}

static void write64(uint8_t *data, uint64_t value)
{
    write32(data, (uint32_t)value);
    write32(data + 4, (uint32_t)(value >> 32));
}

static int write_memory(const char *path, const uint8_t *data, size_t size)
{
    FILE *file = fopen(path, "w");
    if (!file)
        return -1;
    for (size_t offset = 0; offset < size; offset += 16) {
        for (size_t byte = 16; byte > 0; --byte) {
            size_t index = offset + byte - 1;
            if (fprintf(file, "%02x", index < size ? data[index] : 0) < 0) {
                fclose(file);
                return -1;
            }
        }
        if (fputc('\n', file) == EOF) {
            fclose(file);
            return -1;
        }
    }
    return fclose(file);
}

static int relocate_commands(struct mygpu_submission_blob *blob,
                             uint32_t width, uint32_t height)
{
    size_t offset = sizeof(struct mygpu_cmd_buffer_header);
    unsigned draws = 0;
    uint32_t padded_height = (height + 15u) & ~15u;

    if (read32(blob->command) != MYGPU_CMD_MAGIC ||
        read32(blob->command + 4) != MYGPU_CMD_ABI_VERSION ||
        read32(blob->command + 8) != blob->command_size)
        return -1;
    while (offset < blob->command_size) {
        uint8_t *command = blob->command + offset;
        uint32_t type = read32(command);
        uint32_t size = read32(command + 4);
        if (size < 16 || (size & 15u) || size > blob->command_size - offset)
            return -1;
        switch (type) {
        case MYGPU_CMD_SET_FRAMEBUFFER:
            write64(command + 8, FRAMEBUFFER_BASE);
            write32(command + 16, width);
            write32(command + 20, padded_height);
            write32(command + 24, width * 4);
            break;
        case MYGPU_CMD_SET_PRESENT_TARGET:
            write64(command + 8, PRESENT_BASE);
            write32(command + 16, width);
            write32(command + 20, height);
            write32(command + 24, width * 4);
            break;
        case MYGPU_CMD_BIND_VERTEX_BUFFER:
            write64(command + 8, VERTEX_BASE);
            break;
        case MYGPU_CMD_BIND_INDEX_BUFFER:
            write64(command + 8, DRAW_BASE);
            break;
        case MYGPU_CMD_BIND_TEXTURE_TABLE:
            write64(command + 8, DESCRIPTOR_BASE);
            break;
        case MYGPU_CMD_DRAW_INDEXED:
            ++draws;
            break;
        case MYGPU_CMD_CLEAR_COLOR:
        case MYGPU_CMD_END:
            break;
        default:
            return -1;
        }
        offset += size;
    }
    return offset == blob->command_size && draws == 1 ? 0 : -1;
}

int main(int argc, char **argv)
{
    struct groad_trace *trace = NULL;
    struct groad_trace_info info;
    struct mygpu_submission_blob blob = {0};
    FILE *config = NULL, *metadata = NULL;
    int result = 1;

    if (argc != 2) {
        fprintf(stderr, "Usage: %s preserved.gtrace\n", argv[0]);
        return 2;
    }
    if (groad_trace_load(argv[1], &trace) || groad_trace_get_info(trace, &info))
        goto out;
    const struct mygpu_hw_scene *scene = groad_trace_get_scene(trace);
    if (info.width != 640 || info.height != 360 || !scene->model_space ||
        !scene->texture_enabled || info.draw_count == 0 ||
        mygpu_build_relocatable_submission_scaled_for_version(
            scene, 1, PROFILE_RASTER_VERSION, &blob))
        goto out;
    if (relocate_commands(&blob, info.width, info.height))
        goto out;
    if (blob.texture_descriptor_size != (size_t)info.texture_count * 16)
        goto out;
    for (size_t offset = 0; offset < blob.texture_descriptor_size; offset += 16)
        write64(blob.texture_descriptors + offset,
                read64(blob.texture_descriptors + offset) + TEXTURE_BASE);

    if (write_memory("profile_commands.mem", blob.command, blob.command_size) ||
        write_memory("profile_vertices.mem", blob.vertices, blob.vertex_size) ||
        write_memory("profile_draws.mem", blob.indices, blob.index_size) ||
        write_memory("profile_descriptors.mem", blob.texture_descriptors,
                     blob.texture_descriptor_size) ||
        write_memory("profile_textures.mem", blob.texture_data, blob.texture_size))
        goto out;
    config = fopen("profile_fixture.svh", "w");
    metadata = fopen("fixture.json", "w");
    if (!config || !metadata)
        goto out;
    fprintf(config,
            "`define PROFILE_COMMAND_BYTES %zu\n"
            "`define PROFILE_COMMAND_WORDS %zu\n"
            "`define PROFILE_VERTEX_WORDS %zu\n"
            "`define PROFILE_DRAW_WORDS %zu\n"
            "`define PROFILE_DESCRIPTOR_WORDS %zu\n"
            "`define PROFILE_TEXTURE_WORDS %zu\n"
            "`define PROFILE_VERTEX_COUNT %u\n"
            "`define PROFILE_DRAW_COUNT %u\n"
            "`define PROFILE_SOURCE_TRIANGLES %u\n",
            blob.command_size, (blob.command_size + 15) / 16,
            (blob.vertex_size + 15) / 16, (blob.index_size + 15) / 16,
            (blob.texture_descriptor_size + 15) / 16,
            (blob.texture_size + 15) / 16, info.vertex_count,
            info.draw_count, info.triangle_count);
    fprintf(metadata,
            "{\n  \"trace_body_hash\": \"%016" PRIx64 "\",\n"
            "  \"geometry\": [640, 360],\n  \"render_scale\": 1,\n"
            "  \"raster_version\": %u,\n  \"vertices\": %u,\n"
            "  \"source_triangles\": %u,\n  \"draws\": %u,\n"
            "  \"textures\": %u,\n  \"command_bytes\": %zu,\n"
            "  \"vertex_bytes\": %zu,\n  \"draw_bytes\": %zu,\n"
            "  \"descriptor_bytes\": %zu,\n  \"texture_bytes\": %zu,\n"
            "  \"command_base\": %" PRIu64 ",\n"
            "  \"vertex_base\": %" PRIu64 ",\n"
            "  \"draw_base\": %" PRIu64 ",\n"
            "  \"framebuffer_base\": %" PRIu64 ",\n"
            "  \"present_base\": %" PRIu64 ",\n"
            "  \"descriptor_base\": %" PRIu64 ",\n"
            "  \"texture_base\": %" PRIu64 "\n}\n",
            info.body_hash, PROFILE_RASTER_VERSION, info.vertex_count,
            info.triangle_count, info.draw_count, info.texture_count,
            blob.command_size, blob.vertex_size, blob.index_size,
            blob.texture_descriptor_size, blob.texture_size, COMMAND_BASE,
            VERTEX_BASE, DRAW_BASE, FRAMEBUFFER_BASE, PRESENT_BASE,
            DESCRIPTOR_BASE, TEXTURE_BASE);
    if (ferror(config) || ferror(metadata))
        goto out;
    result = 0;
    printf("Trace profile fixture: %u draws, %u source triangles, %u vertices, "
           "%u textures, %zu texture bytes, complete 640x360\n",
           info.draw_count, info.triangle_count, info.vertex_count,
           info.texture_count, blob.texture_size);
out:
    if (config && fclose(config)) result = 1;
    if (metadata && fclose(metadata)) result = 1;
    mygpu_submission_blob_destroy(&blob);
    groad_trace_destroy(trace);
    if (result)
        fprintf(stderr, "Trace profile fixture failed: %s\n",
                strerror(errno ? errno : EPROTO));
    return result;
}
