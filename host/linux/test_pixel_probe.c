#include "mygpu_pixel_probe.h"
#include <assert.h>
#include <stdio.h>

int main(void)
{
    uint32_t w[22] = {0};
    assert(!mygpu_pixel_probe_decode(w).format_valid);
    w[0] = 0x8003337fu; /* configured, complete, lane3/bank3, all stages */
    assert(!mygpu_pixel_probe_decode(w).format_valid);
    w[15] = MYGPU_PIXEL_PROBE_MAGIC;
    w[1] = 65; w[2] = 65; w[3] = (15u << 16) | 71u;
    w[4] = 0xff120904u; w[5] = w[4]; w[6] = w[4]; w[7] = w[4];
    w[8] = 0x8f009740u; w[9] = 1; w[10] = 0x0001030fu;
    w[11] = 16571664; w[12] = w[11]; w[13] = 0x100fbu;
    w[16] = 4; w[17] = 99;
    struct mygpu_pixel_probe p = mygpu_pixel_probe_decode(w);
    assert(p.format_valid && p.complete && !p.error);
    assert(p.rop_seen && p.store_seen && p.flush_seen && p.axi_seen);
    assert(p.flush_valid && p.store_valid_set);
    assert(p.render_x == 71 && p.render_y == 15 && p.tile == 4 && p.sequence == 99);
    assert(p.rop_triangle == 65 && p.store_triangle == 65);
    assert(p.rop_color == w[4] && p.store_color == w[4]);
    assert(p.flush_color == w[4] && p.axi_color == w[4]);
    assert(p.rop_depth == 16571664 && p.store_depth == 16571664);
    assert(p.row_address == UINT64_C(0x18f009740));
    assert(p.beat == 1 && p.word == 3 && p.strobes == 15);
    assert(p.store_bank == 3 && p.store_address == 59);
    uint32_t d[16] = {MYGPU_PIXEL_INPUT_MAGIC, 3, 65, 0x552239,
        (uint32_t)-8192, 4096, 32768, (uint32_t)-16384, 8192,
        0xff336699, 0xff141e28, 0xff112233, 0x12345678, 37,
        16571664, (15u << 16) | 71u};
    struct mygpu_pixel_inputs inputs = mygpu_pixel_inputs_decode(d, &p);
    assert(inputs.associated && inputs.textured && !inputs.fault);
    assert(inputs.u_over_w == -8192 && inputs.u == -16384);
    assert(inputs.v_over_w == 4096 && inputs.inv_w == 32768 && inputs.v == 8192);
    assert(inputs.texel == d[9] && inputs.primary == d[10] && inputs.destination == d[11]);
    assert(inputs.texture_debug == d[12] && inputs.texture_index == 37);
    assert(!inputs.fury_tmu);
    d[1] |= 8u;
    assert(mygpu_pixel_inputs_decode(d, &p).fury_tmu);
    assert(mygpu_pixel_inputs_decode(d, &p).associated);
    for (unsigned i = 0; i < 16; ++i) {
        if (i != 0 && i != 1 && i != 2 && i != 14 && i != 15) continue;
        uint32_t old = d[i];
        d[i] ^= 1;
        assert(!mygpu_pixel_inputs_decode(d, &p).associated);
        d[i] = old;
    }
    d[1] |= 4;
    assert(mygpu_pixel_inputs_decode(d, &p).fault);
    assert(!mygpu_pixel_inputs_decode(d, &p).associated);
    d[0] = 0; /* Older kernel/bitstream: absent is not valid zero UV. */
    assert(!mygpu_pixel_inputs_decode(d, &p).format_valid);
    w[0] &= ~0x50u;
    p = mygpu_pixel_probe_decode(w);
    assert(!p.flush_valid && !p.store_valid_set && p.store_seen);
    w[0] = 1; /* legacy format must never be decoded as PXP1 */
    assert(!mygpu_pixel_probe_decode(w).format_valid);
    puts("PASS PXP1 decode: stages, tags, colors, 64-bit AXI, legacy rejection");
    puts("PASS PIN1 decode: signed UV, TMU/ROP inputs, association and fault rejection");
    return 0;
}
