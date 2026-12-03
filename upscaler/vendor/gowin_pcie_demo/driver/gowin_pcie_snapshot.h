/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GOWIN_PCIE_SNAPSHOT_H
#define GOWIN_PCIE_SNAPSHOT_H
#ifdef __KERNEL__
#include <linux/types.h>
#else
#include <stdbool.h>
#include <stdint.h>
#endif

/* Fixed read plan, shared with the offline tests. No capability walking,
 * retries or writes are allowed in the capture path. Target 0 is upstream. */
#define GOWIN_PCIE_TARGETS 2
#define GOWIN_PCIE_CAPTURE_NS 5000000ULL
enum gowin_pcie_field {
    GPC_ID, GPC_COMMAND_STATUS, GPC_SECONDARY_STATUS,
    GPC_DEVCTL_STATUS, GPC_LINKCTL_STATUS, GPC_EXT_HEADER,
    GPC_AER_UE_STATUS, GPC_AER_UE_MASK, GPC_AER_UE_SEVERITY,
    GPC_AER_CE_STATUS, GPC_AER_CE_MASK, GPC_AER_CAP,
    GPC_AER_HEADER0, GPC_AER_HEADER1, GPC_AER_HEADER2, GPC_AER_HEADER3,
    GPC_AER_ROOT_COMMAND, GPC_AER_ROOT_STATUS, GPC_AER_SOURCE_ID,
    GPC_FIELD_COUNT
};

struct gowin_pcie_layout {
    unsigned int cfg_size;
    unsigned int pcie_cap;
    unsigned int aer_cap;
    bool present;
    bool bridge;
    bool root;
};

enum gowin_pcie_read_state {
    GPC_UNAVAILABLE, GPC_BUDGET, GPC_READ_OK, GPC_READ_ERROR
};

struct gowin_pcie_reading {
    unsigned int offset;
    unsigned int width;
    enum gowin_pcie_read_state state;
    int rc;
    uint32_t value;
};

struct gowin_pcie_snapshot {
    struct gowin_pcie_reading field[GOWIN_PCIE_TARGETS][GPC_FIELD_COUNT];
    uint64_t start_ns;
    uint64_t end_ns;
    unsigned int reads;
    bool budget_hit;
};

struct gowin_pcie_reader {
    uint64_t (*now_ns)(void *context);
    int (*read)(void *context, unsigned int target, unsigned int offset,
                unsigned int width, uint32_t *value);
    void *context;
};

static inline bool gowin_pcie_field_plan(const struct gowin_pcie_layout *l,
                    unsigned int field, unsigned int *offset,
                    unsigned int *width)
{
    unsigned int off, size = 4;

    if (!l->present || !l->cfg_size || l->cfg_size > 4096 ||
        field >= GPC_FIELD_COUNT)
        return false;
    if (field == GPC_ID)
        off = 0;
    else if (field == GPC_COMMAND_STATUS)
        off = 4;
    else if (field == GPC_SECONDARY_STATUS) {
        if (!l->bridge)
            return false;
        off = 0x1e;
        size = 2;
    } else if (field == GPC_DEVCTL_STATUS || field == GPC_LINKCTL_STATUS) {
        if (l->pcie_cap < 0x40 || l->pcie_cap > 0xec || (l->pcie_cap & 3))
            return false;
        off = l->pcie_cap + (field == GPC_DEVCTL_STATUS ? 0x08 : 0x10);
    } else if (field == GPC_EXT_HEADER)
        off = 0x100;
    else {
        if (l->aer_cap < 0x100 || l->aer_cap >= 4096 || (l->aer_cap & 3))
            return false;
        if (field >= GPC_AER_ROOT_COMMAND && !l->root)
            return false;
        off = l->aer_cap + 4 * (1 + field - GPC_AER_UE_STATUS);
    }
    if (off >= l->cfg_size || size > l->cfg_size - off)
        return false;
    *offset = off;
    *width = size;
    return true;
}

/* The budget is checked between calls: a single PCI config access cannot be
 * interrupted by this helper. Values and return codes from earlier reads are
 * retained on a later read failure/budget expiry. rc is a config-access result,
 * not a DMA completion status. Even rc == 0 may return an all-ones value. */
static inline void gowin_pcie_capture(struct gowin_pcie_snapshot *s,
                    const struct gowin_pcie_layout layout[GOWIN_PCIE_TARGETS],
                    const struct gowin_pcie_reader *reader)
{
    unsigned int target, field;
    uint64_t now;

    s->reads = 0;
    s->budget_hit = false;
    s->start_ns = reader->now_ns(reader->context);
    for (target = 0; target < GOWIN_PCIE_TARGETS; ++target) {
        for (field = 0; field < GPC_FIELD_COUNT; ++field) {
            struct gowin_pcie_reading *v = &s->field[target][field];

            v->offset = 0;
            v->width = 0;
            v->value = 0;
            v->rc = 0;
            v->state = GPC_UNAVAILABLE;
            if (!gowin_pcie_field_plan(&layout[target], field,
                                      &v->offset, &v->width))
                continue;
            if (!s->budget_hit) {
                now = reader->now_ns(reader->context);
                s->budget_hit = now < s->start_ns ||
                               now - s->start_ns >= GOWIN_PCIE_CAPTURE_NS;
            }
            if (s->budget_hit) {
                v->state = GPC_BUDGET;
                continue;
            }
            v->rc = reader->read(reader->context, target, v->offset,
                                 v->width, &v->value);
            ++s->reads;
            v->state = v->rc == 0 ? GPC_READ_OK : GPC_READ_ERROR;
        }
    }
    s->end_ns = reader->now_ns(reader->context);
    /* Also report an overrun caused by the final, non-interruptible access. */
    if (s->end_ns < s->start_ns ||
        s->end_ns - s->start_ns >= GOWIN_PCIE_CAPTURE_NS)
        s->budget_hit = true;
}
#endif
