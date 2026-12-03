/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_GOWIN_NATIVE_DMA_H
#define GROAD_GOWIN_NATIVE_DMA_H

#include "../include/gowin_native_dma_uapi.h"

static inline int gowin_native_dma_submit_valid(const struct gowin_native_dma_submit *p)
{
    return p->version == GOWIN_NATIVE_DMA_VERSION && p->channel <= 1u &&
           !p->status && !(p->flags & ~GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH) &&
           p->tag >= 16u && p->tag <= 31u &&
           p->bytes >= 32u && p->bytes <= GOWIN_NATIVE_DMA_MAX_BYTES &&
           !(p->bytes & 31u) && !(p->address & 31u) &&
           (p->address & 4095u) + p->bytes <= 4096u;
}

static inline int gowin_native_dma_status_valid(const struct gowin_native_dma_status *p)
{
    return p->version == GOWIN_NATIVE_DMA_VERSION &&
           !p->h2c_status && !p->c2h_status && !p->reserved;
}

static inline int gowin_native_dma_h2c_status_read_valid(
    const struct gowin_native_dma_h2c_status_read *p)
{
    return p->version == GOWIN_NATIVE_DMA_VERSION &&
           p->read_count >= 1u && p->read_count <= GOWIN_NATIVE_DMA_H2C_STATUS_MAX_READS &&
           !p->status[0] && !p->status[1] &&
           p->remaining_ns && p->remaining_ns <= GOWIN_NATIVE_DMA_H2C_STATUS_MAX_NS &&
           !p->reserved[0] && !p->reserved[1];
}

static inline int gowin_native_dma_c2h_submit_status_valid(
    const struct gowin_native_dma_c2h_submit_status *p)
{
    return gowin_native_dma_submit_valid(&p->submit) &&
           p->submit.channel == 1u && !p->submit.flags &&
           p->submit.address <= ~(__u64)0 - p->submit.bytes &&
           gowin_native_dma_status_valid(&p->status) &&
           p->remaining_ns && p->remaining_ns <= GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_MAX_NS;
}

#endif
