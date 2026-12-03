/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
#ifndef GROAD_GOWIN_NATIVE_DMA_UAPI_H
#define GROAD_GOWIN_NATIVE_DMA_UAPI_H

#include <linux/ioctl.h>
#include <linux/types.h>

#define GOWIN_NATIVE_DMA_VERSION 1u
#define GOWIN_NATIVE_DMA_F_SUBMIT (1u << 0)
#define GOWIN_NATIVE_DMA_F_STATUS_PAIR (1u << 1)
#define GOWIN_NATIVE_DMA_F_STREAM_READ (1u << 2)
#define GOWIN_NATIVE_DMA_F_H2C_STATUS_BUNDLE (1u << 4)
#define GOWIN_NATIVE_DMA_F_C2H_SUBMIT_STATUS (1u << 5)
#define GOWIN_NATIVE_DMA_MAX_BYTES 3072u
#define GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH (1u << 0)

/* A capability query performs no register access or DMA submission. The
 * existing legacy ioctl handler copies32B before rejecting unknown commands,
 * so callers probing an older driver must provide at least32B of storage.
 */
struct gowin_native_dma_caps {
    __u32 version, features, max_bytes, reserved;
};

/* One native descriptor, using the same checked coherent-allocation ownership
 * and DMA-BUF coverage rules as legacy BAR doorbells. Input status must be
 * zero. Flags0 performs exactly the four writes and returns status0. FLUSH
 * additionally returns an ordered status read following the doorbell. That
 * read flushes posting, but is not a fresh DMA-completion witness.
 * A failure after the doorbell, including failed reply copyout, quarantines
 * submitted work. Never retry a failed SUBMIT through the legacy interface.
 */
struct gowin_native_dma_submit {
    __u32 version, channel;
    __aligned_u64 address;
    __u32 bytes, tag, status, flags;
};

/* Read H2C status followed by C2H status under one device lock. Inputs other
 * than version must be zero. Neither status alone proves fresh completion.
 */
struct gowin_native_dma_status {
    __u32 version, h2c_status, c2h_status, reserved;
};

/* Opt-in v6 firmware. Read exactly one active frame's content into its
 * owned DMA-BUF, without a userspace DMA address or pixel copy. offset is
 * relative to content and must be zero. All output/reserved fields and flags
 * must be zero on input. A submitted failure is never safe to retry.
 */
struct gowin_native_dma_stream_read {
    __u32 version, slot;
    __aligned_u64 frame_id;
    __u32 offset, bytes, timeout_ms, flags;
    __u8 expected_header[64];
    __u32 payload_crc, fence_polls;
    __aligned_u64 elapsed_ns;
    __u32 reserved[4];
};

#define GOWIN_NATIVE_DMA_CAPS _IOR('G', 0x25, struct gowin_native_dma_caps)
#define GOWIN_NATIVE_DMA_SUBMIT _IOWR('G', 0x26, struct gowin_native_dma_submit)
#define GOWIN_NATIVE_DMA_STATUS_PAIR _IOWR('G', 0x27, struct gowin_native_dma_status)
#define GOWIN_NATIVE_DMA_STREAM_READ _IOWR('G', 0x28, struct gowin_native_dma_stream_read)
/* Separate discovery preserves the exact legacy CAPS feature mask and limit.
 * Returns the same16B caps layout, STREAM_READ feature and logical frame size.
 */
#define GOWIN_NATIVE_DMA_STREAM_CAPS _IOR('G', 0x29, struct gowin_native_dma_caps)

/* Optional read-only discovery and bounded H2C observations. The original
 * CAPS/SUBMIT/STATUS_PAIR layouts, feature masks and semantics are unchanged.
 * max_reads is a status count, not a transfer size. Old drivers may copy32B
 * before returning ENOTTY, so discovery callers still provide32B of storage.
 */
struct gowin_native_dma_h2c_status_caps {
    __u32 version, features, max_reads, reserved;
};

#define GOWIN_NATIVE_DMA_H2C_STATUS_MAX_READS 2u
#define GOWIN_NATIVE_DMA_H2C_STATUS_MAX_NS 10000000000ULL

/* Read exactly read_count ordered H2C status samples, in sequence. All status
 * and reserved inputs are zero. remaining_ns includes device-lock waiting and
 * is unchanged on success. No registers are written and no work is submitted.
 * Neither a single sample nor this ioctl establishes payload completion.
 * A valid request failing after H2C submission quarantines the owned buffers.
 */
struct gowin_native_dma_h2c_status_read {
    __u32 version, read_count, status[2];
    __aligned_u64 remaining_ns;
    __u32 reserved[2];
};

#define GOWIN_NATIVE_DMA_H2C_STATUS_CAPS _IOR('G', 0x2c, struct gowin_native_dma_h2c_status_caps)
#define GOWIN_NATIVE_DMA_H2C_STATUS_READ _IOWR('G', 0x2d, struct gowin_native_dma_h2c_status_read)

/* Optional discovery reports only C2H_SUBMIT_STATUS and the3072B native
 * control-transfer limit. Older drivers require32B query storage for ENOTTY.
 */
#define GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS _IOR('G', 0x2e, struct gowin_native_dma_caps)
#define GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_MAX_NS 10000000000ULL

/* Submit one channel1 descriptor in its owned coherent control allocation,
 * then wait 1 us and read one fresh H2C/C2H pair under the same lock.
 * submit.flags/status
 * and status outputs/reserved must be zero, with both versions set to1.
 * remaining_ns includes copying and waiting for the device lock and is
 * returned unchanged. This performs exactly four descriptor writes followed
 * by one bounded 1 us settling delay and an ordered status pair.
 * It never retries a descriptor. The settling delay consumes remaining_ns.
 * A submitted error or failed copyout quarantines the owned buffers. The
 * caller must still check its complete immutable packet and RAM guards.
 */
struct gowin_native_dma_c2h_submit_status {
    struct gowin_native_dma_submit submit;
    struct gowin_native_dma_status status;
    __aligned_u64 remaining_ns;
};

#define GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS _IOWR('G', 0x2f, struct gowin_native_dma_c2h_submit_status)

#endif
