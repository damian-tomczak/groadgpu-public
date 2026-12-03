/* The sole supported application/frame geometry. Wire-format fields remain
 * present so unsupported descriptors can be rejected before DMA or rendering. */
#ifndef GROAD_TAAU_GEOMETRY_H
#define GROAD_TAAU_GEOMETRY_H

#define TAAU_INPUT_WIDTH 640u
#define TAAU_INPUT_HEIGHT 360u
#define TAAU_OUTPUT_WIDTH 1280u
#define TAAU_OUTPUT_HEIGHT 720u

/* No libc types: shared by userspace C/C++ and the kernel validator. */
static inline int taau_geometry_supported(unsigned int input_width,
                                          unsigned int input_height,
                                          unsigned int output_width,
                                          unsigned int output_height)
{
    return input_width == TAAU_INPUT_WIDTH && input_height == TAAU_INPUT_HEIGHT &&
           output_width == TAAU_OUTPUT_WIDTH && output_height == TAAU_OUTPUT_HEIGHT;
}

#endif
