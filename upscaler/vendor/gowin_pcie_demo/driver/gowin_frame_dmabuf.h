/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_GOWIN_FRAME_DMABUF_H
#define GROAD_GOWIN_FRAME_DMABUF_H

#include "../include/gowin_frame_dmabuf_uapi.h"

static inline int gowin_frame_layout_valid(__u32 height, __u32 content_y)
{
    return height >= GOWIN_FRAME_HEIGHT &&
           height <= GOWIN_FRAME_MAX_SURFACE_HEIGHT &&
           content_y <= height - GOWIN_FRAME_HEIGHT;
}

static inline int gowin_frame_descriptor_valid(__u64 content_dma,
                                               __u32 covered,
                                               __u64 address, __u64 bytes)
{
    return covered <= GOWIN_FRAME_CONTENT_BYTES && bytes >= 32u &&
           bytes <= GOWIN_FRAME_DMA_MAX_BYTES && !(bytes & 31u) &&
           !(address & 31u) && address >= content_dma &&
           address - content_dma == covered &&
           bytes <= GOWIN_FRAME_CONTENT_BYTES - covered &&
           (address & 4095u) + bytes <= 4096u;
}

#endif
