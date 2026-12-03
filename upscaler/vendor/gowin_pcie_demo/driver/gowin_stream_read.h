/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_GOWIN_STREAM_READ_H
#define GROAD_GOWIN_STREAM_READ_H
#include "../include/gowin_native_dma_uapi.h"
#include "../include/gowin_frame_dmabuf_uapi.h"
#ifdef __KERNEL__
#include <linux/errno.h>
#include <linux/string.h>
#else
#include <errno.h>
#include <string.h>
#endif

#define GOWIN_STREAM_FENCE_BYTES 128u
#define GOWIN_STREAM_CONTROL_OFFSET 1024u

static inline __u32 gowin_stream_word(const unsigned char *p, unsigned int word)
{
    p += word * 4u;
    return (__u32)p[0] | (__u32)p[1] << 8 | (__u32)p[2] << 16 | (__u32)p[3] << 24;
}

/* Small control records only. This independent IEEE bitwise implementation
 * retains the protocol's initial/final xor and canonical zero padding. */
static inline __u32 gowin_stream_crc(const unsigned char *p, unsigned int count,
                                     unsigned int crc_word)
{
    __u32 crc = ~(__u32)0;
    unsigned int i, bit;

    for (i = 0; i < count; ++i) {
        unsigned char byte = i < 64u && i / 4u != crc_word ? p[i] : 0;

        crc ^= byte;
        for (bit = 0; bit < 8u; ++bit)
            crc = (crc >> 1) ^ ((crc & 1u) ? 0xedb88320u : 0u);
    }
    return crc ^ ~(__u32)0;
}

static inline int gowin_stream_request_valid(const struct gowin_native_dma_stream_read *p)
{
    const unsigned char *h = p->expected_header;
    unsigned int i;

    if (p->version != GOWIN_NATIVE_DMA_VERSION || p->slot >= GOWIN_FRAME_SLOTS ||
        !p->frame_id || p->offset || p->bytes != GOWIN_FRAME_CONTENT_BYTES ||
        !p->timeout_ms || p->timeout_ms > 10000u || p->flags ||
        p->payload_crc || p->fence_polls || p->elapsed_ns)
        return 0;
    for (i = 0; i < 4u; ++i)
        if (p->reserved[i])
            return 0;
    if (gowin_stream_word(h, 0) != 0x36524d54u || gowin_stream_word(h, 1) != 0x0006000cu)
        return 0;
    return (gowin_stream_word(h, 2) || gowin_stream_word(h, 3)) &&
        (gowin_stream_word(h, 4) || gowin_stream_word(h, 5)) &&
        gowin_stream_word(h, 6) == 2u && !gowin_stream_word(h, 7) &&
        !(gowin_stream_word(h, 8) & 31u) && !gowin_stream_word(h, 9) &&
        gowin_stream_word(h, 8) <= 0x40000000u - p->bytes &&
        gowin_stream_word(h, 10) == p->bytes &&
        gowin_stream_word(h, 11) == gowin_stream_word(h, 8) &&
        gowin_stream_word(h, 12) == (__u32)p->frame_id &&
        gowin_stream_word(h, 13) == (__u32)(p->frame_id >> 32) &&
        gowin_stream_word(h, 14) == gowin_stream_crc(h, GOWIN_NATIVE_DMA_MAX_BYTES, 14u) &&
        !gowin_stream_word(h, 15);
}

/* Zero means an incomplete/stale coherent snapshot. A valid summary CRC is
 * the commit witness before semantic errors can be classified definitively. */
static inline int gowin_stream_completion(const unsigned char *packet,
    const struct gowin_native_dma_stream_read *p, __u32 *payload_crc)
{
    const unsigned char *summary = packet + 64u;
    unsigned int i;

    if (memcmp(packet, p->expected_header, 64u) ||
        gowin_stream_word(summary, 15) != gowin_stream_crc(summary, 64u, 15u))
        return 0;
    if (gowin_stream_word(summary, 0) != 0x36534654u)
        return -EPROTO;
    if (gowin_stream_word(summary, 1))
        return -EIO;
    if (gowin_stream_word(summary, 2) != p->bytes)
        return -EPROTO;
    for (i = 4; i < 15u; ++i)
        if (gowin_stream_word(summary, i))
            return -EPROTO;
    *payload_crc = gowin_stream_word(summary, 3);
    return 1;
}
#endif
