/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_LIVE_H
#define GROAD_TAAU_LIVE_H
#include <stddef.h>
#include <stdint.h>

/* Experimental synchronous Tang hardware client. Input and output are host
 * XRGB8888 surfaces, top-left first, with byte strides. The FPGA executes the
 * spatial reconstruction kernel. No depth, motion or temporal validity is
 * invented: each descriptor explicitly resets history and disables reuse.
 * Calls on one client must be serialized by the caller. CONFIG is once per
 * common hardware epoch; closing/reopening does not reset that epoch.
 */
struct taau_live;
/* Borrowed descriptors/maps, owned by the client. The window duplicates fd.
 * The complete surface includes decorations. Main pixels start at content_y.
 * Only an acquired compositor-released slot may be passed to process_present.
 */
struct taau_present_buffer {
    int fd;
    void *map;
    size_t size;
    uint32_t width, height, stride, content_y;
    unsigned slot;
};
int taau_live_present_buffer(struct taau_live *, unsigned slot,
                             struct taau_present_buffer *out);
/* The selected buffer may contain partial DMA output on failure. Cancel it
 * without submitting to Wayland. The legacy process API retains its original
 * dst-untouched contract. Synchronous success includes the producer fence.
 */
int taau_live_process_present(struct taau_live *, const void *src,
                              size_t src_stride, unsigned slot, uint64_t frame_id);
/* Only 640x360 -> 1280x720; other dimensions fail with EINVAL before device access. */
int taau_live_create(struct taau_live **out, const char *device,
                     uint32_t input_width, uint32_t input_height,
                     uint32_t output_width, uint32_t output_height);
/* Caller owns complete readable/writable surfaces of at least stride*height
 * bytes. Frame IDs must strictly increase. On failure dst is untouched.
 * Device/protocol errors are sticky and never trigger release/retry/reset;
 * invalid arguments or an allocation failure before submission do not poison
 * a healthy client. There is no implicit CPU reconstruction fallback.
 */
int taau_live_process(struct taau_live *client,
                      const void *src, size_t src_stride,
                      void *dst, size_t dst_stride, uint64_t frame_id);
void taau_live_destroy(struct taau_live *client);
/* A successful call means actual transport/EXEC/readback/release succeeded.
 * It does not certify FPGA image identity, arithmetic parity, timing or CDC.
 */
#endif
