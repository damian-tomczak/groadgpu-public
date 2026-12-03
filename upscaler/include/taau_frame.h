/* Offline TAAU frame contract. This is not a GPU or PCIe driver ABI.
 * Serialize fields explicitly in little endian; never dump this C structure.
 * See docs/taau-frame-format.md for the byte layout and coordinate convention. */
#ifndef GROAD_TAAU_FRAME_H
#define GROAD_TAAU_FRAME_H

#include <stdint.h>

#define TAAU_FRAME_MAGIC UINT32_C(0x55415447) /* bytes "GTAU" */
#define TAAU_FRAME_VERSION 1u
#define TAAU_FRAME_HEADER_BYTES 160u
#define TAAU_FRAME_MAX_DIMENSION 8192u
#define TAAU_FRAME_MAX_PIXELS UINT64_C(4194304)
#define TAAU_FRAME_MAX_BYTES UINT64_C(67108864)
#define TAAU_DEPTH_CLEAR INT32_MAX
#define TAAU_NO_PREVIOUS_FRAME UINT64_MAX

enum taau_frame_flags {
    TAAU_FRAME_RESET_HISTORY = 1u << 0,
    TAAU_FRAME_MOTION_VALID = 1u << 1,
    TAAU_FRAME_DEPTH_VALID = 1u << 2,
    TAAU_FRAME_REACTIVE_VALID = 1u << 3,
    /* Explicit producer assertion: zero motion in unjittered input pixels. */
    TAAU_FRAME_STATIC_CAMERA_SCENE = 1u << 4
};
#define TAAU_FRAME_KNOWN_FLAGS 31u

/* Host-side values only. Plane offsets and lengths belong to serialization. */
struct taau_frame_metadata {
    uint32_t flags;
    uint32_t input_width, input_height;
    uint32_t output_width, output_height;
    uint32_t color_stride, depth_stride, motion_stride, reactive_stride;
    uint64_t frame_id, previous_frame_id;
    int32_t jitter_x_q16, jitter_y_q16;
    int32_t previous_jitter_x_q16, previous_jitter_y_q16;
};

#endif
