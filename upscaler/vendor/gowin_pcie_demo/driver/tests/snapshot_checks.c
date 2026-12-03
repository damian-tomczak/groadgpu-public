/* SPDX-License-Identifier: GPL-2.0 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../gowin_pcie_snapshot.h"

struct fake_config {
    uint64_t clock;
    uint64_t cost;
    unsigned int reads;
    unsigned int fail_at;
    unsigned int all_ones_at;
    unsigned int last_target;
    bool reverse_clock;
};

static uint64_t fake_now(void *context)
{
    struct fake_config *f = context;

    return f->clock;
}

static int fake_read(void *context, unsigned int target, unsigned int offset,
                     unsigned int width, uint32_t *value)
{
    struct fake_config *f = context;

    assert(target < GOWIN_PCIE_TARGETS);
    assert(target >= f->last_target); /* upstream before endpoint */
    assert(width == 2 || width == 4);
    assert(!(offset & (width - 1)));
    assert(offset <= 4096 - width);
    f->last_target = target;
    ++f->reads;
    if (f->reverse_clock)
        f->clock = 0;
    else
        f->clock += f->cost;
    *value = f->reads == f->all_ones_at ? (width == 2 ? 0xffffu : 0xffffffffu) :
             (target << 24) | (width << 16) | offset;
    if (f->reads == f->fail_at) {
        *value = 0xdecafbad;
        return 0x86; /* PCIBIOS_DEVICE_NOT_FOUND, preserved verbatim */
    }
    return 0;
}

static struct gowin_pcie_layout full_layout(bool root)
{
    const struct gowin_pcie_layout result = {
        .cfg_size = 4096, .pcie_cap = 0x40, .aer_cap = 0x200,
        .present = true, .bridge = root, .root = root,
    };

    return result;
}

static void check_plan(void)
{
    struct gowin_pcie_layout l = full_layout(true);
    const unsigned int offsets[GPC_FIELD_COUNT] = {
        0, 4, 0x1e, 0x48, 0x50, 0x100,
        0x204, 0x208, 0x20c, 0x210, 0x214, 0x218,
        0x21c, 0x220, 0x224, 0x228, 0x22c, 0x230, 0x234,
    };
    unsigned int offset, width;

    for (unsigned int i = 0; i < GPC_FIELD_COUNT; ++i) {
        assert(gowin_pcie_field_plan(&l, i, &offset, &width));
        assert(offset == offsets[i]);
        assert(width == (i == GPC_SECONDARY_STATUS ? 2u : 4u));
        /* Each individual field must fit, including its final byte. */
        l.cfg_size = offset + width - 1;
        assert(!gowin_pcie_field_plan(&l, i, &offset, &width));
        l.cfg_size = offsets[i] + (i == GPC_SECONDARY_STATUS ? 2u : 4u);
        assert(gowin_pcie_field_plan(&l, i, &offset, &width));
        l.cfg_size = 4096;
    }
    assert(!gowin_pcie_field_plan(&l, GPC_FIELD_COUNT, &offset, &width));
    l.present = false;
    assert(!gowin_pcie_field_plan(&l, GPC_ID, &offset, &width));
    l = full_layout(false);
    assert(!gowin_pcie_field_plan(&l, GPC_SECONDARY_STATUS, &offset, &width));
    for (unsigned int i = GPC_AER_ROOT_COMMAND; i < GPC_FIELD_COUNT; ++i)
        assert(!gowin_pcie_field_plan(&l, i, &offset, &width));
    l.cfg_size = 256;
    for (unsigned int i = GPC_EXT_HEADER; i < GPC_FIELD_COUNT; ++i)
        assert(!gowin_pcie_field_plan(&l, i, &offset, &width));
    l = full_layout(true);
    l.pcie_cap = 0;
    l.aer_cap = 0;
    assert(!gowin_pcie_field_plan(&l, GPC_DEVCTL_STATUS, &offset, &width));
    assert(!gowin_pcie_field_plan(&l, GPC_AER_UE_STATUS, &offset, &width));
    /* A raw ext header remains useful when no AER capability was found. */
    assert(gowin_pcie_field_plan(&l, GPC_EXT_HEADER, &offset, &width));
    const unsigned int bad_caps[] = {1, 0x3c, 0x41, 0xf0, 0x100, 0xffffffff};
    for (unsigned int i = 0; i < sizeof(bad_caps) / sizeof(bad_caps[0]); ++i) {
        l.pcie_cap = bad_caps[i];
        assert(!gowin_pcie_field_plan(&l, GPC_LINKCTL_STATUS, &offset, &width));
    }
    l.aer_cap = 0xfffffffc;
    assert(!gowin_pcie_field_plan(&l, GPC_AER_UE_STATUS, &offset, &width));
    l.aer_cap = 0x201;
    assert(!gowin_pcie_field_plan(&l, GPC_AER_UE_STATUS, &offset, &width));
    l.aer_cap = 0xffc;
    assert(!gowin_pcie_field_plan(&l, GPC_AER_UE_STATUS, &offset, &width));
    l.cfg_size = 0xffffffff;
    assert(!gowin_pcie_field_plan(&l, GPC_ID, &offset, &width));
}

static void check_capture(void)
{
    struct gowin_pcie_layout layout[GOWIN_PCIE_TARGETS] = {
        full_layout(true), full_layout(false),
    };
    struct gowin_pcie_snapshot s;
    struct fake_config f = {.clock = 100, .cost = 1000, .fail_at = 2,
                             .all_ones_at = 3};
    const struct gowin_pcie_reader reader = {
        .now_ns = fake_now, .read = fake_read, .context = &f,
    };

    memset(&s, 0xa5, sizeof(s)); /* capture must overwrite previous evidence */
    gowin_pcie_capture(&s, layout, &reader);
    assert(s.reads == 34 && f.reads == 34 && !s.budget_hit);
    assert(s.reads <= GOWIN_PCIE_TARGETS * GPC_FIELD_COUNT);
    assert(s.start_ns == 100 && s.end_ns == 34100);
    assert(s.field[0][GPC_ID].state == GPC_READ_OK);
    assert(s.field[0][GPC_COMMAND_STATUS].state == GPC_READ_ERROR);
    assert(s.field[0][GPC_COMMAND_STATUS].rc == 0x86);
    assert(s.field[0][GPC_COMMAND_STATUS].value == 0xdecafbadu);
    assert(s.field[0][GPC_SECONDARY_STATUS].state == GPC_READ_OK);
    assert(s.field[0][GPC_SECONDARY_STATUS].value == 0xffffu);
    assert(s.field[1][GPC_ID].state == GPC_READ_OK); /* errors do not erase/retry */
    assert(s.field[1][GPC_SECONDARY_STATUS].state == GPC_UNAVAILABLE);
    assert(s.field[1][GPC_SECONDARY_STATUS].value == 0);

    /* Even the largest allowed plan never exceeds 38 config accesses. */
    layout[1] = full_layout(true);
    f = (struct fake_config){.cost = 1};
    gowin_pcie_capture(&s, layout, &reader);
    assert(s.reads == GOWIN_PCIE_TARGETS * GPC_FIELD_COUNT && f.reads == 38);
    layout[1] = full_layout(false);

    /* Global budget includes both devices, preserves the last completed read,
     * and prevents all later reads without pretending those reads succeeded. */
    f = (struct fake_config){.clock = 200, .cost = 2000000, .fail_at = 2};
    gowin_pcie_capture(&s, layout, &reader);
    assert(s.reads == 3 && f.reads == 3 && s.budget_hit);
    assert(s.end_ns == 6000200);
    assert(s.field[0][GPC_COMMAND_STATUS].state == GPC_READ_ERROR);
    assert(s.field[0][GPC_COMMAND_STATUS].value == 0xdecafbadu);
    assert(s.field[0][GPC_SECONDARY_STATUS].state == GPC_READ_OK);
    assert(s.field[0][GPC_DEVCTL_STATUS].state == GPC_BUDGET);
    assert(s.field[1][GPC_ID].state == GPC_BUDGET);
    assert(s.field[1][GPC_SECONDARY_STATUS].state == GPC_UNAVAILABLE);

    /* Missing capabilities/devices never cause speculative config reads. */
    memset(layout, 0, sizeof(layout));
    layout[1] = (struct gowin_pcie_layout){.present = true, .cfg_size = 256};
    f = (struct fake_config){.cost = 1};
    gowin_pcie_capture(&s, layout, &reader);
    assert(s.reads == 2 && f.reads == 2);
    assert(s.field[0][GPC_ID].state == GPC_UNAVAILABLE);
    assert(s.field[1][GPC_ID].state == GPC_READ_OK);
    assert(s.field[1][GPC_DEVCTL_STATUS].state == GPC_UNAVAILABLE);
    assert(s.field[1][GPC_EXT_HEADER].state == GPC_UNAVAILABLE);
    assert(s.field[1][GPC_AER_UE_STATUS].state == GPC_UNAVAILABLE);

    /* A clock anomaly cannot create an unbounded deadline. */
    f = (struct fake_config){.clock = 200, .reverse_clock = true};
    gowin_pcie_capture(&s, layout, &reader);
    assert(s.reads == 1 && s.budget_hit);
    assert(s.field[1][GPC_ID].state == GPC_READ_OK);
    assert(s.field[1][GPC_COMMAND_STATUS].state == GPC_BUDGET);

    /* Mark over-budget even if the last available config read itself exceeds
     * the budget; it cannot be interrupted and its evidence remains retained. */
    layout[1].cfg_size = 4;
    f = (struct fake_config){.clock = 100, .cost = GOWIN_PCIE_CAPTURE_NS + 1};
    gowin_pcie_capture(&s, layout, &reader);
    assert(s.reads == 1 && s.budget_hit);
    assert(s.field[1][GPC_ID].state == GPC_READ_OK);
}

int main(void)
{
    check_plan();
    check_capture();
    puts("PASS: PCIe snapshot field bounds, missing caps, read errors and bounded partial captures");
    return 0;
}
