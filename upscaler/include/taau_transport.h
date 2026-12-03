/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
#ifndef GROAD_TAAU_TRANSPORT_H
#define GROAD_TAAU_TRANSPORT_H

#include <linux/ioctl.h>
#include <linux/types.h>

#define TAAU_TRANSPORT_ABI_VERSION 1u
#define TAAU_TRANSPORT_MAX_BYTES 1024u
#define TAAU_TRANSPORT_H2C 0u
#define TAAU_TRANSPORT_C2H 1u

/* One synchronous transfer. No physical/DMA addresses are accepted or exposed.
 * user_ptr points to bytes of input (H2C) or output (C2H) in the calling process.
 * bytes is 32..1024, a multiple of 32; ddr_offset is also 32-byte aligned.
 * sequence, tag and reserved MUST be zero on input. sequence/tag are returned
 * only after exact successful completion and DONE_ACK. An error after SUBMIT
 * may permanently quarantine the device; retrying cannot recover that epoch.
 * A failed final copy_to_user does not undo an already completed transfer.
 * The aligned pointer gives this layout the same size on 32/64-bit callers.
 */
struct taau_transport_xfer {
    __u32 abi_version;
    __u32 direction;
    __u32 ddr_offset;
    __u32 bytes;
    __aligned_u64 user_ptr;
    __u32 sequence;
    __u16 tag;
    __u16 reserved;
};

#define TAAU_TRANSPORT_XFER _IOWR('T', 0x01, struct taau_transport_xfer)

#endif
