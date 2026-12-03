/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_NATIVE_MEMORY_PROBE_H
#define GROAD_TAAU_NATIVE_MEMORY_PROBE_H
#include "taau_native_dma.h"
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define TAAU_MEMORY_PROBE_WINDOW_BASE UINT32_C(0x04000000)
#define TAAU_MEMORY_PROBE_GUARD_BYTES 64u
#define TAAU_MEMORY_PROBE_DATA_BASE (TAAU_MEMORY_PROBE_WINDOW_BASE + TAAU_MEMORY_PROBE_GUARD_BYTES)
#define TAAU_MEMORY_PROBE_DATA_BYTES UINT32_C(3686400)
#define TAAU_MEMORY_PROBE_WINDOW_BYTES (TAAU_MEMORY_PROBE_DATA_BYTES + 2u * TAAU_MEMORY_PROBE_GUARD_BYTES)
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
#define TAAU_MEMORY_PROBE_OPEN_CAPABILITY 15u
#define TAAU_MEMORY_PROBE_WIRE_VERSION 6u
#else
#define TAAU_MEMORY_PROBE_OPEN_CAPABILITY 7u
#define TAAU_MEMORY_PROBE_WIRE_VERSION 5u
#endif

/* Separate diagnostic firmware with the matching wire version and capability
 * is mandatory. Version6 additionally requires the kernel stream capability.
 * No Quake, EXEC, PROFILE or CPU upscaler is used.
 * One thread owns an instance. A failed submitted operation is sticky and
 * is never retried. The existing native transport owns ABORT/quarantine. */
struct taau_native_memory_probe;
struct taau_native_memory_probe_timing {
    uint64_t commands_ns, prep_crc_ns, h2c_echo_ns, c2h_receive_ns, pause_ns;
    uint64_t validation_and_other_ns;
    int valid, overflow;
    /* Measured subset of validation_and_other_ns for the v6 whole-payload CRC. */
    uint64_t payload_crc_ns;
};
struct taau_native_memory_probe_stats {
    uint64_t range_commands, raw_read_commands, exec_commands;
    uint64_t reply_chunks, output_bytes, mailbox_polls;
    struct taau_native_dma_profile dma;
    /* CPU command timings. Components
     * partition commands_ns only. BEGIN/END are outside that command total.
     * Echo and receive include lower-level DMA waits; pause_ns is mailbox
     * pacing only. payload_crc_ns is a measured subset of validation_and_other_ns.
     * Invalid/overflowed timing never changes transfer policy. */
    struct taau_native_memory_probe_timing timing;
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
    uint64_t stream_commands;
#endif
};
struct taau_native_memory_probe_view {
    const unsigned char *pixels; /* Read-only borrowed mapping after read_all. */
    size_t bytes;
};

int taau_native_memory_probe_create(struct taau_native_memory_probe **out,
                                    const char *device);
/* Offsets are relative to WINDOW_BASE. Calls reject invalid alignment,
 * bounds or state before DMA. WRITE splits at3008B and logical4KiB pages.
 * read_small accepts one page-contained32..3008B guard/control read. */
int taau_native_memory_probe_write(struct taau_native_memory_probe *,
                                   uint32_t offset, const void *bytes, size_t count);
int taau_native_memory_probe_read_small(struct taau_native_memory_probe *,
                                        uint32_t offset, void *bytes, size_t count);
int taau_native_memory_probe_lease(struct taau_native_memory_probe *, uint64_t frame_id);
/* Exactly3,686,400B. Version5 uses59 READ_RANGE requests and1226 independently
 * checked chunks. Version6 submits one READ_STREAM and one blocking kernel
 * stream read, with a final fence and full payload CRC before DMA-BUF END.
 * Stats distinguish the protocols and include partial progress on failure. */
int taau_native_memory_probe_read_all(struct taau_native_memory_probe *,
                                      struct taau_native_memory_probe_stats *stats);
/* Begins DMA-BUF CPU READ access. The view remains valid until release/close,
 * which end that READ access. No CPU WRITE access or pixel copy is requested. */
int taau_native_memory_probe_mapping(struct taau_native_memory_probe *,
                                     struct taau_native_memory_probe_view *out);
int taau_native_memory_probe_release(struct taau_native_memory_probe *);
/* Record an external pattern/guard mismatch before close. Sticky and
 * idempotent, returns-1 with the first errno. Uses the existing single ABORT,
 * adds no diagnostic MMIO or protocol retry. error0 meansEIO. */
int taau_native_memory_probe_abort(struct taau_native_memory_probe *, int error);
/* Consumes the handle even on error. Returns the close/quiesce result and
 * preserves the first failure errno. No implicit lease release after fault. */
int taau_native_memory_probe_close(struct taau_native_memory_probe *);

#ifdef TAAU_NATIVE_MEMORY_PROBE_TESTING
struct taau_native_dma_io;
int taau_native_memory_probe_create_with_io(struct taau_native_memory_probe **,
    const char *, const struct taau_native_dma_io *, uint64_t nonce);
#endif
#ifdef __cplusplus
}
#endif
#endif
