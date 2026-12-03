#include "groad_trace.h"
#include "mygpu_cmd.h"
#include "mygpu_geometry_trace.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void hex_words(FILE *f, const void *data, size_t size, size_t word)
{
    const unsigned char *bytes = data;
    for (size_t i = 0; i < size; i += word) {
        for (size_t j = word; j-- > 0;)
            fprintf(f, "%02x", bytes[i + j]);
        fputc('\n', f);
    }
}

/* Derive binding order from the captured post-clip frame, and descriptors
 * from the production resource packer, never from the suspect DDR setup. */
int main(int argc, char **argv)
{
    struct groad_trace *trace = NULL;
    struct groad_trace_info info;
    struct mygpu_submission_blob blob = {0};
    struct mygpu_geometry_trace_header header;
    struct mygpu_geometry_triangle *triangles = NULL;
    FILE *input = NULL, *files[5] = {0};
    const char *names[] = {"full-slots.mem", "captured-slots.mem",
        "captured-geometry.mem", "captured-descriptors.mem", "source-triangles.mem"};
    int failed = 1;
    if (argc != 3) {
        fprintf(stderr, "usage: %s preserved.gtrace fpga.ggeo\n", argv[0]);
        return 2;
    }
    if (groad_trace_load(argv[1], &trace) || groad_trace_get_info(trace, &info) ||
        info.body_hash != UINT64_C(0x686f91e0815ff3d5)) {
        fprintf(stderr, "Expected preserved map-start trace 686f91e0815ff3d5\n");
        goto out;
    }
    input = fopen(argv[2], "rb");
    if (!input || fread(&header, sizeof(header), 1, input) != 1 ||
        header.magic != MYGPU_GEOMETRY_TRACE_MAGIC || header.version != 3 ||
        header.header_size != sizeof(header) || header.record_size != sizeof(*triangles) ||
        header.triangle_count != 5381 || header.render_width != 640 ||
        header.render_height != 360 || header.backend != MYGPU_GEOMETRY_TRACE_FPGA)
        goto out;
    triangles = calloc(header.triangle_count, sizeof(*triangles));
    if (!triangles || fread(triangles, sizeof(*triangles), header.triangle_count, input)
            != header.triangle_count || fgetc(input) != EOF) goto out;
    uint64_t hash = UINT64_C(1469598103934665603);
    for (size_t i = 0; i < header.triangle_count * sizeof(*triangles); ++i)
        hash = (hash ^ ((unsigned char *)triangles)[i]) * UINT64_C(1099511628211);
    if (hash != header.payload_hash) goto out;
    const struct mygpu_hw_scene *scene = groad_trace_get_scene(trace);
    if (scene->texture_resource_count != 35 ||
        mygpu_build_relocatable_submission_scaled_for_version(scene, 2, 0x000f0099, &blob) ||
        blob.texture_descriptor_size != 35 * 16) goto out;
    for (unsigned i = 0; i < 5; ++i) {
        files[i] = fopen(names[i], "w");
        if (!files[i]) goto out;
    }
    for (unsigned i = 0; i < 35; ++i) {
        unsigned char *d = blob.texture_descriptors + 16 * i;
        uint64_t offset;
        memcpy(&offset, d, sizeof(offset));
        offset += UINT64_C(0x98000000);
        memcpy(d, &offset, sizeof(offset));
    }
    hex_words(files[3], blob.texture_descriptors, blob.texture_descriptor_size, 16);
    unsigned previous = 4096, run_count = 0, groups = 0, selected = 0;
    for (unsigned i = 0; i < header.triangle_count; ++i) {
        const struct mygpu_geometry_triangle *t = &triangles[i];
        unsigned slot = (t->primitive.flags >> MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT) & 4095;
        if (slot >= 35 || !(t->primitive.flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0)) goto out;
        fprintf(files[0], "%03x\n", slot);
        if (slot != previous) {
            ++groups;
            run_count = 0;
            previous = slot;
        }
        if (run_count++ >= 2) continue;
        uint32_t token[8] = {t->primitive.color,
            (t->primitive.pipeline_state & 0x7fffff) | (1u << 23) |
            ((slot & 255) << 24), slot >> 8, 0, 0, 0, 0, 0};
        fprintf(files[1], "%03x\n", slot);
        fprintf(files[4], "%08x\n", i);
        hex_words(files[2], token, sizeof(token), 32);
        hex_words(files[2], t->vertices, sizeof(t->vertices), 32);
        ++selected;
    }
    if (groups != 35 || selected != 70) goto out;
    printf("Fixture trace=%016" PRIx64 " geometry=%016" PRIx64
           " full=5381 groups=35 frontend=70 (first two per binding group)\n",
           info.body_hash, hash);
    failed = 0;
out:
    if (input) fclose(input);
    for (unsigned i = 0; i < 5; ++i) {
        if (files[i]) {
            failed |= ferror(files[i]) != 0;
            failed |= fclose(files[i]) != 0;
        }
    }
    free(triangles);
    mygpu_submission_blob_destroy(&blob);
    groad_trace_destroy(trace);
    if (failed) fprintf(stderr, "Descriptor fixture generation FAILED\n");
    return failed ? 1 : 0;
}
