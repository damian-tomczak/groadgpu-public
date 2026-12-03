/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
#ifndef GROAD_GOWIN_FRAME_DMABUF_UAPI_H
#define GROAD_GOWIN_FRAME_DMABUF_UAPI_H

#include <linux/ioctl.h>
#include <linux/types.h>

#define GOWIN_FRAME_ABI_VERSION 1u
#define GOWIN_FRAME_SLOTS 2u
#define GOWIN_FRAME_WIDTH 1280u
#define GOWIN_FRAME_HEIGHT 720u
#define GOWIN_FRAME_STRIDE 5120u
#define GOWIN_FRAME_MAX_SURFACE_HEIGHT 768u
#define GOWIN_FRAME_CONTENT_BYTES (GOWIN_FRAME_STRIDE * GOWIN_FRAME_HEIGHT)
#define GOWIN_FRAME_DMA_MAX_BYTES 3008u

/* Allocate and export a session-owned coherent XRGB8888/linear surface.
 * Input fd=-1, stride=size=dma_address=0. surface_height is720..768 and
 * content_y+720 must fit. Rows outside content remain initialized to zero.
 * Returned fd is CLOEXEC. Its mapping and compositor references outlive the
 * controlling device fd. Export slots use driver DMA contexts2 and3, which
 * must be unallocated. Legacy sessions retain access to all16 contexts.
 */
struct gowin_frame_export {
    __u32 version, slot, surface_height, content_y;
    __s32 fd;
    __u32 stride;
    __aligned_u64 size, dma_address;
};

/* The caller has acquired a compositor-released surface. BEGIN additionally
 * waits for prior DMA-BUF readers/writers and publishes a new WRITE fence.
 * One slot may be active at a time. frame_id is nonzero and increases per
 * slot. C2H writes must cover content exactly once, in ascending order,
 * with32-byte alignment, at most3008bytes and no4KiB page crossing.
 */
struct gowin_frame_begin {
    __u32 version, slot;
    __aligned_u64 frame_id;
};

/* error=0 completes only after exact C2H coverage and channel idle. Caller
 * must first validate the matching protocol completion for every fragment.
 * error is0 or a negative errno. A failed END aborts/quarantines the session
 * and signals an error fence. No incomplete frame may be presented.
 */
struct gowin_frame_end {
    __u32 version, slot;
    __aligned_u64 frame_id;
    __s32 error;
    __u32 reserved;
};

#define GOWIN_FRAME_EXPORT _IOWR('G', 0x22, struct gowin_frame_export)
#define GOWIN_FRAME_BEGIN _IOW('G', 0x23, struct gowin_frame_begin)
#define GOWIN_FRAME_END _IOW('G', 0x24, struct gowin_frame_end)

#endif
