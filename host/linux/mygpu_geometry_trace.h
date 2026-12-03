#ifndef MYGPU_GEOMETRY_TRACE_H
#define MYGPU_GEOMETRY_TRACE_H

#include <stdint.h>

#define MYGPU_GEOMETRY_TRACE_MAGIC 0x4f454747u /* "GGEO" */
#define MYGPU_GEOMETRY_TRACE_VERSION 3u
#define MYGPU_GEOMETRY_SCREEN_FRACTION_BITS 4u
#define MYGPU_GEOMETRY_SCREEN_SCALE \
    (1u << MYGPU_GEOMETRY_SCREEN_FRACTION_BITS)

enum mygpu_geometry_trace_backend {
    MYGPU_GEOMETRY_TRACE_SOFTWARE = 1,
    MYGPU_GEOMETRY_TRACE_FPGA = 2,
};

struct mygpu_geometry_trace_header {
    uint32_t magic;
    uint16_t version;
    uint16_t header_size;
    uint32_t backend;
    uint32_t flags;
    uint32_t record_size;
    uint32_t width;
    uint32_t height;
    uint32_t triangle_count;
    uint64_t user_cookie;
    uint64_t payload_hash;
    /* width/height describe presentation; vertices use the render grid. */
    uint32_t render_scale;
    uint32_t render_width;
    uint32_t render_height;
    uint32_t reserved;
};

struct mygpu_geometry_vertex {
    /* Signed Q12.4 post-viewport screen coordinates. */
    int16_t x;
    int16_t y;
    int32_t z;
    int32_t u_over_w;
    int32_t v_over_w;
    int32_t inv_w;
    uint32_t color;
    uint32_t reserved0;
    uint32_t reserved1;
};

/* Optional FPGA screen-token metadata in the existing reserved words. This
 * describes an available higher-precision candidate, not whether triangle
 * setup selected it: setup may still fall back to the legacy attributes.
 * Bits 63:52 tag F81, bit 51 available, then signed 17-bit IW, V, U deltas.
 * A candidate has eight extra fractional bits: legacy * 256 + delta.
 * The tag is self-identifying; old/software records keep these words zero. */
#define MYGPU_GEOMETRY_VARYING_CANDIDATE_TAG 0xf81u

struct mygpu_geometry_varying_candidate {
    int32_t u_delta;
    int32_t v_delta;
    int32_t inv_w_delta;
    int64_t u;
    int64_t v;
    int64_t inv_w;
};

static inline int32_t mygpu_geometry_signed17(uint64_t bits)
{
    return (int32_t)(bits & 0xffffu) - (int32_t)(bits & 0x10000u);
}

static inline int mygpu_geometry_varying_candidate_decode(
    const struct mygpu_geometry_vertex *vertex,
    struct mygpu_geometry_varying_candidate *candidate)
{
    uint64_t bits = ((uint64_t)vertex->reserved1 << 32) | vertex->reserved0;

    *candidate = (struct mygpu_geometry_varying_candidate){0};
    if ((bits >> 52) != MYGPU_GEOMETRY_VARYING_CANDIDATE_TAG ||
        !(bits & (UINT64_C(1) << 51))) {
        return 0;
    }
    candidate->u_delta = mygpu_geometry_signed17(bits);
    candidate->v_delta = mygpu_geometry_signed17(bits >> 17);
    candidate->inv_w_delta = mygpu_geometry_signed17(bits >> 34);
    candidate->u = (int64_t)vertex->u_over_w * 256 + candidate->u_delta;
    candidate->v = (int64_t)vertex->v_over_w * 256 + candidate->v_delta;
    candidate->inv_w = (int64_t)vertex->inv_w * 256 + candidate->inv_w_delta;
    return 1;
}

struct mygpu_geometry_primitive {
    uint32_t pipeline_state;
    uint32_t color;
    uint32_t flags;
    uint32_t reserved;
};

struct mygpu_geometry_triangle {
    struct mygpu_geometry_vertex vertices[3];
    struct mygpu_geometry_primitive primitive;
};

struct mygpu_geometry_trace_writer;

int mygpu_geometry_trace_writer_open(
    struct mygpu_geometry_trace_writer **writer_out, const char *path,
    enum mygpu_geometry_trace_backend backend, uint32_t width,
    uint32_t height, uint64_t user_cookie);
int mygpu_geometry_trace_writer_open_scaled(
    struct mygpu_geometry_trace_writer **writer_out, const char *path,
    enum mygpu_geometry_trace_backend backend, uint32_t width,
    uint32_t height, uint32_t render_scale, uint64_t user_cookie);
int mygpu_geometry_trace_writer_append(
    struct mygpu_geometry_trace_writer *writer,
    const struct mygpu_geometry_triangle *triangle);
int mygpu_geometry_trace_writer_close(
    struct mygpu_geometry_trace_writer *writer);

#endif
