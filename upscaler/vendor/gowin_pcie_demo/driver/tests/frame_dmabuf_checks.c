/* SPDX-License-Identifier: GPL-2.0 */
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include "../gowin_frame_dmabuf.h"

_Static_assert(sizeof(struct gowin_frame_export) == 40, "fixed export ABI");
_Static_assert(offsetof(struct gowin_frame_export, size) == 24, "aligned size");
_Static_assert(offsetof(struct gowin_frame_export, dma_address) == 32, "aligned DMA");
_Static_assert(sizeof(struct gowin_frame_begin) == 16, "fixed begin ABI");
_Static_assert(sizeof(struct gowin_frame_end) == 24, "fixed end ABI");
_Static_assert(_IOC_SIZE(GOWIN_FRAME_EXPORT) == 40, "export ioctl size");
_Static_assert(_IOC_SIZE(GOWIN_FRAME_BEGIN) == 16, "begin ioctl size");
_Static_assert(_IOC_SIZE(GOWIN_FRAME_END) == 24, "end ioctl size");

static void walk_frame(uint64_t allocation, unsigned content_y)
{
    const uint64_t base = allocation + (uint64_t)content_y * GOWIN_FRAME_STRIDE;
    uint32_t covered = 0;

    while (covered < GOWIN_FRAME_CONTENT_BYTES) {
        const uint64_t address = base + covered;
        uint32_t bytes = GOWIN_FRAME_CONTENT_BYTES - covered;
        const uint32_t page_left = 4096u - (uint32_t)(address & 4095u);

        if (bytes > GOWIN_FRAME_DMA_MAX_BYTES)
            bytes = GOWIN_FRAME_DMA_MAX_BYTES;
        if (bytes > page_left)
            bytes = page_left;
        assert(gowin_frame_descriptor_valid(base, covered, address, bytes));
        assert(!gowin_frame_descriptor_valid(base, covered, address + 32, bytes));
        assert(!gowin_frame_descriptor_valid(base, covered, address, 0));
        assert(!gowin_frame_descriptor_valid(base, covered, address, bytes - 1));
        assert(!gowin_frame_descriptor_valid(base, covered, address + 1, bytes));
        if (covered)
            assert(!gowin_frame_descriptor_valid(base, covered, address - 32, bytes));
        covered += bytes;
    }
    assert(covered == GOWIN_FRAME_CONTENT_BYTES);
    assert(!gowin_frame_descriptor_valid(base, covered, base + covered, 32));
    assert(!gowin_frame_descriptor_valid(base, UINT32_MAX, base, 32));
}

int main(void)
{
    const uint64_t allocations[] = {0, UINT64_C(0x100000000),
                                    UINT64_C(0xfffffffff0000000)};
    unsigned int height, content_y, i;

    assert(!gowin_frame_layout_valid(0, 0));
    assert(!gowin_frame_layout_valid(719, 0));
    assert(!gowin_frame_layout_valid(769, 0));
    assert(!gowin_frame_layout_valid(UINT32_MAX, UINT32_MAX));
    for (height = 720; height <= 768; ++height) {
        for (content_y = 0; content_y <= height - 720; ++content_y)
            assert(gowin_frame_layout_valid(height, content_y));
        assert(!gowin_frame_layout_valid(height, height - 719));
    }
    for (content_y = 0; content_y <= 48; ++content_y)
        for (i = 0; i < sizeof(allocations) / sizeof(allocations[0]); ++i)
            walk_frame(allocations[i], content_y);
    assert(!gowin_frame_descriptor_valid(0, 0, 0, 3040));
    assert(!gowin_frame_descriptor_valid(4064, 0, 4064, 64));
    assert(!gowin_frame_descriptor_valid(UINT64_MAX - 31, 32, 0, 32));
    puts("PASS: frame DMA-BUF fixed ABI, surface bounds, full coverage and4KiB fragments");
    return 0;
}
