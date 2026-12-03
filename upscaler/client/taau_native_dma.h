/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_NATIVE_DMA_H
#define GROAD_TAAU_NATIVE_DMA_H
#include <stddef.h>
#include <stdint.h>

/* Synchronous transport over the vendor's existing BAR0/ioctl/coherent-RAM
 * path. No BAR4, userspace BAR mmap, device reset, KMD reload or CPU upscaler.
 * An instance and its callbacks must be used by only one thread at a time. */
struct taau_native_dma;
struct taau_native_dma_profile {
    uint64_t ioctls, descriptor_submits, status_pairs, bar_reads, bar_writes;
    int overflow;
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
    uint64_t stream_reads, stream_fence_polls, stream_wait_ns;
#endif
};
/* Counts existing calls only, for the optional per-frame software profile. */
void taau_native_dma_profile_begin(struct taau_native_dma *);
void taau_native_dma_profile_end(struct taau_native_dma *, struct taau_native_dma_profile *);
struct taau_native_frame {
    int fd;
    void *map;
    size_t size;
    uint64_t dma_address;
    uint32_t surface_height, content_y, stride;
};
int taau_native_dma_export_frame(struct taau_native_dma *, unsigned slot,
    uint32_t surface_height, uint32_t content_y, struct taau_native_frame *);
int taau_native_dma_begin_frame(struct taau_native_dma *, unsigned slot, uint64_t frame_id);
int taau_native_dma_end_frame(struct taau_native_dma *, unsigned slot, uint64_t frame_id, int error);
/* One or two page-contained payload descriptors, then a fresh matching64B fence.
 * The ordered C2H fence witnesses preceding posted pixel writes. Caller then
 * validates payload CRC in the mapping before END publishes the WRITE fence.
 * offset is relative to the full exported surface, including decorations.
 */
int taau_native_dma_receive_frame(struct taau_native_dma *, unsigned slot,
    size_t offset, size_t bytes, const unsigned char header[64]);
/* Driver support only. The caller must independently negotiate v6 firmware. */
int taau_native_dma_stream_supported(const struct taau_native_dma *);
/* One logical whole-content read plus its ordered128B completion record.
 * offset is relative to content and must be zero. Returns the device's whole
 * payload CRC for the caller to check in place before FRAME_END. No pixel copy.
 */
int taau_native_dma_receive_stream(struct taau_native_dma *, unsigned slot,
    uint64_t frame_id, size_t offset, size_t bytes,
    const unsigned char header[64], uint32_t *payload_crc);
/* Native coherent allocation is16KiB, with a1024-byte guarded prefix.
 * V1 still uses1024-byte packets; the separate bulk protocol uses8192. */
#define TAAU_NATIVE_DMA_MAX_BYTES 8192u
/* Optional software-only diagnostics: GROAD_TANG_NATIVE_DIAGNOSTICS=1 emits
 * At most64 informational JSON records plus unsuppressed failures go to stderr.
 * No extra register reads or descriptors are issued.
 * Failure TX/RX snapshots are existing CPU copies, not coherent hardware
 * captures or proof of completion. RX is absent if normal polling never
 * copied it. No device/kernel ABI or wire format is changed. */
enum taau_native_reply_observation {
    TAAU_NATIVE_REPLY_UNKNOWN,
    TAAU_NATIVE_REPLY_ECHO_WAIT,
    TAAU_NATIVE_REPLY_UNMATCHED,
    TAAU_NATIVE_REPLY_BUSY,
    TAAU_NATIVE_REPLY_DONE,
    TAAU_NATIVE_REPLY_ERROR
};
/* Context only; neither function reads/writes the device or accepts work.
 * The high-level native mailbox client supplies these from existing data. */
void taau_native_dma_diagnostic_command(struct taau_native_dma *, uint32_t opcode,
                                       uint64_t nonce, uint64_t sequence);
void taau_native_dma_diagnostic_reply(struct taau_native_dma *,
                                     enum taau_native_reply_observation);
int taau_native_dma_open(struct taau_native_dma **out, const char *device,
                         unsigned timeout_ms);
/* H2C followed by C2H; compares every returned byte with ~request and checks
 * all source/destination allocation guards. C2H is submitted only after
 * ordered H2C status completion/confirmation, within the same deadline.
 * This is the native RAM exchange,
 * NOT an acknowledgement that a mailbox command executed. */
int taau_native_dma_echo(struct taau_native_dma *, const void *, size_t);
/* One C2H descriptor only. accept must validate the entire immutable protocol
 * packet (including its sequence/epoch and payload integrity), returning 1
 * only when complete. Return 0 for an incomplete observation, -1 for a
 * protocol error. It must not have hardware side effects. The callback sees
 * a private CPU copy, never the concurrently writable DMA mapping. There is
 * no automatic descriptor retry. dst is untouched on failure. */
typedef int (*taau_native_dma_accept)(void *, const unsigned char *, size_t);
int taau_native_dma_receive(struct taau_native_dma *, void *, size_t,
                            taau_native_dma_accept, void *);
/* For a semantically invalid mailbox response after otherwise completed DMA.
 * Sticky; subsequent calls submit nothing. Never resets or frees buffers. */
int taau_native_dma_abort(struct taau_native_dma *, int error);
/* Explicit successful quiesce is required before allocations are released.
 * Ambiguous or failed submitted work calls ABORT once and keeps the driver's
 * quarantine semantics. A successful transfer is not timing/CDC proof. */
int taau_native_dma_close(struct taau_native_dma *);
#endif
