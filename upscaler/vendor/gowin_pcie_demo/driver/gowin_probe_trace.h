/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GOWIN_PROBE_TRACE_H
#define GOWIN_PROBE_TRACE_H
#include "gowin_pcie_snapshot.h"

/* Four 16-bit reads only. In particular, this plan never walks capabilities,
 * reads AER or reads an adjacent W1C control/status register as a dword. */
#define GOWIN_PROBE_RECORDS 32
#define GOWIN_PROBE_CAPTURE_NS 5000000ULL
enum gowin_probe_field {
    GPP_PCI_STATUS, GPP_DEVSTA, GPP_LNKSTA, GPP_COMMAND, GPP_FIELDS
};

struct gowin_probe_record {
    const char *checkpoint;
    int action_rc;
    struct gowin_pcie_reading field[GPP_FIELDS];
    uint64_t start_ns;
    uint64_t end_ns;
    unsigned int reads;
    unsigned int bar_offset;
    uint32_t bar_value;
    bool budget_hit;
    bool bar_valid;
};

struct gowin_probe_trace {
    struct gowin_pcie_layout layout[GOWIN_PCIE_TARGETS];
    struct gowin_probe_record record[GOWIN_PROBE_RECORDS];
    unsigned int count;
    unsigned int logged;
    unsigned int dropped;
};

static inline bool gowin_probe_field_plan(const struct gowin_pcie_layout *l,
                        unsigned int field, unsigned int *offset)
{
    unsigned int off;

    if (!l->present || !l->cfg_size || l->cfg_size > 4096 || field >= GPP_FIELDS)
        return false;
    if (field == GPP_PCI_STATUS)
        off = 0x06;
    else if (field == GPP_COMMAND)
        off = 0x04;
    else {
        if (l->pcie_cap < 0x40 || l->pcie_cap > 0xec || (l->pcie_cap & 3))
            return false;
        off = l->pcie_cap + (field == GPP_DEVSTA ? 0x0a : 0x12);
    }
    if (off >= l->cfg_size || 2 > l->cfg_size - off)
        return false;
    *offset = off;
    return true;
}

/* Bounded append: once full, retain all earlier evidence and perform no reads.
 * The 5 ms budget is checked between accesses; an individual kernel config
 * access is non-interruptible. An overrun still preserves its returned value. */
static inline void gowin_probe_capture(struct gowin_probe_trace *trace,
                        const struct gowin_pcie_reader *reader,
                        const char *checkpoint, int action_rc, bool bar_valid,
                        unsigned int bar_offset, uint32_t bar_value)
{
    struct gowin_probe_record *r;
    unsigned int field;
    uint64_t now;

    if (trace->count >= GOWIN_PROBE_RECORDS) {
        if (trace->dropped != ~0u)
            ++trace->dropped;
        return;
    }
    r = &trace->record[trace->count++];
    r->checkpoint = checkpoint;
    r->action_rc = action_rc;
    r->bar_valid = bar_valid;
    r->bar_offset = bar_offset;
    r->bar_value = bar_value;
    r->reads = 0;
    r->budget_hit = false;
    r->start_ns = reader->now_ns(reader->context);
    for (field = 0; field < GPP_FIELDS; ++field) {
        unsigned int target = field == GPP_COMMAND ? 1 : 0;
        struct gowin_pcie_reading *v = &r->field[field];

        v->offset = 0;
        v->width = 2;
        v->state = GPC_UNAVAILABLE;
        v->rc = 0;
        v->value = 0;
        if (!gowin_probe_field_plan(&trace->layout[target], field, &v->offset))
            continue;
        if (!r->budget_hit) {
            now = reader->now_ns(reader->context);
            r->budget_hit = now < r->start_ns ||
                           now - r->start_ns >= GOWIN_PROBE_CAPTURE_NS;
        }
        if (r->budget_hit) {
            v->state = GPC_BUDGET;
            continue;
        }
        v->rc = reader->read(reader->context, target, v->offset, 2, &v->value);
        ++r->reads;
        v->state = v->rc == 0 ? GPC_READ_OK : GPC_READ_ERROR;
    }
    r->end_ns = reader->now_ns(reader->context);
    if (r->end_ns < r->start_ns ||
        r->end_ns - r->start_ns >= GOWIN_PROBE_CAPTURE_NS)
        r->budget_hit = true;
}
#endif
