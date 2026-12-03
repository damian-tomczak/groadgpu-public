/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GOWIN_DMA_ADDRESS_H
#define GOWIN_DMA_ADDRESS_H
#ifdef __KERNEL__
#include <linux/types.h>
#else
#include <stdbool.h>
#include <stdint.h>
#endif

static inline bool gowin_dma_address_bits_valid(unsigned int bits)
{
    return bits == 32 || bits == 64;
}

/* Check the complete device-visible range without overflowing address+size. */
static inline bool gowin_dma_buffer_fits(unsigned int bits, uint64_t address,
                                        uint64_t size)
{
    uint64_t mask;

    if (!gowin_dma_address_bits_valid(bits) || !size)
        return false;
    mask = bits == 32 ? 0xffffffffULL : ~(uint64_t)0;
    return address <= mask && size - 1 <= mask - address;
}
#endif
