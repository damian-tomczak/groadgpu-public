#include "groad_trace.h"
#include "mygpu_cmd.h"

#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static void region(FILE *f, unsigned addr, const unsigned char *data, size_t n)
{
    fprintf(f, "@%x\n", addr / 16);
    for (size_t o = 0; o < n; o += 16) {
        for (int b = 15; b >= 0; --b)
            fprintf(f, "%02x", o + b < n ? data[o + b] : 0);
        fputc('\n', f);
    }
}

/* Extract with the production trace parser and command packer, not a second
 * interpretation of their binary layouts. Generated fixtures need no NFS. */
int main(int argc, char **argv)
{
    struct groad_trace *trace = NULL;
    struct groad_trace_info info;
    struct mygpu_submission_blob blob = {0};
    FILE *mem = NULL, *json = NULL;
    int failed = 1;
    char *end;
    if (argc != 5) {
        fprintf(stderr, "usage: %s TRACE DRAW MEMORY.mem REFERENCE.json\n", argv[0]);
        return 2;
    }
    errno = 0;
    unsigned long index = strtoul(argv[2], &end, 10);
    if (errno || end == argv[2] || argv[2][0] == '-' || *end ||
        groad_trace_load(argv[1], &trace) ||
        groad_trace_get_info(trace, &info) || index >= info.draw_count) {
        fprintf(stderr, "Cannot read trace or select draw %s\n", argv[2]);
        goto cleanup;
    }
    struct mygpu_hw_scene scene = *groad_trace_get_scene(trace);
    struct mygpu_hw_draw draw = scene.draws[index];
    if (draw.topology != MYGPU_DRAW_POLYGON || draw.vertex_count != 5) {
        fprintf(stderr, "Fixture requires a five-vertex polygon\n");
        goto cleanup;
    }
    scene.model_vertices += draw.first_vertex;
    scene.vertex_count = draw.vertex_count;
    scene.triangle_count = draw.vertex_count - 2;
    scene.draw_count = 1;
    scene.draws = &draw;
    draw.first_vertex = 0;
    unsigned slot = (scene.model_vertices[0].flags &
                    MYGPU_PRIMITIVE_TEXTURE_DESCRIPTOR_MASK) >>
                    MYGPU_PRIMITIVE_TEXTURE_SLOT_SHIFT;
    if (!(scene.model_vertices[0].flags & MYGPU_PRIMITIVE_FLAG_TEXTURE0) ||
        !scene.texture_resources || slot >= scene.texture_resource_count) {
        fprintf(stderr, "Fixture requires a valid texture descriptor\n");
        goto cleanup;
    }
    if (mygpu_build_relocatable_submission_scaled_for_version(
            &scene, 2, MYGPU_RASTER_FURY_FAULT_SYNDROME_CLOCK_VERSION, &blob)) {
        perror("pack fixture");
        goto cleanup;
    }
    mem = fopen(argv[3], "w");
    json = fopen(argv[4], "w");
    if (!mem || !json) {
        perror("create fixture");
        goto cleanup;
    }
    region(mem, 0x1000, blob.vertices, blob.vertex_size);
    region(mem, 0x4000, blob.indices, blob.index_size);
    fprintf(json, "{\n  \"trace_hash\": \"%016" PRIx64 "\",\n"
            "  \"draw_index\": %lu,\n  \"matrix_q16\": [", info.body_hash, index);
    for (unsigned i = 0; i < 16; ++i)
        fprintf(json, "%s%d", i ? ", " : "", draw.mvp_q16_16[i]);
    fprintf(json, "],\n  \"viewport\": [%d, %d, %d, %d],\n"
            "  \"vertices\": [\n", draw.viewport_x / 2, draw.viewport_y / 2,
            draw.viewport_width / 2, draw.viewport_height / 2);
    for (unsigned i = 0; i < scene.vertex_count; ++i) {
        const struct mygpu_hw_model_vertex *v = &scene.model_vertices[i];
        fprintf(json, "    [%d, %d, %d, %d, %d]%s\n", v->x_q16_16,
                v->y_q16_16, v->z_q16_16, v->u_q17_15, v->v_q17_15,
                i + 1 < scene.vertex_count ? "," : "");
    }
    const struct mygpu_hw_texture_resource *t = &scene.texture_resources[slot];
    fprintf(json, "  ],\n  \"texture\": {\"width\": %u, \"height\": %u, "
            "\"min_filter\": %u, \"mag_filter\": %u, \"wrap_s\": %u, "
            "\"wrap_t\": %u}\n}\n", t->width, t->height,
            t->min_filter, t->mag_filter, t->wrap_s, t->wrap_t);
    failed = ferror(mem) || ferror(json);
cleanup:
    if (mem)
        failed |= fclose(mem) != 0;
    if (json)
        failed |= fclose(json) != 0;
    mygpu_submission_blob_destroy(&blob);
    groad_trace_destroy(trace);
    return failed ? 1 : 0;
}
