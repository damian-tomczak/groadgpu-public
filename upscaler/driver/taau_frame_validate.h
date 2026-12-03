/* SPDX-License-Identifier: GPL-2.0 */
/* Pure validation shared by KMD and offline tests. No MMIO or DMA side effects. */
#ifndef GROAD_TAAU_FRAME_VALIDATE_H
#define GROAD_TAAU_FRAME_VALIDATE_H
#include "../include/taau_frame_transport.h"
#include "../include/taau_geometry.h"

static inline int taau_frame_overlap(__u64 a, __u64 ae, __u64 b, __u64 be)
{
    return a < be && b < ae;
}

static inline int taau_frame_config_valid(const struct taau_frame_config *c, __u32 memory_bytes)
{
    unsigned int i, j;
    if (c->abi_version != TAAU_FRAME_TRANSPORT_VERSION || c->reserved || !memory_bytes)
        return 0;
    for (i = 0; i < 6; i++) {
        const struct taau_frame_bank *b = &c->banks[i];
        __u64 end = (__u64)b->base + b->capacity;
        if ((b->base & 31) || !b->stride || (b->stride & 7) || !b->capacity ||
            (b->capacity & 31) || b->stride > b->capacity || end > memory_bytes)
            return 0;
        for (j = 0; j < i; j++)
            if (taau_frame_overlap(b->base, end, c->banks[j].base,
                                   (__u64)c->banks[j].base + c->banks[j].capacity))
                return 0;
    }
    return 1;
}

static inline int taau_frame_descriptor_valid(const struct taau_frame_descriptor *f,
                        const struct taau_frame_config *c, __u32 memory_bytes,
                        int have_id, __u64 last_id)
{
    unsigned int i, j;
    __u32 bases[3] = {f->color_base, f->motion_base, f->reactive_base};
    __u32 strides[3] = {f->color_stride, f->motion_stride, f->reactive_stride};
    int active[3] = {1, !!(f->flags & TAAU_FRAME_FLAG_MOTION), !!(f->flags & TAAU_FRAME_FLAG_REACTIVE)};
    if (!taau_frame_config_valid(c, memory_bytes) || f->reserved || (f->flags & ~TAAU_FRAME_FLAGS_ALL) ||
        !taau_geometry_supported(f->input_width, f->input_height, f->output_width, f->output_height) ||
        f->jitter_x < -65536 || f->jitter_x > 65536 || f->jitter_y < -65536 || f->jitter_y > 65536 ||
        f->previous_jitter_x < -65536 || f->previous_jitter_x > 65536 ||
        f->previous_jitter_y < -65536 || f->previous_jitter_y > 65536 || f->history_weight > 256 ||
        ((f->flags & TAAU_FRAME_FLAG_MOTION) && (f->flags & TAAU_FRAME_FLAG_STATIC)) ||
        ((f->flags & TAAU_FRAME_FLAG_TEMPORAL) &&
         (!(f->flags & TAAU_FRAME_FLAG_DEPTH) || !(f->flags & (TAAU_FRAME_FLAG_MOTION | TAAU_FRAME_FLAG_STATIC)))) ||
        (have_id && f->frame_id <= last_id))
        return 0;
    for (i = 0; i < 6; i++) {
        __u32 width = i < 2 ? f->input_width : f->output_width;
        __u32 height = i < 2 ? f->input_height : f->output_height;
        __u32 bpp = i == 2 || i == 3 ? 8 : 4;
        if ((__u64)c->banks[i].stride < (__u64)width * bpp ||
            (__u64)c->banks[i].stride * height > c->banks[i].capacity)
            return 0;
    }
    for (i = 0; i < 3; i++) {
        __u64 end = (__u64)bases[i] + (__u64)strides[i] * f->input_height;
        if (!active[i]) {
            if (bases[i] || strides[i])
                return 0;
            continue;
        }
        if ((bases[i] & 7) || (strides[i] & 7) ||
            (__u64)strides[i] < (__u64)f->input_width * (i == 2 ? 1 : 4) || end > memory_bytes)
            return 0;
        for (j = 0; j < 6; j++)
            if (taau_frame_overlap(bases[i], end, c->banks[j].base,
                                   (__u64)c->banks[j].base + c->banks[j].capacity))
                return 0;
    }
    return 1;
}

static inline int taau_frame_exec_valid(const struct taau_frame_exec *e,
                        const struct taau_frame_config *c, __u32 memory_bytes,
                        int have_id, __u64 last_id)
{
    return e->abi_version == TAAU_FRAME_TRANSPORT_VERSION && !e->reserved &&
        !e->sequence && !e->output_base && !e->output_stride && !e->output_bytes && !e->pixels && !e->bank_flags &&
        taau_frame_descriptor_valid(&e->frame, c, memory_bytes, have_id, last_id);
}

static inline int taau_frame_write_allowed(const struct taau_frame_config *c,
                    int retained, unsigned int next_bank, __u32 address, __u32 bytes, __u32 memory_bytes)
{
    unsigned int i;
    __u64 end = (__u64)address + bytes;
    if (!bytes || end > memory_bytes || next_bank > 1)
        return 0;
    for (i = 0; i < 6; i++)
        if ((i >= 2 || (retained && i == (next_bank ^ 1))) &&
            taau_frame_overlap(address, end, c->banks[i].base, (__u64)c->banks[i].base + c->banks[i].capacity))
            return 0;
    return 1;
}

static inline void taau_frame_pack(__u32 words[21], const struct taau_frame_descriptor *f)
{
    words[0] = f->flags; words[1] = (__u32)f->frame_id; words[2] = (__u32)(f->frame_id >> 32);
    words[3] = (__u32)f->previous_frame_id; words[4] = (__u32)(f->previous_frame_id >> 32);
    words[5] = f->input_width; words[6] = f->input_height; words[7] = f->output_width; words[8] = f->output_height;
    words[9] = (__u32)f->jitter_x; words[10] = (__u32)f->jitter_y;
    words[11] = (__u32)f->previous_jitter_x; words[12] = (__u32)f->previous_jitter_y;
    words[13] = f->history_weight; words[14] = f->depth_threshold;
    words[15] = f->color_base; words[16] = f->color_stride; words[17] = f->motion_base; words[18] = f->motion_stride;
    words[19] = f->reactive_base; words[20] = f->reactive_stride;
}
#endif
