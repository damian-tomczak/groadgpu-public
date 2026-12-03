/* SPDX-License-Identifier: GPL-2.0 */
#include <assert.h>
#include <stdio.h>
#include "../gowin_dma_status.h"
#include "../gowin_dma_address.h"

int main(void)
{
    const struct gowin_stop_snapshot disabled = {
        .ctrl = 0, .channels = 0, .irq_enable = 0,
        .h2c_status = 0xc0000000u, .c2h_status = 0xc0000000u,
    };
    struct gowin_stop_snapshot s = disabled;
    assert(gowin_stop_confirmed(&s));
    /* Regression: MSI mode/other read-only bits do not mean DMA enabled. */
    s.ctrl = 2;
    assert(gowin_stop_confirmed(&s));
    s.ctrl = 0xa5a50002u;
    assert(gowin_stop_confirmed(&s));
    s.ctrl |= 1;
    assert(!gowin_stop_confirmed(&s));
    s = disabled;
    s.channels = 1;
    assert(!gowin_stop_confirmed(&s));
    s.channels = 0x10000;
    assert(!gowin_stop_confirmed(&s));
    s = disabled;
    s.irq_enable = 1;
    assert(!gowin_stop_confirmed(&s));
    s.irq_enable = 0x10000;
    assert(!gowin_stop_confirmed(&s));
    /* A failed read cannot masquerade as a stopped/idle endpoint. */
#define CHECK_FAILED_READ(field) do { s = disabled; s.field = 0xffffffffu; \
    assert(!gowin_stop_confirmed(&s)); } while (0)
    CHECK_FAILED_READ(ctrl);
    CHECK_FAILED_READ(channels);
    CHECK_FAILED_READ(irq_enable);
    CHECK_FAILED_READ(h2c_status);
    CHECK_FAILED_READ(c2h_status);
    assert(gowin_channel_idle(0xc0000000u));
    assert(!gowin_channel_idle(0x80000000u));
    assert(!gowin_channel_idle(0x40000000u));
    assert(!gowin_channel_idle(0xffffffffu));
    /* Disable confirmation alone must not assert queue completion. */
    s = disabled;
    s.h2c_status = 0;
    assert(gowin_stop_confirmed(&s));
    assert(!gowin_channel_idle(s.h2c_status));
    assert(gowin_dma_address_bits_valid(32));
    assert(gowin_dma_address_bits_valid(64));
    const unsigned int invalid_bits[] = {0, 1, 31, 33, 63, 65, 255};
    for (unsigned int i = 0; i < sizeof(invalid_bits) / sizeof(invalid_bits[0]); ++i) {
        assert(!gowin_dma_address_bits_valid(invalid_bits[i]));
        assert(!gowin_dma_buffer_fits(invalid_bits[i], 0, 4096));
    }
    assert(gowin_dma_buffer_fits(32, 0, 4096));
    assert(gowin_dma_buffer_fits(32, UINT64_C(0xfffff000), 4096));
    assert(gowin_dma_buffer_fits(32, UINT64_C(0xffffffff), 1));
    assert(!gowin_dma_buffer_fits(32, UINT64_C(0xfffff000), 4097));
    assert(!gowin_dma_buffer_fits(32, UINT64_C(0x100000000), 1));
    assert(!gowin_dma_buffer_fits(32, 0, 0));
    assert(gowin_dma_buffer_fits(64, UINT64_C(0x100000000), 4096));
    assert(gowin_dma_buffer_fits(64, UINT64_MAX - 4095, 4096));
    assert(gowin_dma_buffer_fits(64, UINT64_MAX, 1));
    assert(!gowin_dma_buffer_fits(64, UINT64_MAX - 4095, 4097));
    assert(!gowin_dma_buffer_fits(64, UINT64_MAX, 2));
    assert(!gowin_dma_buffer_fits(64, UINT64_MAX, 0));
    puts("PASS: stop masks, failed reads, DMA idle, address widths and allocation bounds");
    return 0;
}
