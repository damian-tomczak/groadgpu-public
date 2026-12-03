/* SPDX-License-Identifier: GPL-2.0 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../gowin_probe_trace.h"

struct fake_config {
    uint64_t clock;
    uint64_t cost;
    unsigned int reads;
    unsigned int fail_at;
    unsigned int all_ones_at;
    bool reverse_clock;
};

static uint64_t fake_now(void *context)
{
    return ((struct fake_config *)context)->clock;
}

static int fake_read(void *context, unsigned int target, unsigned int offset,
                     unsigned int width, uint32_t *value)
{
    struct fake_config *f = context;

    /* Only the four status/command WORD accesses are authorized. This catches
     * accidental adjacent-register reads, AER or arbitrary capability walks. */
    assert(width == 2);
    assert((target == 0 && (offset == 0x06 || offset == 0x4a || offset == 0x52)) ||
           (target == 1 && offset == 0x04));
    ++f->reads;
    f->clock = f->reverse_clock ? 0 : f->clock + f->cost;
    *value = f->reads == f->all_ones_at ? 0xffff : offset;
    if (f->reads == f->fail_at)
        return 0x86;
    return 0;
}

static struct gowin_probe_trace full_trace(void)
{
    const struct gowin_probe_trace t = {
        .layout = {
            {.present = true, .cfg_size = 4096, .pcie_cap = 0x40},
            {.present = true, .cfg_size = 256},
        },
    };

    return t;
}

static void check_plan(void)
{
    struct gowin_pcie_layout l = {
        .present = true, .cfg_size = 256, .pcie_cap = 0x40,
    };
    const unsigned int offsets[GPP_FIELDS] = {0x06, 0x4a, 0x52, 0x04};
    const unsigned int bad_caps[] = {0, 1, 0x3c, 0x41, 0xf0, 0xffffffff};
    unsigned int offset;

    for (unsigned int field = 0; field < GPP_FIELDS; ++field) {
        assert(gowin_probe_field_plan(&l, field, &offset));
        assert(offset == offsets[field]);
        l.cfg_size = offset + 1;
        assert(!gowin_probe_field_plan(&l, field, &offset));
        l.cfg_size = offsets[field] + 2;
        assert(gowin_probe_field_plan(&l, field, &offset));
        l.cfg_size = 256;
    }
    assert(!gowin_probe_field_plan(&l, GPP_FIELDS, &offset));
    for (unsigned int i = 0; i < sizeof(bad_caps) / sizeof(bad_caps[0]); ++i) {
        l.pcie_cap = bad_caps[i];
        assert(!gowin_probe_field_plan(&l, GPP_DEVSTA, &offset));
        assert(!gowin_probe_field_plan(&l, GPP_LNKSTA, &offset));
        assert(gowin_probe_field_plan(&l, GPP_PCI_STATUS, &offset));
    }
    l.cfg_size = 4097;
    assert(!gowin_probe_field_plan(&l, GPP_COMMAND, &offset));
    l.cfg_size = 0;
    assert(!gowin_probe_field_plan(&l, GPP_COMMAND, &offset));
    l.cfg_size = 256;
    l.present = false;
    assert(!gowin_probe_field_plan(&l, GPP_COMMAND, &offset));
}

static void check_capture(void)
{
    struct gowin_probe_trace t = full_trace();
    struct fake_config f = {.clock = 100, .cost = 1000, .fail_at = 2,
                             .all_ones_at = 3};
    const struct gowin_pcie_reader reader = {
        .now_ns = fake_now, .read = fake_read, .context = &f,
    };
    struct gowin_probe_record *r = &t.record[0];

    gowin_probe_capture(&t, &reader, "after_read", -5, true, 0x114, 0xffffffff);
    assert(t.count == 1 && !t.dropped);
    assert(!strcmp(r->checkpoint, "after_read") && r->action_rc == -5);
    assert(r->bar_valid && r->bar_offset == 0x114 && r->bar_value == 0xffffffff);
    assert(r->start_ns == 100 && r->end_ns == 4100 && !r->budget_hit);
    assert(r->reads == 4 && f.reads == 4);
    assert(r->field[GPP_DEVSTA].state == GPC_READ_ERROR);
    assert(r->field[GPP_DEVSTA].rc == 0x86 && r->field[GPP_DEVSTA].value == 0x4a);
    assert(r->field[GPP_LNKSTA].state == GPC_READ_OK);
    assert(r->field[GPP_LNKSTA].value == 0xffff);
    assert(r->field[GPP_COMMAND].state == GPC_READ_OK);

    /* Three completed reads exhaust the budget. Preserve previous failures and
     * all-ones returns without falsely claiming that the fourth access ran. */
    t = full_trace();
    f = (struct fake_config){.clock = 100, .cost = 2000000, .fail_at = 2,
                             .all_ones_at = 3};
    gowin_probe_capture(&t, &reader, "partial", 0, false, 0, 0);
    assert(r->reads == 3 && f.reads == 3 && r->budget_hit);
    assert(r->field[GPP_DEVSTA].state == GPC_READ_ERROR);
    assert(r->field[GPP_LNKSTA].value == 0xffff);
    assert(r->field[GPP_COMMAND].state == GPC_BUDGET);

    /* Missing root/capability is distinct from timeout, including when only
     * the endpoint command read overruns its non-interruptible access. */
    t = full_trace();
    t.layout[0].present = false;
    f = (struct fake_config){.clock = 100, .cost = GOWIN_PROBE_CAPTURE_NS + 1};
    gowin_probe_capture(&t, &reader, "no_root", 0, false, 0, 0);
    assert(r->reads == 1 && f.reads == 1 && r->budget_hit);
    assert(r->field[GPP_PCI_STATUS].state == GPC_UNAVAILABLE);
    assert(r->field[GPP_DEVSTA].state == GPC_UNAVAILABLE);
    assert(r->field[GPP_COMMAND].state == GPC_READ_OK);
    t = full_trace();
    t.layout[0].pcie_cap = 0;
    f = (struct fake_config){.cost = 1};
    gowin_probe_capture(&t, &reader, "no_cap", 0, false, 0, 0);
    assert(r->reads == 2 && !r->budget_hit);
    assert(r->field[GPP_DEVSTA].state == GPC_UNAVAILABLE);
    assert(r->field[GPP_LNKSTA].state == GPC_UNAVAILABLE);

    t = full_trace();
    f = (struct fake_config){.clock = 100, .reverse_clock = true};
    gowin_probe_capture(&t, &reader, "clock_backwards", 0, false, 0, 0);
    assert(r->reads == 1 && r->budget_hit);
    assert(r->field[GPP_DEVSTA].state == GPC_BUDGET);

    /* Additional calls cannot overwrite earlier evidence or cause another
     * config access after the fixed total record budget is exhausted. */
    t = full_trace();
    f = (struct fake_config){.cost = 1};
    for (unsigned int i = 0; i < GOWIN_PROBE_RECORDS + 3; ++i)
        gowin_probe_capture(&t, &reader, "bounded", 0, true, 0x114, i);
    assert(t.count == GOWIN_PROBE_RECORDS && t.dropped == 3);
    assert(f.reads == GOWIN_PROBE_RECORDS * 4);
    assert(t.record[0].bar_value == 0);
    assert(t.record[GOWIN_PROBE_RECORDS - 1].bar_value == GOWIN_PROBE_RECORDS - 1);
}

int main(void)
{
    check_plan();
    check_capture();
    puts("PASS: probe-only fixed word reads, preserved errors, missing fields, budgets and record cap");
    return 0;
}
