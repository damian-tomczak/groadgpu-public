/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GOWIN_DMA_STATUS_H
#define GOWIN_DMA_STATUS_H
#ifdef __KERNEL__
#include <linux/types.h>
#else
#include <stdbool.h>
#include <stdint.h>
#endif

#define GOWIN_CHANNEL_MASK 0x00010001u
#define GOWIN_GLOBAL_ENABLE 0x00000001u
#define GOWIN_DMA_IDLE 0xc0000000u

struct gowin_stop_snapshot {
    uint32_t ctrl;
    uint32_t channels;
    uint32_t irq_enable;
    uint32_t h2c_status;
    uint32_t c2h_status;
};

/* The original application's CTRL |= 1 identifies enable bit 0. Bit 1
 * selects MSI mode in the original driver; unrelated readable bits must not
 * be mistaken for an enabled engine. A successful read is required for every
 * sampled register. This predicate does NOT establish DMA completion. */
static inline bool gowin_stop_confirmed(const struct gowin_stop_snapshot *s)
{
    return s->ctrl != 0xffffffffu && s->channels != 0xffffffffu &&
           s->irq_enable != 0xffffffffu && s->h2c_status != 0xffffffffu &&
           s->c2h_status != 0xffffffffu &&
           !(s->ctrl & GOWIN_GLOBAL_ENABLE) &&
           !(s->channels & GOWIN_CHANNEL_MASK) &&
           !(s->irq_enable & GOWIN_CHANNEL_MASK);
}

static inline bool gowin_channel_idle(uint32_t status)
{
    return status != 0xffffffffu && (status & GOWIN_DMA_IDLE) == GOWIN_DMA_IDLE;
}

#endif
