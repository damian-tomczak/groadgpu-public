#include "groad_trace.h"
#include "mygpu_cmd.h"
#include "mygpu_geometry_trace.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void hex_words(FILE *f, const unsigned char *data, size_t size,
                      size_t word_size)
{
    for (size_t i = 0; i < size; i += word_size) {
        for (size_t b = word_size; b-- > 0;)
            fprintf(f, "%02x", i + b < size ? data[i + b] : 0);
        fputc('\n', f);
    }
}

/* Assets remain in generated, ignored fixtures. Use production GTRACE parsing
 * and Fury resource packing; GGEO supplies the actual post-clip geometry. */
int main(int argc, char **argv)
{
    struct groad_trace *trace = NULL;
    struct groad_trace_info info;
    struct mygpu_submission_blob blob = {0};
    struct mygpu_geometry_trace_header header;
    struct mygpu_geometry_triangle *triangles = NULL;
    FILE *g = NULL, *mem = NULL, *desc = NULL, *geom = NULL, *json = NULL, *stream = NULL;
    int failed = 1;
    const unsigned selected[] = {9, 112};
    if (argc != 3) {
        fprintf(stderr, "usage: %s TRACE FPGA.ggeo (outputs in current directory)\n", argv[0]);
        return 2;
    }
    if (groad_trace_load(argv[1], &trace) || groad_trace_get_info(trace, &info) ||
        info.body_hash != UINT64_C(0xbb8f219e6c5cb8a4)) {
        fprintf(stderr, "Expected preserved Quake trace bb8f219e6c5cb8a4\n");
        goto out;
    }
    g = fopen(argv[2], "rb");
    if (!g || fread(&header, sizeof(header), 1, g) != 1 ||
        header.magic != MYGPU_GEOMETRY_TRACE_MAGIC || header.version != 3 ||
        header.header_size != sizeof(header) ||
        header.record_size != sizeof(*triangles) || header.triangle_count != 391 ||
        header.render_width != 640 || header.render_height != 360 ||
        header.backend != MYGPU_GEOMETRY_TRACE_FPGA) {
        fprintf(stderr, "Expected captured FPGA GGEO v3, 391 triangles, 640x360\n");
        goto out;
    }
    triangles = calloc(header.triangle_count, sizeof(*triangles));
    if (!triangles || fread(triangles, sizeof(*triangles), header.triangle_count, g)
            != header.triangle_count || fgetc(g) != EOF) goto out;
    uint64_t hash = UINT64_C(1469598103934665603);
    for (size_t i = 0; i < header.triangle_count * sizeof(*triangles); ++i)
        hash = (hash ^ ((unsigned char *)triangles)[i]) * UINT64_C(1099511628211);
    if (hash != header.payload_hash) {
        fprintf(stderr, "GGEO payload hash mismatch\n");
        goto out;
    }
    if (hash != UINT64_C(0xb8c452a450b5912d)) {
        fprintf(stderr, "Expected preserved FPGA GGEO b8c452a450b5912d, got %016" PRIx64 "\n", hash);
        goto out;
    }
    const struct mygpu_hw_scene *scene = groad_trace_get_scene(trace);
    if (mygpu_build_relocatable_submission_scaled_for_version(
            scene, 2, 0x000f0096, &blob)) goto out;
    if (blob.texture_size > 1024 * 1024 || scene->texture_resource_count != 12)
        goto out;
    mem = fopen("pair_textures.mem", "w");
    desc = fopen("pair_descriptors.mem", "w");
    geom = fopen("pair_geometry.mem", "w");
    json = fopen("pair_reference.json", "w");
    stream = fopen("scene_geometry.mem", "w");
    if (!mem || !desc || !geom || !json || !stream) goto out;
    for (unsigned i = 0; i < header.triangle_count; ++i) {
        const struct mygpu_geometry_triangle *t = &triangles[i];
        unsigned slot = (t->primitive.flags >> MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT) & 4095;
        uint32_t token[8] = {t->primitive.color,
            (t->primitive.pipeline_state & 0x7fffff) |
            ((t->primitive.flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) ? 1u << 23 : 0) |
            ((slot & 255) << 24), slot >> 8, 0, 0, 0, 0, 0};
        hex_words(stream, (const unsigned char *)token, sizeof(token), 32);
        hex_words(stream, (const unsigned char *)t->vertices, sizeof(t->vertices), 32);
    }
    hex_words(mem, blob.texture_data, blob.texture_size, 16);
    for (unsigned i = 0; i < scene->texture_resource_count; ++i) {
        unsigned char *d = blob.texture_descriptors + 16 * i;
        uint64_t offset;
        memcpy(&offset, d, 8);
        offset += UINT64_C(0x98000000);
        memcpy(d, &offset, 8);
    }
    hex_words(desc, blob.texture_descriptors, blob.texture_descriptor_size, 16);
    for (unsigned p = 0; p < 2; ++p) {
        const struct mygpu_geometry_triangle *t = &triangles[selected[p]];
        unsigned char primitive[32] = {0};
        memcpy(primitive, &t->primitive, sizeof(t->primitive));
        hex_words(geom, primitive, sizeof(primitive), 32);
        hex_words(geom, (const unsigned char *)t->vertices, sizeof(t->vertices), 32);
    }
    fprintf(json, "{\"trace_hash\":\"%016" PRIx64 "\",\"geometry_hash\":\"%016" PRIx64
            "\",\"texture_bytes\":%zu,\"clear\":%u,\"triangles\":[",
            info.body_hash, hash, blob.texture_size, scene->clear_color);
    for (unsigned p = 0; p < 2; ++p) {
        const struct mygpu_geometry_triangle *t = &triangles[selected[p]];
        fprintf(json, "%s{\"id\":%u,\"state\":%u,\"flags\":%u,\"vertices\":[",
                p ? "," : "", selected[p], t->primitive.pipeline_state, t->primitive.flags);
        for (unsigned v = 0; v < 3; ++v) {
            const struct mygpu_geometry_vertex *a = &t->vertices[v];
            fprintf(json, "%s[%d,%d,%d,%d,%d,%d,%u]", v ? "," : "",
                    a->x, a->y, a->z, a->u_over_w, a->v_over_w, a->inv_w, a->color);
        }
        fprintf(json, "]}");
    }
    fprintf(json, "],\"textures\":[");
    for (unsigned i = 0; i < scene->texture_resource_count; ++i) {
        const struct mygpu_hw_texture_resource *t = &scene->texture_resources[i];
        fprintf(json, "%s{\"width\":%u,\"height\":%u,\"format\":%u,\"min\":%u,"
                "\"mag\":%u,\"wrap_s\":%u,\"wrap_t\":%u,\"levels\":[",
                i ? "," : "", t->width, t->height, t->format, t->min_filter,
                t->mag_filter, t->wrap_s, t->wrap_t);
        unsigned w = t->width, h = t->height;
        for (unsigned level = 0; level < t->mip_level_count; ++level) {
            fprintf(json, "%s[", level ? "," : "");
            for (unsigned pixel = 0; pixel < w * h; ++pixel) {
                uint32_t color = t->format == MYGPU_TEXTURE_INDEX8_TILED_4X4 ?
                    t->palette[t->mip_indices[level][pixel]] : t->mip_pixels[level][pixel];
                fprintf(json, "%s%u", pixel ? "," : "", color);
            }
            fprintf(json, "]");
            w = w > 1 ? w / 2 : 1; h = h > 1 ? h / 2 : 1;
        }
        fprintf(json, "]}");
        printf("Texture %u: %ux%u format=%u mip_count=%u min=%u mag=%u wrap=%u/%u\n",
               i, t->width, t->height, t->format, t->mip_level_count,
               t->min_filter, t->mag_filter, t->wrap_s, t->wrap_t);
    }
    fprintf(json, "]}\n");
    failed = ferror(mem) || ferror(desc) || ferror(geom) || ferror(json) || ferror(stream);
out:
    if (g) fclose(g);
    if (mem) failed |= fclose(mem) != 0;
    if (desc) failed |= fclose(desc) != 0;
    if (geom) failed |= fclose(geom) != 0;
    if (json) failed |= fclose(json) != 0;
    if (stream) failed |= fclose(stream) != 0;
    free(triangles);
    mygpu_submission_blob_destroy(&blob);
    groad_trace_destroy(trace);
    return failed ? 1 : 0;
}
