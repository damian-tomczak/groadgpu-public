#ifndef MYGPU_PIXEL_PROBE_H
#define MYGPU_PIXEL_PROBE_H

#include <stdbool.h>
#include <stdint.h>

#define MYGPU_PIXEL_PROBE_PASSIVE (UINT32_C(1) << 31)
#define MYGPU_PIXEL_PROBE_MAGIC UINT32_C(0x50585031)
#define MYGPU_PIXEL_INPUT_MAGIC UINT32_C(0x50494e31)

struct mygpu_pixel_inputs {
    bool format_valid, valid, textured, fault, associated, fury_tmu;
    uint32_t triangle, pipeline, texel, primary, destination;
    uint32_t texture_debug, texture_index;
    int32_t u_over_w, v_over_w, inv_w, u, v, depth;
    uint16_t x, y;
};

/* PXP1 words match mygpu_pixel_write_probe.v. This is diagnostic transport,
 * not a texture/UV record, even though it uses the old MMIO register slots. */
struct mygpu_pixel_probe {
    bool format_valid, rop_seen, store_seen, flush_seen, flush_valid;
    bool axi_seen, store_valid_set, complete, error;
    uint16_t render_x, render_y;
    uint32_t sequence, tile, rop_triangle, store_triangle;
    uint32_t rop_color, store_color, flush_color, axi_color;
    int32_t rop_depth, store_depth;
    uint64_t row_address;
    uint8_t beat, word, strobes, store_bank, store_address;
};

static inline struct mygpu_pixel_probe
mygpu_pixel_probe_decode(const uint32_t w[22])
{
    struct mygpu_pixel_probe p = {0};
    if (!(w[0] & MYGPU_PIXEL_PROBE_PASSIVE) ||
        w[15] != MYGPU_PIXEL_PROBE_MAGIC)
        return p;
    p.format_valid = true;
    p.rop_seen = !!(w[0] & (1u << 1));
    p.store_seen = !!(w[0] & (1u << 2));
    p.flush_seen = !!(w[0] & (1u << 3));
    p.flush_valid = !!(w[0] & (1u << 4));
    p.axi_seen = !!(w[0] & (1u << 5));
    p.store_valid_set = !!(w[0] & (1u << 6));
    p.error = !!(w[0] & (1u << 7));
    p.complete = !!(w[0] & (1u << 17));
    p.rop_triangle = w[1]; p.store_triangle = w[2];
    p.render_x = w[3] & 0xffffu; p.render_y = w[3] >> 16;
    p.rop_color = w[4]; p.store_color = w[5];
    p.flush_color = w[6]; p.axi_color = w[7];
    p.row_address = ((uint64_t)w[9] << 32) | w[8];
    p.beat = (w[10] >> 16) & 0xffu;
    p.word = (w[10] >> 8) & 3u;
    p.strobes = w[10] & 15u;
    p.rop_depth = (int32_t)w[11]; p.store_depth = (int32_t)w[12];
    p.store_address = w[13] & 63u;
    p.store_bank = (w[13] >> 6) & 3u;
    p.tile = w[16]; p.sequence = w[17];
    return p;
}

static inline struct mygpu_pixel_inputs
mygpu_pixel_inputs_decode(const uint32_t w[16], const struct mygpu_pixel_probe *p)
{
    struct mygpu_pixel_inputs d = {0};
    if (w[0] != MYGPU_PIXEL_INPUT_MAGIC) return d;
    d.format_valid = true;
    d.valid = !!(w[1] & 1u);
    d.textured = !!(w[1] & 2u);
    d.fault = !!(w[1] & 4u);
    d.fury_tmu = !!(w[1] & 8u);
    d.triangle = w[2]; d.pipeline = w[3];
    d.u_over_w = (int32_t)w[4]; d.v_over_w = (int32_t)w[5];
    d.inv_w = (int32_t)w[6]; d.u = (int32_t)w[7]; d.v = (int32_t)w[8];
    d.texel = w[9]; d.primary = w[10]; d.destination = w[11];
    d.texture_debug = w[12]; d.texture_index = w[13];
    d.depth = (int32_t)w[14]; d.x = w[15] & 0xffffu; d.y = w[15] >> 16;
    d.associated = d.valid && !d.fault && p->format_valid && p->rop_seen &&
        p->complete && !p->error &&
        d.triangle == p->rop_triangle && d.depth == p->rop_depth &&
        d.x == p->render_x && d.y == p->render_y;
    return d;
}
#endif
