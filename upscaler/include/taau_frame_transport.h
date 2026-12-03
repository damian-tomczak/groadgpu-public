/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
#ifndef GROAD_TAAU_FRAME_TRANSPORT_H
#define GROAD_TAAU_FRAME_TRANSPORT_H
#include <linux/ioctl.h>
#include <linux/types.h>

#define TAAU_FRAME_TRANSPORT_VERSION 1u
#define TAAU_FRAME_FLAG_RESET 1u
#define TAAU_FRAME_FLAG_MOTION 2u
#define TAAU_FRAME_FLAG_DEPTH 4u
#define TAAU_FRAME_FLAG_REACTIVE 8u
#define TAAU_FRAME_FLAG_STATIC 16u
#define TAAU_FRAME_FLAG_TEMPORAL 32u
#define TAAU_FRAME_FLAGS_ALL 63u

/* DDR byte reservations, never host/DMA addresses. Bank order is depth0,
 * depth1, Q8-history0, Q8-history1, XRGB-output0, XRGB-output1. Immutable until
 * the externally coordinated common hardware reset; CONFIG is accepted once.
 */
struct taau_frame_bank {
    __u32 base, stride, capacity;
};
struct taau_frame_config {
    __u32 abi_version, reserved;
    struct taau_frame_bank banks[6];
};

/* Named CPU-endian metadata. KMD serializes exactly 21 CSR words explicitly.
 * This is not the offline .gtau file header and must not be dumped as a file.
 */
struct taau_frame_descriptor {
    __u32 flags, reserved;
    __aligned_u64 frame_id, previous_frame_id;
    __u32 input_width, input_height, output_width, output_height;
    __s32 jitter_x, jitter_y, previous_jitter_x, previous_jitter_y;
    __u32 history_weight, depth_threshold;
    __u32 color_base, color_stride, motion_base, motion_stride;
    __u32 reactive_base, reactive_stride;
};
struct taau_frame_exec {
    __u32 abi_version, reserved;
    struct taau_frame_descriptor frame;
    /* Output-only; all six MUST be zero on input. Successful EXEC acknowledges
     * the CSR completion to permit C2H downloads, but retains output ownership.
     * output_bytes includes row padding; final 32-byte DMA chunk can include
     * additional padding inside the configured capacity. bank_flags: bank bit0,
     * actual history use bit1. No host visibility is implied by frame completion.
     */
    __u32 sequence, output_base, output_stride, output_bytes, pixels, bank_flags;
};
struct taau_frame_release {
    __u32 abi_version, sequence;
    __aligned_u64 frame_id;
    /* Exact frame_id is mandatory. sequence=0 selects the kernel-held sequence
     * for that frame, allowing explicit release after a failed EXEC result copy.
     * A nonzero sequence must also match. Hardware sees only the kernel value.
     */
};

#define TAAU_FRAME_CONFIG _IOW('T', 0x10, struct taau_frame_config)
#define TAAU_FRAME_EXEC _IOWR('T', 0x11, struct taau_frame_exec)
#define TAAU_FRAME_RELEASE _IOW('T', 0x12, struct taau_frame_release)
#endif
