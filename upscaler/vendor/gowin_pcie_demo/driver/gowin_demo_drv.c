// ===========Oooo==========================================Oooo========
// =  Copyright (C) 2014 Shanghai Gowin Semiconductor Technology Co.,Ltd.
// =                     All rights reserved.
// =====================================================================
//
//  __      __      __
//  \ \    /  \    / /   [File name   ] gowin_pcie_bar_chdev.v
//   \ \  / /\ \  / /    [Description ] Source file for PCIE BAR driver
//    \ \/ /  \ \/ /     [Timestamp   ] 2022/11/30
//     \  /    \  /      [version     ] 1.0
//      \/      \/       
// --------------------------------------------------------------------
// Code Revision History :
// --------------------------------------------------------------------
// Ver: | Author        | Mod. Date  | Changes Made:
// V1.0 | Huang Mingtao | 2022/11/30 | Initial version
// ===========Oooo==========================================Oooo========

/*
 * GROADGPU diagnostic adaptation, 2026. Retains the vendor's native 64-bit
 * ioctl layout and DMA register protocol. This is a bounded, single-client
 * diagnostic driver, not a production DMA API. BAR mmap and PCI config writes
 * are intentionally unavailable: all DMA doorbells must pass through ioctl so
 * close/timeout cannot release memory while the FPGA still owns it.
 */
#include <linux/module.h>
#include <linux/cdev.h>
#include <linux/pci.h>
#include <linux/dma-mapping.h>
#include <linux/mm.h>
#include <linux/mutex.h>
#include <linux/kref.h>
#include <linux/delay.h>
#include <linux/interrupt.h>
#include <linux/capability.h>
#include <linux/uaccess.h>
#include <linux/version.h>
#include <linux/sizes.h>
#include <linux/ktime.h>
#include <linux/dma-buf.h>
#include <linux/dma-fence.h>
#include <linux/dma-resv.h>
#include <linux/file.h>
#include <linux/iosys-map.h>
#include <linux/scatterlist.h>
#include <linux/sched/signal.h>
#include "../include/gowin_pcie_bar_drv_uapi.h"
#include "gowin_dma_status.h"
#include "gowin_dma_address.h"
#include "gowin_pcie_snapshot.h"
#include "gowin_probe_trace.h"
#include "gowin_gen2_startup.h"
#include "gowin_frame_dmabuf.h"
#include "gowin_native_dma.h"
#include "gowin_stream_read.h"

#define DEVICE_NAME "gowin_pcie_demo"
#ifdef GROADGPU_TANG_RELEASE
#define DRIVER_NAME KBUILD_MODNAME
#else
#define DRIVER_NAME DEVICE_NAME
#endif
#define DMA_CONTEXTS 16
#define DMA_MAX_BYTES SZ_4M
#define CHANNEL_MASK GOWIN_CHANNEL_MASK

struct gowin_frame_buffer;

struct dma_context {
    void *cpu;
    dma_addr_t dma;
    size_t size;
    atomic_t mappings;
    struct gowin_frame_buffer *frame;
};

struct gowin_frame_fence {
    struct dma_fence base;
    spinlock_t lock;
};

struct gowin_frame_buffer {
    struct gowin_data *owner;
    struct dma_context *allocation;
    struct dma_buf *dmabuf;
    struct gowin_frame_fence *fence;
    u64 generation, fence_context, last_frame, active_frame;
    u32 slot, surface_height, content_y, covered;
    bool active, driver_reference;
};

enum pcie_capture_phase { PCIE_BASELINE, PCIE_PRE_QUIESCE, PCIE_POST_QUIESCE,
                          PCIE_PHASES };

/* Heap storage remains owned by the device (including on quarantine). Each
 * target owns a PCI reference; capability offsets are discovered only at bind. */
struct gowin_pcie_telemetry {
    struct pci_dev *target[GOWIN_PCIE_TARGETS];
    struct gowin_pcie_layout layout[GOWIN_PCIE_TARGETS];
    struct gowin_pcie_snapshot snapshot[PCIE_PHASES];
    bool captured[PCIE_PHASES];
    bool logged;
};

struct gowin_probe_diagnostics {
    struct pci_dev *target[GOWIN_PCIE_TARGETS];
    struct gowin_probe_trace trace;
    bool active;
    bool complete;
};

struct gowin_data {
    struct pci_dev *pdev;
    void __iomem *bar;
    struct cdev cdev;
    struct class *class;
    struct device *device;
    dev_t number;
    struct kref refs;
    struct mutex mutex;
    struct gowin_pcie_telemetry *telemetry;
    struct gowin_probe_diagnostics probe;
    struct dma_context buffers[DMA_CONTEXTS];
    atomic64_t irq_count[2];
    wait_queue_head_t irq_wait[2];
    u64 descriptor_address[2];
    u32 descriptor_words[2];
    unsigned int triggered;
    unsigned int dma_address_bits;
    int selected;
    int irq;
    bool opened;
    bool removed;
    bool stopped;
    bool quarantined;
    bool irq_fault;
    bool stream_busy;
    u64 generation;
};

static void data_release(struct kref *ref);
static void frame_fail_all(struct gowin_data *d, int error);

/* Explicit BDF prevents binding a second card with the same example ID. */
static char *target_bdf;
module_param(target_bdf, charp, 0400);
MODULE_PARM_DESC(target_bdf, "Required domain:bus:slot.func of the Tang to test");
static bool probe_only;
module_param(probe_only, bool, 0444);
MODULE_PARM_DESC(probe_only,
    "Bind normally but reject every application open, including CAP_SYS_RAWIO");
static bool auto_gen2 = true;
module_param(auto_gen2, bool, 0444);
MODULE_PARM_DESC(auto_gen2,
    "Operational Gen1x4 startup: one guarded Gen2 retrain when root target is already Gen2; false keeps legacy diagnostics");
static bool probe_diagnostics;
module_param(probe_diagnostics, bool, 0444);
MODULE_PARM_DESC(probe_diagnostics,
    "Record bounded passive PCIe status checkpoints during bind and teardown");
static unsigned int dma_address_bits = 64;
module_param(dma_address_bits, uint, 0444);
MODULE_PARM_DESC(dma_address_bits,
    "Device-visible DMA address width: 32 or 64 (default 64, fallback to 32)");
static unsigned int effective_dma_address_bits;
static int reject_effective_dma_address_bits(const char *value,
                                            const struct kernel_param *kp)
{
    (void)value;
    (void)kp;
    return -EPERM;
}
static const struct kernel_param_ops effective_dma_address_bits_ops = {
    .set = reject_effective_dma_address_bits,
    .get = param_get_uint,
};
module_param_cb(effective_dma_address_bits, &effective_dma_address_bits_ops,
                &effective_dma_address_bits, 0444);
MODULE_PARM_DESC(effective_dma_address_bits,
    "Selected DMA address width of the bound device; 0 means unbound/unknown");
static atomic_t occupied = ATOMIC_INIT(0);

struct gen2_context {
    struct pci_dev *endpoint;
    struct pci_dev *root;
};

static int gen2_capture(void *context, struct gowin_gen2_state *s)
{
    struct gen2_context *c = context;
    struct pci_dev *ep = c->endpoint, *root = c->root;
    int rc;

    memset(s, 0, sizeof(*s));
    s->direct_root = root && pci_is_pcie(ep) && pci_is_pcie(root) &&
                    pci_pcie_type(root) == PCI_EXP_TYPE_ROOT_PORT;
    if (!s->direct_root)
        return 0;
#define G2_READ(call, field) do { rc = (call); if (rc) return -EIO; \
    if ((field) == (typeof(field))~0U) return -ENODEV; } while (0)
    G2_READ(pci_read_config_word(ep, PCI_COMMAND, &s->ep_command), s->ep_command);
    G2_READ(pcie_capability_read_word(ep, PCI_EXP_FLAGS, &s->ep_flags), s->ep_flags);
    G2_READ(pcie_capability_read_word(root, PCI_EXP_FLAGS, &s->root_flags), s->root_flags);
    G2_READ(pcie_capability_read_dword(ep, PCI_EXP_LNKCAP, &s->ep_cap), s->ep_cap);
    G2_READ(pcie_capability_read_dword(root, PCI_EXP_LNKCAP, &s->root_cap), s->root_cap);
    G2_READ(pcie_capability_read_word(ep, PCI_EXP_DEVSTA, &s->ep_status), s->ep_status);
    G2_READ(pcie_capability_read_word(root, PCI_EXP_DEVSTA, &s->root_status), s->root_status);
    G2_READ(pcie_capability_read_word(ep, PCI_EXP_LNKSTA, &s->ep_link), s->ep_link);
    G2_READ(pcie_capability_read_word(root, PCI_EXP_LNKSTA, &s->root_link), s->root_link);
    G2_READ(pcie_capability_read_word(ep, PCI_EXP_LNKCTL, &s->ep_ctl), s->ep_ctl);
    G2_READ(pcie_capability_read_word(root, PCI_EXP_LNKCTL, &s->root_ctl), s->root_ctl);
    if ((s->root_flags & PCI_EXP_FLAGS_VERS) >= 2)
        G2_READ(pcie_capability_read_word(root, PCI_EXP_LNKCTL2, &s->root_ctl2), s->root_ctl2);
#undef G2_READ
    return 0;
}

static int gen2_retrain_once(void *context, uint16_t expected_ctl)
{
    struct gen2_context *c = context;
    u16 link_ctl_now;

    if (pcie_capability_read_word(c->root, PCI_EXP_LNKCTL, &link_ctl_now) ||
        link_ctl_now != expected_ctl)
        return -EBUSY;
    /* Documented Linux locked 16-bit RMW; no LNKCTL2/status/reset write. */
    return pcie_capability_set_word(c->root, PCI_EXP_LNKCTL, PCI_EXP_LNKCTL_RL) ? -EIO : 0;
}

static uint64_t gen2_now_ms(void *context)
{
    (void)context;
    return ktime_get_ns() / NSEC_PER_MSEC;
}

static void gen2_sleep_ms(void *context, unsigned int milliseconds)
{
    (void)context;
    msleep(milliseconds);
}

static int operational_gen2_startup(struct pci_dev *pdev)
{
    struct gen2_context context = { pdev, pci_upstream_bridge(pdev) };
    struct gowin_gen2_io io = { &context, gen2_capture, gen2_retrain_once,
                               gen2_now_ms, gen2_sleep_ms };
    struct gowin_gen2_report report;
    int rc = gowin_gen2_startup(auto_gen2, probe_only, &io, &report);

    if (report.write_attempted || rc)
        dev_info(&pdev->dev,
            "Gen2 startup: rc=%d one_retrain=%u confirmed=%u samples=%u elapsed_ms=%llu ep_link=%04x root_link=%04x ep_devsta=%04x->%04x root_devsta=%04x->%04x; timing/PHY not qualified\n",
            rc, report.write_attempted, report.confirmed, report.samples,
            (unsigned long long)report.elapsed_ms, report.after.ep_link,
            report.after.root_link, report.before.ep_status, report.after.ep_status,
            report.before.root_status, report.after.root_status);
    else
        dev_info(&pdev->dev, "Gen2 startup: skipped policy=%u (auto_gen2=%u probe_only=%u)\n",
                 report.action, auto_gen2, probe_only);
    return rc;
}

static void pcie_telemetry_free(struct gowin_pcie_telemetry *t)
{
    unsigned int i;

    if (!t)
        return;
    for (i = 0; i < GOWIN_PCIE_TARGETS; ++i)
        pci_dev_put(t->target[i]);
    kfree(t);
}

/* No DMA has been enabled by this driver during this capability discovery. */
static void pcie_telemetry_init(struct gowin_data *d)
{
    struct gowin_pcie_telemetry *t;
    unsigned int i;

    t = kzalloc(sizeof(*t), GFP_KERNEL);
    if (!t) {
        dev_warn(&d->pdev->dev, "DMA_PCIE unavailable: snapshot allocation failed\n");
        return;
    }
    t->target[0] = pci_dev_get(pci_upstream_bridge(d->pdev));
    t->target[1] = pci_dev_get(d->pdev);
    for (i = 0; i < GOWIN_PCIE_TARGETS; ++i) {
        struct pci_dev *pdev = t->target[i];
        struct gowin_pcie_layout *l = &t->layout[i];

        if (!pdev)
            continue;
        l->present = true;
        l->cfg_size = pdev->cfg_size;
        l->pcie_cap = pci_pcie_cap(pdev);
        if (l->cfg_size >= 0x104)
            l->aer_cap = pci_find_ext_capability(pdev, PCI_EXT_CAP_ID_ERR);
        l->bridge = pdev->hdr_type == PCI_HEADER_TYPE_BRIDGE;
        l->root = pci_is_pcie(pdev) &&
                  (pci_pcie_type(pdev) == PCI_EXP_TYPE_ROOT_PORT ||
                   pci_pcie_type(pdev) == PCI_EXP_TYPE_RC_EC);
    }
    d->telemetry = t;
}

static uint64_t pcie_snapshot_now(void *context)
{
    (void)context;
    return ktime_get_ns();
}

/* Use kernel-cached topology and PCIe capability offsets only. The actual root
 * port may be above a switch; DMA telemetry's immediate-upstream target is
 * deliberately unchanged. No configuration accesses occur during this setup. */
static void probe_diagnostics_init(struct gowin_data *d)
{
    struct gowin_probe_diagnostics *p = &d->probe;
    struct pci_dev *bridge;
    unsigned int i;

    if (!probe_diagnostics)
        return;
    p->active = true;
    for (bridge = pci_upstream_bridge(d->pdev); bridge;
         bridge = pci_upstream_bridge(bridge)) {
        if (pci_is_pcie(bridge) &&
            pci_pcie_type(bridge) == PCI_EXP_TYPE_ROOT_PORT) {
            p->target[0] = pci_dev_get(bridge);
            break;
        }
    }
    p->target[1] = pci_dev_get(d->pdev);
    for (i = 0; i < GOWIN_PCIE_TARGETS; ++i) {
        struct pci_dev *pdev = p->target[i];
        struct gowin_pcie_layout *l = &p->trace.layout[i];

        if (!pdev)
            continue;
        l->present = true;
        l->cfg_size = pdev->cfg_size;
        l->pcie_cap = pci_pcie_cap(pdev);
    }
}

static int probe_config_read(void *context, unsigned int target,
                             unsigned int offset, unsigned int width,
                             uint32_t *value)
{
    struct gowin_probe_diagnostics *p = context;
    u16 word = 0xffff;
    int rc;

    if (width != 2)
        return -EINVAL;
    rc = pci_read_config_word(p->target[target], offset, &word);
    *value = word;
    return rc;
}

static void probe_record(struct gowin_data *d, const char *checkpoint,
                          int action_rc, bool bar_valid,
                          unsigned int bar_offset, u32 bar_value)
{
    struct gowin_probe_diagnostics *p = &d->probe;
    const struct gowin_pcie_reader reader = {
        .now_ns = pcie_snapshot_now, .read = probe_config_read, .context = p,
    };

    if (p->active)
        gowin_probe_capture(&p->trace, &reader, checkpoint, action_rc,
                            bar_valid, bar_offset, bar_value);
}

static void probe_checkpoint(struct gowin_data *d, const char *checkpoint, int rc)
{
    probe_record(d, checkpoint, rc, false, 0, 0);
}

/* Only format after bind/failure cleanup or remove has finished. Retain the
 * original records until data_release; teardown only prints appended records. */
static void probe_diagnostics_log(struct gowin_data *d, const char *outcome, int rc)
{
    static const char * const field_name[GPP_FIELDS] = {
        "pci_status", "devsta", "lnksta", "command",
    };
    static const char * const state_name[] = {
        "missing", "budget", "ok", "error",
    };
    struct gowin_probe_diagnostics *p = &d->probe;
    struct gowin_probe_trace *t = &p->trace;
    unsigned int seq, field;

    if (!p->active)
        return;
    dev_info(&d->pdev->dev,
        "PROBE_PCIE event=summary outcome=%s probe_only=%u rc=%d records=%u dropped=%u max_records=%u budget_ns=%llu upstream=%s endpoint=%s\n",
        outcome, probe_only, rc, t->count, t->dropped, GOWIN_PROBE_RECORDS,
        (unsigned long long)GOWIN_PROBE_CAPTURE_NS,
        p->target[0] ? pci_name(p->target[0]) : "none", pci_name(d->pdev));
    for (seq = t->logged; seq < t->count; ++seq) {
        const struct gowin_probe_record *r = &t->record[seq];

        dev_info(&d->pdev->dev,
            "PROBE_PCIE event=checkpoint seq=%u checkpoint=%s action_rc=%d start_ns=%llu end_ns=%llu reads=%u budget_hit=%u bar_valid=%u bar_offset=%03x bar_value=%08x\n",
            seq, r->checkpoint, r->action_rc,
            (unsigned long long)r->start_ns, (unsigned long long)r->end_ns,
            r->reads, r->budget_hit, r->bar_valid, r->bar_offset, r->bar_value);
        for (field = 0; field < GPP_FIELDS; ++field) {
            const struct gowin_pcie_reading *v = &r->field[field];

            dev_info(&d->pdev->dev,
                "PROBE_PCIE event=field seq=%u checkpoint=%s target=%s field=%s offset=%03x width=2 state=%s value=%04x rc=%d valid=%u all_ones=%u\n",
                seq, r->checkpoint, field == GPP_COMMAND ? "endpoint" : "upstream",
                field_name[field], v->offset, state_name[v->state], v->value,
                v->rc, v->state == GPC_READ_OK,
                (v->state == GPC_READ_OK || v->state == GPC_READ_ERROR) &&
                v->value == 0xffff);
        }
    }
    t->logged = t->count;
}

static int pcie_snapshot_read(void *context, unsigned int target,
                              unsigned int offset, unsigned int width,
                              uint32_t *value)
{
    struct gowin_pcie_telemetry *t = context;
    int rc;

    if (width == 2) {
        u16 word = 0xffff;

        rc = pci_read_config_word(t->target[target], offset, &word);
        *value = word;
    } else {
        u32 dword = 0xffffffff;

        rc = pci_read_config_dword(t->target[target], offset, &dword);
        *value = dword;
    }
    return rc;
}

static void pcie_telemetry_capture(struct gowin_data *d,
                                  enum pcie_capture_phase phase)
{
    struct gowin_pcie_telemetry *t = d->telemetry;
    const struct gowin_pcie_reader reader = {
        .now_ns = pcie_snapshot_now, .read = pcie_snapshot_read, .context = t,
    };

    if (!t || t->logged || t->captured[phase])
        return;
    gowin_pcie_capture(&t->snapshot[phase], t->layout, &reader);
    t->captured[phase] = true;
}

static void pcie_telemetry_baseline(struct gowin_data *d)
{
    struct gowin_pcie_telemetry *t = d->telemetry;

    if (!t)
        return;
    memset(t->captured, 0, sizeof(t->captured));
    t->logged = false;
    pcie_telemetry_capture(d, PCIE_BASELINE);
}

/* Format only after teardown and preserve the captured raw config values.
 * These are sequential observations, not an atomic or DMA-completion record. */
static void pcie_telemetry_log(struct gowin_data *d, const char *reason,
                              bool forced, unsigned int triggered, bool idle)
{
    static const char * const phase_name[PCIE_PHASES] = {
        "baseline", "pre-quiesce", "post-quiesce",
    };
    static const char * const field_name[GPC_FIELD_COUNT] = {
        "id", "command_status", "secondary_status", "devctl_status",
        "linkctl_status", "ext_header", "aer_ue_status", "aer_ue_mask",
        "aer_ue_severity", "aer_ce_status", "aer_ce_mask", "aer_cap_first",
        "aer_header0", "aer_header1", "aer_header2", "aer_header3",
        "aer_root_command", "aer_root_status", "aer_source_id",
    };
    struct gowin_pcie_telemetry *t = d->telemetry;
    unsigned int phase, target, field;

    if (!t || t->logged || !t->captured[PCIE_BASELINE])
        return;
    t->logged = true;
    dev_info(&d->pdev->dev,
        "DMA_PCIE reason=%s forced=%u triggered=%x quiesced=%u config_rc_is_not_dma_completion=1\n",
        reason, forced, triggered, idle);
    for (phase = 0; phase < PCIE_PHASES; ++phase) {
        const struct gowin_pcie_snapshot *s = &t->snapshot[phase];

        if (!t->captured[phase]) {
            dev_info(&d->pdev->dev, "DMA_PCIE phase=%s captured=0\n", phase_name[phase]);
            continue;
        }
        dev_info(&d->pdev->dev,
            "DMA_PCIE phase=%s start_ns=%llu end_ns=%llu reads=%u budget_ns=%llu budget_hit=%u\n",
            phase_name[phase], (unsigned long long)s->start_ns,
            (unsigned long long)s->end_ns, s->reads,
            (unsigned long long)GOWIN_PCIE_CAPTURE_NS, s->budget_hit);
        for (target = 0; target < GOWIN_PCIE_TARGETS; ++target) {
            const struct gowin_pcie_layout *l = &t->layout[target];
            unsigned int available = 0, valid = 0, errors = 0, skipped = 0;
            const char *name = t->target[target] ? pci_name(t->target[target]) : "none";

            for (field = 0; field < GPC_FIELD_COUNT; ++field) {
                enum gowin_pcie_read_state state = s->field[target][field].state;

                if (state != GPC_UNAVAILABLE)
                    available |= BIT(field);
                if (state == GPC_READ_OK)
                    valid |= BIT(field);
                else if (state == GPC_READ_ERROR)
                    errors |= BIT(field);
                else if (state == GPC_BUDGET)
                    skipped |= BIT(field);
            }
            dev_info(&d->pdev->dev,
                "DMA_PCIE phase=%s target=%s role=%s present=%u cfg_size=%u pcie_cap=%x aer_cap=%x available=%x valid=%x errors=%x skipped=%x\n",
                phase_name[phase], name, target ? "endpoint" : "upstream",
                l->present, l->cfg_size, l->pcie_cap, l->aer_cap,
                available, valid, errors, skipped);
            for (field = 0; field < GPC_FIELD_COUNT; ++field) {
                const struct gowin_pcie_reading *v = &s->field[target][field];

                if (v->state != GPC_READ_OK && v->state != GPC_READ_ERROR)
                    continue;
                dev_info(&d->pdev->dev,
                    "DMA_PCIE phase=%s target=%s field=%s offset=%03x width=%u value=%08x rc=%d valid=%u all_ones=%u\n",
                    phase_name[phase], name, field_name[field], v->offset,
                    v->width, v->value, v->rc, v->state == GPC_READ_OK,
                    v->value == (v->width == 2 ? 0xffff : 0xffffffff));
            }
        }
    }
}

static inline u32 reg_read(struct gowin_data *d, unsigned int offset)
{
    return readl(d->bar + offset);
}

static inline void reg_write(struct gowin_data *d, unsigned int offset, u32 value)
{
    writel(value, d->bar + offset);
}

/* Write only disable values and allow the register interface to settle.
 * Readback checks documented writable enable bits, never whole-word equality.
 * Even success here is not proof that posted DMA writes finished. */
static bool stop_engine(struct gowin_data *d, const char *stage)
{
    struct gowin_stop_snapshot s;
    unsigned long deadline = jiffies + msecs_to_jiffies(100);
    bool trace_first = d->probe.active && !d->probe.complete;

    reg_write(d, 0x008, 0);
    if (trace_first)
        probe_checkpoint(d, "after_stop_irq_write", 0);
    reg_write(d, 0x004, 0);
    if (trace_first)
        probe_checkpoint(d, "after_stop_channels_write", 0);
    reg_write(d, 0x000, 0);
    if (trace_first)
        probe_checkpoint(d, "after_stop_ctrl_write", 0);
    do {
        s.ctrl = reg_read(d, 0x000);
        if (trace_first)
            probe_record(d, "after_stop_ctrl_read", 0, true, 0x000, s.ctrl);
        s.channels = reg_read(d, 0x004);
        if (trace_first)
            probe_record(d, "after_stop_channels_read", 0, true, 0x004, s.channels);
        s.irq_enable = reg_read(d, 0x008);
        if (trace_first)
            probe_record(d, "after_stop_irq_read", 0, true, 0x008, s.irq_enable);
        s.h2c_status = reg_read(d, 0x114);
        if (trace_first)
            probe_record(d, "after_stop_h2c_read", 0, true, 0x114, s.h2c_status);
        s.c2h_status = reg_read(d, 0x214);
        if (trace_first)
            probe_record(d, "after_stop_c2h_read", 0, true, 0x214, s.c2h_status);
        trace_first = false;
        if (gowin_stop_confirmed(&s))
            return true;
        if (time_after_eq(jiffies, deadline))
            break;
        usleep_range(1000, 2000);
    } while (true);
    dev_err(&d->pdev->dev,
        "%s: disable readback unconfirmed: CTRL=%08x CHSW=%08x IRQ=%08x H2C=%08x C2H=%08x\n",
        stage, s.ctrl, s.channels, s.irq_enable, s.h2c_status, s.c2h_status);
    return false;
}

static void free_buffer(struct gowin_data *d, struct dma_context *b)
{
    /* DMA-BUF release owns exported storage, including compositor mappings. */
    if (b->frame)
        return;
    if (b->cpu) {
        dma_free_coherent(&d->pdev->dev, b->size, b->cpu, b->dma);
        b->cpu = NULL;
        b->size = 0;
        b->dma = 0;
    }
}

static void data_release(struct kref *ref)
{
    struct gowin_data *d = container_of(ref, struct gowin_data, refs);
    int i;
    for (i = 0; i < DMA_CONTEXTS; ++i)
        free_buffer(d, &d->buffers[i]);
    for (i = 0; i < GOWIN_PCIE_TARGETS; ++i)
        pci_dev_put(d->probe.target[i]);
    pcie_telemetry_free(d->telemetry);
    pci_dev_put(d->pdev);
    kfree(d);
}

/* Called with mutex held. Retain *both* DMA mapping and backing pages if the
 * encrypted engine cannot be shown to have drained. A sleep or clearing BME
 * alone is NOT an acknowledgement of cancellation. Reboot is then required.
 */
static int quiesce(struct gowin_data *d, bool force_quarantine, const char *reason)
{
    unsigned long deadline;
    unsigned int triggered = d->triggered;
    bool idle = !d->triggered;
    u16 command = 0xffff;
    int i;

    if (d->quarantined)
        return -EIO;
    if (d->stopped)
        return 0;
    if (d->removed)
        return -ENODEV;
    if (d->stream_busy)
        force_quarantine = true;
    for (i = 0; i < GOWIN_FRAME_SLOTS; ++i)
        if (d->buffers[2 + i].frame && d->buffers[2 + i].frame->active)
            force_quarantine = true;
    frame_fail_all(d, -ECANCELED);

    if (triggered)
        pcie_telemetry_capture(d, PCIE_PRE_QUIESCE);
    deadline = jiffies + msecs_to_jiffies(100);
    do {
        idle = !READ_ONCE(d->irq_fault);
        for (i = 0; i < 2; ++i) {
            u32 status;
            if (!(d->triggered & BIT(i)))
                continue;
            status = reg_read(d, i ? 0x214 : 0x114);
            if (!gowin_channel_idle(status))
                idle = false;
        }
        if (idle || time_after_eq(jiffies, deadline))
            break;
        usleep_range(1000, 2000);
    } while (true);

    if (!stop_engine(d, "quiesce"))
        idle = false;
    pci_clear_master(d->pdev);
    if (pci_read_config_word(d->pdev, PCI_COMMAND, &command) ||
        command == 0xffff || (command & PCI_COMMAND_MASTER))
        idle = false;
    if (!pci_wait_for_pending_transaction(d->pdev))
        idle = false;
    synchronize_irq(d->irq);
    /* The handler can discover a fault while synchronize_irq waits. */
    if (READ_ONCE(d->irq_fault))
        idle = false;
    /* Idle can be stale immediately after a posted doorbell. Only explicit
     * successful application validation authorizes normal quiescence after
     * work was submitted. A killed/timed-out client must never free its DMA
     * buffers merely because status reads as idle. */
    if (force_quarantine && d->triggered)
        idle = false;
    dma_rmb();
    pcie_telemetry_capture(d, PCIE_POST_QUIESCE);
    if (!idle) {
        d->quarantined = true;
        /* Keep the owner and storage alive even if the application is killed.
         * Do not use rmmod -f: this reference deliberately prevents unload. */
        __module_get(THIS_MODULE);
        kref_get(&d->refs);
        dev_err(&d->pdev->dev,
            "DMA drain unconfirmed; bus mastering disabled, buffers quarantined; reboot required\n");
        pcie_telemetry_log(d, reason, force_quarantine, triggered, false);
        return -EIO;
    }
    d->stopped = true;
    d->triggered = 0;
    dev_info(&d->pdev->dev, "DMA quiesced: channel queues idle, bus mastering disabled\n");
    pcie_telemetry_log(d, reason, force_quarantine, triggered, true);
    return 0;
}

static const char *frame_fence_driver(struct dma_fence *fence)
{
    return DRIVER_NAME;
}

static const char *frame_fence_timeline(struct dma_fence *fence)
{
    return "tang-frame-c2h";
}

static void frame_fence_release(struct dma_fence *fence)
{
    struct gowin_frame_fence *frame_fence =
        container_of(fence, struct gowin_frame_fence, base);

    kfree_rcu(frame_fence, base.rcu);
    module_put(THIS_MODULE);
}

static const struct dma_fence_ops frame_fence_ops = {
    .get_driver_name = frame_fence_driver,
    .get_timeline_name = frame_fence_timeline,
    .release = frame_fence_release,
};

/* The controlling device mutex protects frame ownership and fence pointers. */
static void frame_finish(struct gowin_frame_buffer *frame, int error)
{
    if (!frame->fence)
        return;
    if (error)
        dma_fence_set_error(&frame->fence->base, error);
    dma_fence_signal(&frame->fence->base);
    dma_fence_put(&frame->fence->base);
    frame->fence = NULL;
    frame->active = false;
}

static void frame_fail_all(struct gowin_data *d, int error)
{
    unsigned int i;

    for (i = 0; i < GOWIN_FRAME_SLOTS; ++i)
        if (d->buffers[2 + i].frame)
            frame_finish(d->buffers[2 + i].frame, error);
}

static struct sg_table *frame_map_dma_buf(struct dma_buf_attachment *attachment,
                                         enum dma_data_direction direction)
{
    struct gowin_frame_buffer *frame = attachment->dmabuf->priv;
    struct dma_context *b = frame->allocation;
    struct sg_table *table;
    int ret;

    table = kzalloc(sizeof(*table), GFP_KERNEL);
    if (!table)
        return ERR_PTR(-ENOMEM);
    ret = dma_get_sgtable(&frame->owner->pdev->dev, table, b->cpu,
                          b->dma, b->size);
    if (ret)
        goto free_table;
    ret = dma_map_sgtable(attachment->dev, table, direction, 0);
    if (ret)
        goto free_scatterlist;
    return table;
free_scatterlist:
    sg_free_table(table);
free_table:
    kfree(table);
    return ERR_PTR(ret);
}

static void frame_unmap_dma_buf(struct dma_buf_attachment *attachment,
                                struct sg_table *table,
                                enum dma_data_direction direction)
{
    dma_unmap_sgtable(attachment->dev, table, direction, 0);
    sg_free_table(table);
    kfree(table);
}

static int frame_mmap(struct dma_buf *dmabuf, struct vm_area_struct *vma)
{
    struct gowin_frame_buffer *frame = dmabuf->priv;
    struct dma_context *b = frame->allocation;

    if (vma->vm_pgoff || !(vma->vm_flags & VM_SHARED))
        return -EINVAL;
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 3, 0)
    vm_flags_set(vma, VM_DONTEXPAND | VM_DONTDUMP | VM_DONTCOPY);
#else
    vma->vm_flags |= VM_DONTEXPAND | VM_DONTDUMP | VM_DONTCOPY;
#endif
    return dma_mmap_coherent(&frame->owner->pdev->dev, vma,
                              b->cpu, b->dma, b->size);
}

static int frame_vmap(struct dma_buf *dmabuf, struct iosys_map *map)
{
    struct gowin_frame_buffer *frame = dmabuf->priv;

    iosys_map_set_vaddr(map, frame->allocation->cpu);
    return 0;
}

static void frame_vunmap(struct dma_buf *dmabuf, struct iosys_map *map)
{
    iosys_map_clear(map);
}

static void frame_release(struct dma_buf *dmabuf)
{
    struct gowin_frame_buffer *frame = dmabuf->priv;
    struct gowin_data *d = frame->owner;
    struct dma_context *b = frame->allocation;

    mutex_lock(&d->mutex);
    /* The driver retains its own DMA-BUF reference throughout a session.
     * Its release first ends/aborts any active write, then drops that ref. */
    WARN_ON_ONCE(frame->active || frame->driver_reference);
    b->frame = NULL;
    if (!d->quarantined)
        free_buffer(d, b);
    mutex_unlock(&d->mutex);
    kfree(frame);
    kref_put(&d->refs, data_release);
}

static const struct dma_buf_ops frame_dmabuf_ops = {
    .map_dma_buf = frame_map_dma_buf,
    .unmap_dma_buf = frame_unmap_dma_buf,
    .mmap = frame_mmap,
    .vmap = frame_vmap,
    .vunmap = frame_vunmap,
    .release = frame_release,
};

static int frame_session(struct gowin_data *d)
{
    if (d->removed)
        return -ENODEV;
    if (d->quarantined || READ_ONCE(d->irq_fault))
        return -EIO;
    if (!d->opened || d->stopped)
        return -ESHUTDOWN;
    return 0;
}

static struct gowin_frame_buffer *owned_frame(struct gowin_data *d, u32 slot)
{
    struct gowin_frame_buffer *frame;

    if (slot >= GOWIN_FRAME_SLOTS)
        return NULL;
    frame = d->buffers[2 + slot].frame;
    return frame && frame->generation == d->generation &&
           frame->driver_reference ? frame : NULL;
}

static long frame_export_ioctl(struct gowin_data *d, void __user *argument)
{
    struct gowin_frame_export p;
    struct gowin_frame_buffer *frame = NULL;
    struct dma_context *b;
    struct dma_buf *dmabuf = NULL;
    DEFINE_DMA_BUF_EXPORT_INFO(info);
    int fd, ret;

    if (copy_from_user(&p, argument, sizeof(p)))
        return -EFAULT;
    if (p.version != GOWIN_FRAME_ABI_VERSION || p.slot >= GOWIN_FRAME_SLOTS ||
        !gowin_frame_layout_valid(p.surface_height, p.content_y) ||
        p.fd != -1 || p.stride || p.size || p.dma_address)
        return -EINVAL;
    fd = get_unused_fd_flags(O_CLOEXEC);
    if (fd < 0)
        return fd;
    mutex_lock(&d->mutex);
    ret = frame_session(d);
    if (!ret && d->stream_busy)
        ret = -EBUSY;
    if (ret)
        goto unlock;
    /* Export all surfaces before the first submitted command. This keeps
     * allocation failures outside the DMA lifetime/quarantine interval. */
    if (d->triggered) {
        ret = -EBUSY;
        goto unlock;
    }
    b = &d->buffers[2 + p.slot];
    if (b->cpu) {
        ret = -EBUSY;
        goto unlock;
    }
    frame = kzalloc(sizeof(*frame), GFP_KERNEL);
    if (!frame) {
        ret = -ENOMEM;
        goto unlock;
    }
    b->size = PAGE_ALIGN((size_t)p.surface_height * GOWIN_FRAME_STRIDE);
    b->cpu = dma_alloc_coherent(&d->pdev->dev, b->size, &b->dma, GFP_KERNEL);
    if (!b->cpu) {
        b->size = 0;
        ret = -ENOMEM;
        goto free_frame;
    }
    if (!gowin_dma_buffer_fits(d->dma_address_bits, b->dma, b->size)) {
        ret = -ERANGE;
        goto free_allocation;
    }
    memset(b->cpu, 0, b->size);
    frame->owner = d;
    frame->allocation = b;
    frame->generation = d->generation;
    frame->fence_context = dma_fence_context_alloc(1);
    frame->slot = p.slot;
    frame->surface_height = p.surface_height;
    frame->content_y = p.content_y;
    info.ops = &frame_dmabuf_ops;
    info.size = b->size;
    info.flags = O_RDWR;
    info.priv = frame;
    dmabuf = dma_buf_export(&info);
    if (IS_ERR(dmabuf)) {
        ret = PTR_ERR(dmabuf);
        dmabuf = NULL;
        goto free_allocation;
    }
    frame->dmabuf = dmabuf;
    b->frame = frame;
    kref_get(&d->refs);
    p.fd = fd;
    p.stride = GOWIN_FRAME_STRIDE;
    p.size = b->size;
    p.dma_address = b->dma;
    if (copy_to_user(argument, &p, sizeof(p))) {
        ret = -EFAULT;
        goto unlock;
    }
    /* One reference belongs to this session, the initial reference to fd. */
    get_dma_buf(dmabuf);
    frame->driver_reference = true;
    mutex_unlock(&d->mutex);
    fd_install(fd, dmabuf->file);
    return 0;
free_allocation:
    free_buffer(d, b);
free_frame:
    kfree(frame);
unlock:
    mutex_unlock(&d->mutex);
    if (dmabuf)
        dma_buf_put(dmabuf);
    put_unused_fd(fd);
    return ret;
}

static int frame_wait_dependencies(struct dma_fence **fences, unsigned int count)
{
    const unsigned long deadline = jiffies + msecs_to_jiffies(2000);
    unsigned int i;
    int ret = 0;

    for (i = 0; i < count; ++i) {
        long waited;
        unsigned long now = jiffies;

        if (time_after_eq(now, deadline)) {
            ret = -ETIMEDOUT;
            break;
        }
        waited = dma_fence_wait_timeout(fences[i], true, deadline - now);
        if (waited <= 0) {
            ret = waited < 0 ? (int)waited : -ETIMEDOUT;
            break;
        }
        ret = dma_fence_get_status(fences[i]);
        if (ret < 0)
            break;
        ret = 0;
    }
    for (i = 0; i < count; ++i)
        dma_fence_put(fences[i]);
    kfree(fences);
    return ret;
}

static int frame_begin_locked(struct gowin_data *d,
                               const struct gowin_frame_begin *p)
{
    struct gowin_frame_buffer *frame;
    struct gowin_frame_fence *fence;
    struct dma_fence **dependencies = NULL;
    unsigned int count = 0, i;
    int ret;

    if (p->version != GOWIN_FRAME_ABI_VERSION || !p->frame_id)
        return -EINVAL;
    frame = owned_frame(d, p->slot);
    if (!frame || p->frame_id <= frame->last_frame)
        return -EINVAL;
    for (i = 0; i < GOWIN_FRAME_SLOTS; ++i)
        if (d->buffers[2 + i].frame && d->buffers[2 + i].frame->active)
            return -EBUSY;
    fence = kzalloc(sizeof(*fence), GFP_KERNEL);
    if (!fence)
        return -ENOMEM;
    spin_lock_init(&fence->lock);
    __module_get(THIS_MODULE);
    dma_fence_init(&fence->base, &frame_fence_ops, &fence->lock,
                    frame->fence_context, p->frame_id);
    ret = dma_resv_lock_interruptible(frame->dmabuf->resv, NULL);
    if (ret)
        goto put_fence;
    ret = dma_resv_get_fences(frame->dmabuf->resv, DMA_RESV_USAGE_READ,
                              &count, &dependencies);
    if (!ret)
        ret = dma_resv_reserve_fences(frame->dmabuf->resv, 1);
    if (!ret)
        dma_resv_add_fence(frame->dmabuf->resv, &fence->base,
                            DMA_RESV_USAGE_WRITE);
    dma_resv_unlock(frame->dmabuf->resv);
    if (ret) {
        for (i = 0; i < count; ++i)
            dma_fence_put(dependencies[i]);
        kfree(dependencies);
        goto put_fence;
    }
    ret = frame_wait_dependencies(dependencies, count);
    if (ret)
        goto put_fence;
    frame->fence = fence;
    frame->active = true;
    frame->active_frame = p->frame_id;
    frame->last_frame = p->frame_id;
    frame->covered = 0;
    return 0;
put_fence:
    dma_fence_set_error(&fence->base, ret);
    dma_fence_signal(&fence->base);
    dma_fence_put(&fence->base);
    return ret;
}

static int frame_end_locked(struct gowin_data *d,
                             const struct gowin_frame_end *p)
{
    struct gowin_frame_buffer *frame;
    int ret = p->error;
    unsigned int i;

    if (p->version != GOWIN_FRAME_ABI_VERSION || p->reserved ||
        p->error > 0 || p->error < -4095)
        return -EINVAL;
    frame = owned_frame(d, p->slot);
    if (!frame || !frame->active || p->frame_id != frame->active_frame)
        return -EINVAL;
    if (!ret && frame->covered != GOWIN_FRAME_CONTENT_BYTES)
        ret = -EPROTO;
    /* Ordered status reads follow the final descriptor. The userspace raw
     * protocol additionally validates its matching completion/fence packet.
     * Neither channel IDLE alone nor CPU reads of old pixels authorize END. */
    for (i = 0; !ret && i < 3; ++i) {
        u32 status = reg_read(d, 0x214);

        if (!gowin_channel_idle(status))
            ret = status == U32_MAX ? -EIO : -EBUSY;
    }
    dma_rmb();
    frame_finish(frame, ret);
    if (ret)
        quiesce(d, true, "frame-end-error");
    return ret;
}

static long frame_ioctl(struct gowin_data *d, unsigned int cmd,
                         void __user *argument)
{
    struct gowin_frame_begin begin;
    struct gowin_frame_end end;
    int ret;

    if (cmd == GOWIN_FRAME_EXPORT)
        return frame_export_ioctl(d, argument);
    if (cmd == GOWIN_FRAME_BEGIN) {
        if (copy_from_user(&begin, argument, sizeof(begin)))
            return -EFAULT;
    } else if (copy_from_user(&end, argument, sizeof(end))) {
        return -EFAULT;
    }
    mutex_lock(&d->mutex);
    ret = frame_session(d);
    if (!ret && d->stream_busy)
        ret = -EBUSY;
    if (!ret)
        ret = cmd == GOWIN_FRAME_BEGIN ? frame_begin_locked(d, &begin) :
                                        frame_end_locked(d, &end);
    mutex_unlock(&d->mutex);
    return ret;
}

/* Always bounded, including dead-link reads and an interrupt storm. */
static irqreturn_t handle_irq(int irq, void *arg)
{
    struct gowin_data *d = arg;
    int budget;
    bool handled = false;
    for (budget = 0; budget < 32; ++budget) {
        u32 status = reg_read(d, 0x010);
        if (status == 0xffffffff)
            break;
        status &= CHANNEL_MASK;
        if (!status)
            return handled ? IRQ_HANDLED : IRQ_NONE;
        handled = true;
        reg_write(d, 0x010, status);
        if (status & BIT(0)) {
            atomic64_inc(&d->irq_count[0]);
            wake_up_interruptible(&d->irq_wait[0]);
        }
        if (status & BIT(16)) {
            atomic64_inc(&d->irq_count[1]);
            wake_up_interruptible(&d->irq_wait[1]);
        }
    }
    WRITE_ONCE(d->irq_fault, true);
    disable_irq_nosync(irq);
    wake_up_interruptible(&d->irq_wait[0]);
    wake_up_interruptible(&d->irq_wait[1]);
    dev_err_ratelimited(&d->pdev->dev, "IRQ status unavailable or storm; IRQ disabled\n");
    return IRQ_HANDLED;
}

static int bar_read(struct gowin_data *d, struct gowin_iotcl_param *p)
{
    if (p->bar_idx != 0 || p->bar_type != 2 || (p->bar_offset & 3) ||
        p->bar_offset > 0x214)
        return -EINVAL;
    p->bar_dword = reg_read(d, p->bar_offset);
    if (p->bar_dword == 0xffffffff)
        return -EIO;
    dma_rmb();
    return 0;
}

static bool descriptor_owned(struct gowin_data *d, unsigned int channel,
                              u64 address, u32 words)
{
    u64 bytes = (u64)words * 4;
    int i;
    if (!bytes || bytes > DMA_MAX_BYTES || (address & 3))
        return false;
    for (i = 0; i < DMA_CONTEXTS; ++i) {
        struct dma_context *b = &d->buffers[i];
        if (b->cpu && address >= b->dma && bytes <= b->size &&
            address - b->dma <= b->size - bytes) {
            struct gowin_frame_buffer *frame = b->frame;

            if (frame) {
                u64 content_dma = b->dma +
                    (u64)frame->content_y * GOWIN_FRAME_STRIDE;

                return channel == 1 && frame->active &&
                    frame->driver_reference &&
                    frame->generation == d->generation &&
                    gowin_frame_descriptor_valid(content_dma, frame->covered,
                                                   address, bytes);
            }
            return true;
        }
    }
    return false;
}

static int bar_write(struct gowin_data *d, struct gowin_iotcl_param *p)
{
    unsigned int offset = p->bar_offset;
    if (p->bar_idx != 0 || p->bar_type != 2 || (offset & 3))
        return -EINVAL;
    if (d->stopped)
        return -ESHUTDOWN;
    switch (offset) {
    case 0x000: case 0x004: case 0x008: case 0x00c: case 0x010: case 0x020:
    case 0x110: case 0x210:
        break;
    case 0x100: case 0x200: {
        unsigned int channel = offset == 0x200;
        d->descriptor_address[channel] =
            (d->descriptor_address[channel] & 0xffffffff00000000ULL) | p->bar_dword;
        break;
    }
    case 0x104: case 0x204: {
        unsigned int channel = offset == 0x204;
        d->descriptor_address[channel] =
            (d->descriptor_address[channel] & 0xffffffffULL) | ((u64)p->bar_dword << 32);
        break;
    }
    case 0x108: case 0x208:
        d->descriptor_words[offset == 0x208] = p->bar_dword;
        break;
    case 0x10c: case 0x20c: {
        unsigned int channel = offset == 0x20c;
        unsigned int i;

        if (!descriptor_owned(d, channel, d->descriptor_address[channel],
                              d->descriptor_words[channel]))
            return -EINVAL;
        if (channel == 1)
            for (i = 0; i < GOWIN_FRAME_SLOTS; ++i) {
                struct dma_context *b = &d->buffers[2 + i];

                if (b->frame && b->frame->active &&
                    d->descriptor_address[1] >= b->dma &&
                    d->descriptor_address[1] - b->dma < b->size) {
                    b->frame->covered += d->descriptor_words[1] * 4;
                    break;
                }
            }
        d->triggered |= BIT(channel);
        break;
    }
    default:
        return -EINVAL;
    }
    /* Coherent CPU data stores precede publishing the descriptor doorbell. */
    dma_wmb();
    reg_write(d, offset, p->bar_dword);
    return 0;
}

static int native_submit_locked(struct gowin_data *d,
                                struct gowin_native_dma_submit *p)
{
    struct gowin_iotcl_param reg = { .bar_idx = 0, .bar_type = 2 };
    u32 base = p->channel ? 0x200 : 0x100;
    u32 values[] = { lower_32_bits(p->address), upper_32_bits(p->address),
                     p->bytes / 4, p->tag };
    unsigned int i;
    int ret;

    /* Validate the complete proposed descriptor before changing any staging
     * register. The shared doorbell path admits/advances frame coverage once.
     */
    if (!gowin_native_dma_submit_valid(p) ||
        !descriptor_owned(d, p->channel, p->address, p->bytes / 4))
        return -EINVAL;
    for (i = 0; i < ARRAY_SIZE(values); ++i) {
        reg.bar_offset = base + i * 4;
        reg.bar_dword = values[i];
        ret = bar_write(d, &reg);
        if (ret)
            return ret;
    }
    if (!(p->flags & GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH))
        return 0;
    reg.bar_offset = base + 0x14;
    ret = bar_read(d, &reg);
    if (ret) {
        quiesce(d, true, "native submit status failure");
        return ret;
    }
    p->status = reg.bar_dword;
    return 0;
}

static int native_status_locked(struct gowin_data *d,
                                 struct gowin_native_dma_status *p)
{
    struct gowin_iotcl_param reg = {
        .bar_idx = 0, .bar_type = 2, .bar_offset = 0x114
    };
    int ret;

    if (!gowin_native_dma_status_valid(p))
        return -EINVAL;
    ret = bar_read(d, &reg);
    if (ret)
        return ret;
    p->h2c_status = reg.bar_dword;
    reg.bar_offset = 0x214;
    ret = bar_read(d, &reg);
    if (!ret)
        p->c2h_status = reg.bar_dword;
    return ret;
}

static int native_h2c_status_read_locked(struct gowin_data *d,
                                         struct gowin_native_dma_h2c_status_read *p,
                                         u64 deadline)
{
    struct gowin_iotcl_param reg = {
        .bar_idx = 0, .bar_type = 2, .bar_offset = 0x114
    };
    unsigned int i;
    int ret;

    for (i = 0; i < p->read_count; ++i) {
        ret = frame_session(d);
        if (ret)
            return ret;
        if (d->stream_busy)
            return -EBUSY;
        if (!(d->triggered & BIT(0)) ||
            !descriptor_owned(d, 0, d->descriptor_address[0], d->descriptor_words[0]))
            return -EINVAL;
        if (signal_pending(current))
            return -EINTR;
        if (ktime_get_ns() >= deadline)
            return -ETIMEDOUT;
        ret = bar_read(d, &reg);
        if (ret)
            return ret;
        p->status[i] = reg.bar_dword;
        if (ktime_get_ns() >= deadline)
            return -ETIMEDOUT;
    }
    return 0;
}

static int native_c2h_submit_status_locked(struct gowin_data *d,
    struct gowin_native_dma_c2h_submit_status *p, u64 deadline, bool *attempted)
{
    struct dma_context *buffer = &d->buffers[1];
    struct gowin_native_dma_status status = {
        .version = GOWIN_NATIVE_DMA_VERSION
    };
    int ret;

    /* This extension owns only the channel1 coherent control allocation.
     * Frame descriptors retain their existing admission and coverage path.
     */
    if (!buffer->cpu || buffer->frame || p->submit.address < buffer->dma ||
        p->submit.bytes > buffer->size ||
        p->submit.address - buffer->dma > buffer->size - p->submit.bytes ||
        !descriptor_owned(d, 1, p->submit.address, p->submit.bytes / 4))
        return -EINVAL;
    if (signal_pending(current))
        return -EINTR;
    if (ktime_get_ns() >= deadline)
        return -ETIMEDOUT;
    *attempted = true;
    ret = native_submit_locked(d, &p->submit);
    if (ret)
        return ret;
    ret = frame_session(d);
    if (ret)
        return ret;
    if (signal_pending(current))
        return -EINTR;
    if (ktime_get_ns() >= deadline)
        return -ETIMEDOUT;
    udelay(1);
    ret = frame_session(d);
    if (ret)
        return ret;
    if (signal_pending(current))
        return -EINTR;
    if (ktime_get_ns() >= deadline)
        return -ETIMEDOUT;
    ret = native_status_locked(d, &status);
    if (ret)
        return ret;
    ret = frame_session(d);
    if (ret)
        return ret;
    if (signal_pending(current))
        return -EINTR;
    if (ktime_get_ns() >= deadline)
        return -ETIMEDOUT;
    p->status = status;
    return 0;
}

/* Only the explicitly negotiated v6 interceptor accepts these two virtual
 * descriptors. They must never be sent through the legacy frame admission. */
static void stream_descriptor_locked(struct gowin_data *d, u64 address,
                                       u32 bytes, u32 tag)
{
    u32 values[] = { lower_32_bits(address), upper_32_bits(address), bytes / 4, tag };
    unsigned int i;

    d->descriptor_address[1] = address;
    d->descriptor_words[1] = bytes / 4;
    for (i = 0; i < ARRAY_SIZE(values); ++i) {
        dma_wmb();
        if (i == 3)
            d->triggered |= BIT(1);
        reg_write(d, 0x200 + i * 4, values[i]);
    }
}

static long stream_read_ioctl(struct gowin_data *d, void __user *argument)
{
    struct gowin_native_dma_stream_read p;
    struct gowin_frame_buffer *frame;
    struct dma_context *allocation, *control;
    unsigned char packet[GOWIN_STREAM_FENCE_BYTES];
    unsigned char *fence;
    u64 first, address, control_address, start, deadline, now;
    u32 payload_crc = 0, h2c_status, c2h_status;
    unsigned int i;
    bool submitted = false;
    int ret;

    if (copy_from_user(&p, argument, sizeof(p)))
        return -EFAULT;
    if (!gowin_stream_request_valid(&p))
        return -EINVAL;
    mutex_lock(&d->mutex);
    ret = frame_session(d);
    if (ret)
        goto out;
    if (d->stream_busy) {
        ret = -EBUSY;
        goto out;
    }
    frame = owned_frame(d, p.slot);
    control = &d->buffers[1];
    if (!frame || !frame->active || frame->active_frame != p.frame_id || frame->covered ||
        !control->cpu || control->frame ||
        control->size < GOWIN_STREAM_CONTROL_OFFSET + GOWIN_STREAM_FENCE_BYTES) {
        ret = -EINVAL;
        goto out;
    }
    allocation = frame->allocation;
    first = (u64)frame->content_y * GOWIN_FRAME_STRIDE;
    address = (u64)allocation->dma + first;
    control_address = (u64)control->dma + GOWIN_STREAM_CONTROL_OFFSET;
    if (first > allocation->size || p.bytes > allocation->size - first ||
        address < (u64)allocation->dma || address > U64_MAX - p.bytes || (address & 1023u) ||
        control_address < (u64)control->dma ||
        control_address > U64_MAX - GOWIN_STREAM_FENCE_BYTES || (control_address & 31u) ||
        (control_address & 4095u) + GOWIN_STREAM_FENCE_BYTES > 4096u) {
        ret = -EINVAL;
        goto out;
    }
    if (signal_pending(current)) {
        ret = -EINTR;
        goto out;
    }
    h2c_status = reg_read(d, 0x114);
    c2h_status = reg_read(d, 0x214);
    if (h2c_status == U32_MAX || c2h_status == U32_MAX) {
        ret = -EIO;
        goto out;
    }
    if (!gowin_channel_idle(h2c_status) || !gowin_channel_idle(c2h_status)) {
        ret = -EBUSY;
        goto out;
    }
    start = ktime_get_ns();
    if (start > U64_MAX - (u64)p.timeout_ms * 1000000u) {
        ret = -EOVERFLOW;
        goto out;
    }
    deadline = start + (u64)p.timeout_ms * 1000000u;
    d->stream_busy = true;
    fence = (unsigned char *)control->cpu + GOWIN_STREAM_CONTROL_OFFSET;
    memset(fence, 0x96, GOWIN_STREAM_FENCE_BYTES);
    submitted = true;
    stream_descriptor_locked(d, address, p.bytes, 16u);
    stream_descriptor_locked(d, control_address, GOWIN_STREAM_FENCE_BYTES, 17u);
    /* One ordered read flushes both posted descriptors. IDLE is not used as
     * their completion witness. No per-fragment MMIO polling follows. */
    if (reg_read(d, 0x214) == U32_MAX) {
        ret = -EIO;
        goto finish;
    }
    for (;;) {
        ret = frame_session(d);
        if (ret)
            break;
        if (!frame->active || frame->active_frame != p.frame_id ||
            frame->generation != d->generation) {
            ret = -ECANCELED;
            break;
        }
        if (signal_pending(current)) {
            ret = -EINTR;
            break;
        }
        now = ktime_get_ns();
        if (now < start || now >= deadline) {
            ret = now < start ? -EIO : -ETIMEDOUT;
            break;
        }
        ++p.fence_polls;
        dma_rmb();
        for (i = 0; i < sizeof(packet); ++i)
            packet[i] = READ_ONCE(fence[i]);
        ret = gowin_stream_completion(packet, &p, &payload_crc);
        if (ret) {
            if (ret < 0)
                break;
            now = ktime_get_ns();
            if (now < start || now >= deadline) {
                ret = now < start ? -EIO : -ETIMEDOUT;
                break;
            }
            dma_rmb();
            p.payload_crc = payload_crc;
            p.elapsed_ns = now - start;
            if (copy_to_user(argument, &p, sizeof(p))) {
                ret = -EFAULT;
                break;
            }
            frame->covered = p.bytes;
            ret = 0;
            break;
        }
        mutex_unlock(&d->mutex);
        usleep_range(50, 100);
        mutex_lock(&d->mutex);
    }
finish:
    if (ret && submitted && !d->removed && !d->quarantined)
        quiesce(d, true, "stream read failure");
    d->stream_busy = false;
out:
    mutex_unlock(&d->mutex);
    return ret;
}

static long native_dma_ioctl(struct gowin_data *d, unsigned int cmd,
                              void __user *argument)
{
    struct gowin_native_dma_caps caps = {
        .version = GOWIN_NATIVE_DMA_VERSION,
        .features = GOWIN_NATIVE_DMA_F_SUBMIT | GOWIN_NATIVE_DMA_F_STATUS_PAIR,
        .max_bytes = GOWIN_NATIVE_DMA_MAX_BYTES
    };
    struct gowin_native_dma_caps stream_caps = {
        .version = GOWIN_NATIVE_DMA_VERSION,
        .features = GOWIN_NATIVE_DMA_F_STREAM_READ,
        .max_bytes = GOWIN_FRAME_CONTENT_BYTES
    };
    struct gowin_native_dma_h2c_status_caps h2c_caps = {
        .version = GOWIN_NATIVE_DMA_VERSION,
        .features = GOWIN_NATIVE_DMA_F_H2C_STATUS_BUNDLE,
        .max_reads = GOWIN_NATIVE_DMA_H2C_STATUS_MAX_READS
    };
    struct gowin_native_dma_caps c2h_caps = {
        .version = GOWIN_NATIVE_DMA_VERSION,
        .features = GOWIN_NATIVE_DMA_F_C2H_SUBMIT_STATUS,
        .max_bytes = GOWIN_NATIVE_DMA_MAX_BYTES
    };
    struct gowin_native_dma_submit submit;
    struct gowin_native_dma_status status;
    struct gowin_native_dma_h2c_status_read h2c;
    struct gowin_native_dma_c2h_submit_status c2h;
    u64 h2c_deadline = 0;
    u64 c2h_deadline = 0;
    bool h2c_admitted = false;
    bool c2h_attempted = false;
    int ret;

    if (cmd == GOWIN_NATIVE_DMA_SUBMIT &&
        copy_from_user(&submit, argument, sizeof(submit)))
        return -EFAULT;
    if (cmd == GOWIN_NATIVE_DMA_STATUS_PAIR &&
        copy_from_user(&status, argument, sizeof(status)))
        return -EFAULT;
    if (cmd == GOWIN_NATIVE_DMA_H2C_STATUS_READ) {
        u64 started = ktime_get_ns();

        if (copy_from_user(&h2c, argument, sizeof(h2c)))
            return -EFAULT;
        if (!gowin_native_dma_h2c_status_read_valid(&h2c) ||
            started > U64_MAX - h2c.remaining_ns)
            return -EINVAL;
        h2c_deadline = started + h2c.remaining_ns;
        h2c_admitted = true;
    }
    if (cmd == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS) {
        u64 started = ktime_get_ns();

        if (copy_from_user(&c2h, argument, sizeof(c2h)))
            return -EFAULT;
        if (!gowin_native_dma_c2h_submit_status_valid(&c2h) ||
            started > U64_MAX - c2h.remaining_ns)
            return -EINVAL;
        c2h_deadline = started + c2h.remaining_ns;
    }
    mutex_lock(&d->mutex);
    ret = frame_session(d);
    if (ret)
        goto out;
    if (d->stream_busy && cmd != GOWIN_NATIVE_DMA_CAPS &&
        cmd != GOWIN_NATIVE_DMA_STREAM_CAPS &&
        cmd != GOWIN_NATIVE_DMA_H2C_STATUS_CAPS &&
        cmd != GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        ret = -EBUSY;
        goto out;
    }
    if (cmd == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        if (copy_to_user(argument, &c2h_caps, sizeof(c2h_caps)))
            ret = -EFAULT;
    } else if (cmd == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS) {
        ret = native_c2h_submit_status_locked(d, &c2h, c2h_deadline, &c2h_attempted);
        if (!ret && copy_to_user(argument, &c2h, sizeof(c2h)))
            ret = -EFAULT;
    } else if (cmd == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS) {
        if (copy_to_user(argument, &h2c_caps, sizeof(h2c_caps)))
            ret = -EFAULT;
    } else if (cmd == GOWIN_NATIVE_DMA_H2C_STATUS_READ) {
        ret = native_h2c_status_read_locked(d, &h2c, h2c_deadline);
        if (!ret && copy_to_user(argument, &h2c, sizeof(h2c)))
            ret = -EFAULT;
    } else if (cmd == GOWIN_NATIVE_DMA_CAPS) {
        if (copy_to_user(argument, &caps, sizeof(caps)))
            ret = -EFAULT;
    } else if (cmd == GOWIN_NATIVE_DMA_STREAM_CAPS) {
        if (copy_to_user(argument, &stream_caps, sizeof(stream_caps)))
            ret = -EFAULT;
    } else if (cmd == GOWIN_NATIVE_DMA_SUBMIT) {
        ret = native_submit_locked(d, &submit);
        if (!ret && copy_to_user(argument, &submit, sizeof(submit))) {
            /* A doorbell already happened, even when no reply reaches the
             * caller. Keep the same ambiguous-completion quarantine policy.
             */
            quiesce(d, true, "native submit reply copy failure");
            ret = -EFAULT;
        }
    } else {
        ret = native_status_locked(d, &status);
        if (!ret && copy_to_user(argument, &status, sizeof(status)))
            ret = -EFAULT;
    }
out:
    if (ret && c2h_attempted && d->triggered && !d->removed && !d->quarantined)
        quiesce(d, true, "native C2H submit/status failure");
    if (ret && h2c_admitted && (d->triggered & BIT(0)) &&
        !d->removed && !d->quarantined)
        quiesce(d, true, "native H2C status bundle failure");
    mutex_unlock(&d->mutex);
    return ret;
}

static int request_buffer(struct gowin_data *d, struct gowin_iotcl_param *p)
{
    struct dma_context *b;
    if (p->dma_idx < 0 || p->dma_idx >= DMA_CONTEXTS || !p->dma_size ||
        p->dma_size > DMA_MAX_BYTES || d->triggered || d->stopped)
        return -EINVAL;
    b = &d->buffers[p->dma_idx];
    /* Never reallocate an exported mapping. Allocate another unused slot. */
    if (b->cpu)
        return -EBUSY;
    b->size = PAGE_ALIGN(p->dma_size);
    b->cpu = dma_alloc_coherent(&d->pdev->dev, b->size, &b->dma, GFP_KERNEL);
    if (!b->cpu) {
        b->size = 0;
        return -ENOMEM;
    }
    if (!gowin_dma_buffer_fits(d->dma_address_bits, (u64)b->dma, b->size)) {
        dev_err(&d->pdev->dev,
            "DMA allocation outside selected %u-bit mask: address=%pad size=%zu\n",
            d->dma_address_bits, &b->dma, b->size);
        /* No descriptor or user mapping refers to this allocation yet. */
        free_buffer(d, b);
        return -ERANGE;
    }
    memset(b->cpu, 0, b->size);
    p->dma_handle = b->dma; /* device/IOMMU address, never a CPU PFN */
    p->dma_addr = NULL; /* do not expose a kernel pointer */
    return 0;
}

static int release_buffer(struct gowin_data *d, int index)
{
    int i, first = index, last = index;
    if (!d->stopped)
        return -EBUSY;
    if (index < -1 || index >= DMA_CONTEXTS)
        return -EINVAL;
    if (index == -1) {
        first = 0;
        last = DMA_CONTEXTS - 1;
    }
    for (i = first; i <= last; ++i)
        if (atomic_read(&d->buffers[i].mappings) || d->buffers[i].frame)
            return -EBUSY;
    for (i = first; i <= last; ++i)
        free_buffer(d, &d->buffers[i]);
    return 0;
}

static long device_ioctl(struct file *file, unsigned int cmd, unsigned long arg)
{
    struct gowin_data *d = file->private_data;
    struct gowin_iotcl_param p = {};
    int ret = 0;
    bool copy_back = false;

    if (cmd == GOWIN_FRAME_EXPORT || cmd == GOWIN_FRAME_BEGIN ||
        cmd == GOWIN_FRAME_END)
        return frame_ioctl(d, cmd, (void __user *)arg);
    if (cmd == GOWIN_NATIVE_DMA_STREAM_READ)
        return stream_read_ioctl(d, (void __user *)arg);
    if (cmd == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS ||
        cmd == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS ||
        cmd == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS || cmd == GOWIN_NATIVE_DMA_H2C_STATUS_READ ||
        cmd == GOWIN_NATIVE_DMA_CAPS || cmd == GOWIN_NATIVE_DMA_SUBMIT ||
        cmd == GOWIN_NATIVE_DMA_STATUS_PAIR || cmd == GOWIN_NATIVE_DMA_STREAM_CAPS)
        return native_dma_ioctl(d, cmd, (void __user *)arg);
    if (cmd != GOWIN_QUIESCE && cmd != GOWIN_ABORT &&
        cmd != GOWIN_CLEAR_IRQ_COUNT &&
        cmd != GOWIN_IRQ_ENABLE && cmd != GOWIN_IRQ_DISABLE &&
        copy_from_user(&p, (void __user *)arg, sizeof(p)))
        return -EFAULT;
    mutex_lock(&d->mutex);
    if (d->removed) {
        ret = -ENODEV;
        goto out;
    }
    if (cmd == GOWIN_QUIESCE || cmd == GOWIN_ABORT) {
        ret = quiesce(d, cmd == GOWIN_ABORT,
                       cmd == GOWIN_ABORT ? "abort" : "quiesce");
        goto out;
    }
    if (d->stream_busy) {
        ret = -EBUSY;
        goto out;
    }
    if (d->quarantined || READ_ONCE(d->irq_fault)) {
        ret = -EIO;
        goto out;
    }
    switch (cmd) {
    case GOWIN_BAR_READ_DWORD:
        ret = bar_read(d, &p);
        copy_back = true;
        break;
    case GOWIN_BAR_WRITE_DWORD:
        ret = bar_write(d, &p);
        break;
    case GOWIN_CONFIG_READ_DWORD:
        if (p.cfg_type != 2 || (p.cfg_where & 3) || p.cfg_where > 0xffc) {
            ret = -EINVAL;
            break;
        }
        ret = pci_read_config_dword(d->pdev, p.cfg_where, &p.cfg_dword);
        ret = ret ? -EIO : 0;
        copy_back = true;
        break;
    case GOWIN_REQUEST_DMA_MEM:
        ret = request_buffer(d, &p);
        copy_back = true;
        break;
    case GOWIN_RELEASE_DMA_MEM:
        ret = release_buffer(d, p.dma_idx);
        break;
    case GOWIN_SWITCH_BAR_OR_MEM:
        if (!p.dma_select || p.index < 0 || p.index >= DMA_CONTEXTS ||
            !d->buffers[p.index].cpu || d->buffers[p.index].frame)
            ret = -EINVAL;
        else
            d->selected = p.index;
        break;
    case GOWIN_GET_IRQ_COUNT:
        if (p.irq_idx < 0 || p.irq_idx > 1)
            ret = -EINVAL;
        else {
            p.irq_count = atomic64_read(&d->irq_count[p.irq_idx]);
            copy_back = true;
        }
        break;
    case GOWIN_CLEAR_IRQ_COUNT:
        if (arg > 1)
            ret = -EINVAL;
        else
            atomic64_set(&d->irq_count[arg], 0);
        break;
    case GOWIN_IRQ_ENABLE: case GOWIN_IRQ_DISABLE:
        if (arg > 1 || d->stopped)
            ret = -EINVAL;
        else {
            u32 mask = BIT(arg ? 16 : 0);
            u32 enabled = reg_read(d, 0x008);
            if (enabled == 0xffffffff) {
                ret = -EIO;
                break;
            }
            reg_write(d, 0x008, cmd == GOWIN_IRQ_ENABLE ?
                      enabled | mask : enabled & ~mask);
        }
        break;
    case GOWIN_WAIT_IRQ:
        if (p.irq_idx < 0 || p.irq_idx > 1) {
            ret = -EINVAL;
            break;
        } else {
            u64 initial = atomic64_read(&d->irq_count[p.irq_idx]);
            long waited = wait_event_interruptible_timeout(
                d->irq_wait[p.irq_idx], READ_ONCE(d->irq_fault) ||
                initial != atomic64_read(&d->irq_count[p.irq_idx]),
                msecs_to_jiffies(clamp_t(u32, p.timeout_ms, 1, 1000)));
            ret = waited < 0 ? waited : waited == 0 ? -ETIMEDOUT :
                  READ_ONCE(d->irq_fault) ? -EIO : 0;
        }
        break;
    default:
        /* In particular, no PCI config writes and no fake throughput pass. */
        ret = -ENOTTY;
    }
    if (!ret && copy_back && copy_to_user((void __user *)arg, &p, sizeof(p)))
        ret = -EFAULT;
out:
    mutex_unlock(&d->mutex);
    return ret;
}

static int device_open(struct inode *inode, struct file *file)
{
    struct gowin_data *d = container_of(inode->i_cdev, struct gowin_data, cdev);
    int ret = 0;

    /* Immutable after load: no privileged application can enable BME or reach
     * allocation, descriptor setup, mmap or DMA submission in probe-only mode. */
    if (probe_only)
        return -EPERM;
    if (!capable(CAP_SYS_RAWIO))
        return -EPERM;
    mutex_lock(&d->mutex);
    if (d->removed || d->quarantined || READ_ONCE(d->irq_fault))
        ret = -EIO;
    else if (d->opened)
        ret = -EBUSY;
    else if (d->buffers[2].frame || d->buffers[3].frame)
        ret = -EBUSY;
    else if (d->generation == U64_MAX)
        ret = -EOVERFLOW;
    else {
        d->opened = true;
        d->stopped = false;
        d->selected = -1;
        ++d->generation;
        kref_get(&d->refs);
        pcie_telemetry_baseline(d);
        pci_set_master(d->pdev);
        reg_write(d, 0x004, CHANNEL_MASK);
        reg_write(d, 0x000, 3); /* original vendor single-MSI mode */
        file->private_data = d;
    }
    mutex_unlock(&d->mutex);
    return ret;
}

static int device_release(struct inode *inode, struct file *file)
{
    struct gowin_data *d = file->private_data;
    struct dma_buf *exports[GOWIN_FRAME_SLOTS] = {};
    int i;
    mutex_lock(&d->mutex);
    if (!d->removed)
        quiesce(d, true, "close");
    if (!d->quarantined)
        for (i = 0; i < DMA_CONTEXTS; ++i)
            free_buffer(d, &d->buffers[i]);
    for (i = 0; i < GOWIN_FRAME_SLOTS; ++i) {
        struct gowin_frame_buffer *frame = d->buffers[2 + i].frame;

        if (frame && frame->driver_reference) {
            frame->driver_reference = false;
            exports[i] = frame->dmabuf;
        }
    }
    d->opened = false;
    mutex_unlock(&d->mutex);
    /* Final DMA-BUF release takes the device mutex and frees its allocation. */
    for (i = 0; i < GOWIN_FRAME_SLOTS; ++i)
        if (exports[i])
            dma_buf_put(exports[i]);
    kref_put(&d->refs, data_release);
    return 0;
}

static void mapping_open(struct vm_area_struct *vma)
{
    struct dma_context *b = vma->vm_private_data;
    atomic_inc(&b->mappings);
}

static void mapping_close(struct vm_area_struct *vma)
{
    struct dma_context *b = vma->vm_private_data;
    atomic_dec(&b->mappings);
}

static const struct vm_operations_struct mapping_ops = {
    .open = mapping_open,
    .close = mapping_close,
};

static int device_mmap(struct file *file, struct vm_area_struct *vma)
{
    struct gowin_data *d = file->private_data;
    struct dma_context *b;
    int ret = -EINVAL;
    mutex_lock(&d->mutex);
    if (d->removed || d->quarantined || d->stream_busy || d->selected < 0)
        goto out;
    b = &d->buffers[d->selected];
    if (!b->cpu || vma->vm_pgoff != 0 ||
        vma->vm_end - vma->vm_start > b->size ||
        !(vma->vm_flags & VM_SHARED))
        goto out;
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 3, 0)
    vm_flags_set(vma, VM_DONTEXPAND | VM_DONTDUMP | VM_DONTCOPY);
#else
    vma->vm_flags |= VM_DONTEXPAND | VM_DONTDUMP | VM_DONTCOPY;
#endif
    ret = dma_mmap_coherent(&d->pdev->dev, vma, b->cpu, b->dma, b->size);
    if (!ret) {
        vma->vm_ops = &mapping_ops;
        vma->vm_private_data = b;
        mapping_open(vma);
    }
out:
    mutex_unlock(&d->mutex);
    return ret;
}

static const struct file_operations operations = {
    .owner = THIS_MODULE,
    .open = device_open,
    .release = device_release,
    .unlocked_ioctl = device_ioctl,
    .mmap = device_mmap,
};

static int device_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
    struct gowin_data *d;
    bool idle;
    int ret, i;
    if (!target_bdf || strcmp(target_bdf, pci_name(pdev)))
        return -ENODEV;
    if (atomic_cmpxchg(&occupied, 0, 1))
        return -EBUSY;
    d = kzalloc(sizeof(*d), GFP_KERNEL);
    if (!d) {
        ret = -ENOMEM;
        goto unoccupy;
    }
    d->pdev = pci_dev_get(pdev);
    d->selected = -1;
    d->stopped = true;
    kref_init(&d->refs);
    mutex_init(&d->mutex);
    for (i = 0; i < 2; ++i) {
        atomic64_set(&d->irq_count[i], 0);
        init_waitqueue_head(&d->irq_wait[i]);
    }
    for (i = 0; i < DMA_CONTEXTS; ++i)
        atomic_set(&d->buffers[i].mappings, 0);
    probe_diagnostics_init(d);
    probe_checkpoint(d, "before_enable", 0);
    ret = pci_enable_device_mem(pdev);
    probe_checkpoint(d, "after_enable", ret);
    if (ret)
        goto free_data;
    pci_clear_master(pdev);
    probe_checkpoint(d, "after_clear_master", 0);
    ret = operational_gen2_startup(pdev);
    if (ret)
        goto disable;
    d->dma_address_bits = dma_address_bits;
    ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(d->dma_address_bits));
    if (ret && dma_address_bits == 64) {
        d->dma_address_bits = 32;
        ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(32));
    }
    if (ret)
        goto disable;
    dev_info(&pdev->dev,
        "DMA address mask: requested=%u effective=%u bits (device-visible addresses)\n",
        dma_address_bits, d->dma_address_bits);
    if (!(pci_resource_flags(pdev, 0) & IORESOURCE_MEM) ||
        pci_resource_len(pdev, 0) < 0x218) {
        ret = -ENODEV;
        goto disable;
    }
    ret = pci_request_region(pdev, 0, DRIVER_NAME);
    if (ret)
        goto disable;
    d->bar = pci_iomap(pdev, 0, 0);
    if (!d->bar) {
        ret = -ENOMEM;
        goto release_region;
    }
    idle = stop_engine(d, "probe");
    probe_checkpoint(d, "after_stop_engine", idle ? 0 : -EIO);
    if (!idle) {
        ret = -EIO;
        goto unmap;
    }
    /* Never re-enable stale descriptors from an earlier unclean client. */
    for (i = 0; i < 2; ++i) {
        u32 status = reg_read(d, i ? 0x214 : 0x114);

        idle = gowin_channel_idle(status);
        probe_record(d, i ? "after_idle_c2h" : "after_idle_h2c",
                     idle ? 0 : -EBUSY, true, i ? 0x214 : 0x114, status);
        if (!idle) {
            dev_err(&pdev->dev, "DMA channel %d not idle at bind: 0x%08x; refusing to enable\n",
                    i, status);
            ret = -EBUSY;
            goto unmap;
        }
    }
    idle = pci_wait_for_pending_transaction(pdev);
    probe_checkpoint(d, "after_pending_check", idle ? 0 : -EBUSY);
    if (!idle) {
        ret = -EBUSY;
        goto unmap;
    }
    pcie_telemetry_init(d);
    probe_checkpoint(d, "after_telemetry_caps", d->telemetry ? 0 : -ENOMEM);
    reg_write(d, 0x00c, 0); /* single MSI, explicit status acknowledgement */
    probe_checkpoint(d, "after_irq_config", 0);
    reg_write(d, 0x010, CHANNEL_MASK);
    probe_checkpoint(d, "after_irq_ack", 0);
    ret = pci_alloc_irq_vectors(pdev, 1, 1, PCI_IRQ_MSI);
    probe_checkpoint(d, "after_msi_alloc", ret < 0 ? ret : 0);
    if (ret < 0)
        goto unmap;
    d->irq = pci_irq_vector(pdev, 0);
    ret = request_irq(d->irq, handle_irq, 0, DRIVER_NAME, d);
    probe_checkpoint(d, "after_request_irq", ret);
    if (ret)
        goto free_vectors;
    ret = alloc_chrdev_region(&d->number, 0, 1, DEVICE_NAME);
    if (ret)
        goto free_irq;
    cdev_init(&d->cdev, &operations);
    d->cdev.owner = THIS_MODULE;
    ret = cdev_add(&d->cdev, d->number, 1);
    if (ret)
        goto unregister_number;
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 4, 0)
    d->class = class_create("gowin");
#else
    d->class = class_create(THIS_MODULE, "gowin");
#endif
    if (IS_ERR(d->class)) {
        ret = PTR_ERR(d->class);
        goto delete_cdev;
    }
    d->device = device_create(d->class, &pdev->dev, d->number, NULL, DEVICE_NAME);
    if (IS_ERR(d->device)) {
        ret = PTR_ERR(d->device);
        goto destroy_class;
    }
    pci_set_drvdata(pdev, d);
    effective_dma_address_bits = d->dma_address_bits;
    probe_checkpoint(d, "final_bind", 0);
    d->probe.complete = true;
    probe_diagnostics_log(d, "success", 0);
    dev_info(&pdev->dev,
        "Bound diagnostic driver; native 64-bit ioctl ABI, probe_only=%u, no DMA until permitted open\n",
        probe_only);
    return 0;
destroy_class:
    class_destroy(d->class);
delete_cdev:
    cdev_del(&d->cdev);
unregister_number:
    unregister_chrdev_region(d->number, 1);
free_irq:
    free_irq(d->irq, d);
free_vectors:
    pci_free_irq_vectors(pdev);
unmap:
    pci_iounmap(pdev, d->bar);
    probe_checkpoint(d, "after_unmap", 0);
release_region:
    pci_release_region(pdev, 0);
    probe_checkpoint(d, "after_release_region", 0);
disable:
    pci_disable_device(pdev);
    probe_checkpoint(d, "after_disable", 0);
free_data:
    d->probe.complete = true;
    probe_diagnostics_log(d, "failure", ret);
    kref_put(&d->refs, data_release);
unoccupy:
    effective_dma_address_bits = 0;
    atomic_set(&occupied, 0);
    return ret;
}

static void device_remove(struct pci_dev *pdev)
{
    struct gowin_data *d = pci_get_drvdata(pdev);
    device_destroy(d->class, d->number);
    class_destroy(d->class);
    cdev_del(&d->cdev);
    unregister_chrdev_region(d->number, 1);
    mutex_lock(&d->mutex);
    quiesce(d, true, "remove");
    d->removed = true;
    mutex_unlock(&d->mutex);
    free_irq(d->irq, d);
    pci_free_irq_vectors(pdev);
    pci_iounmap(pdev, d->bar);
    probe_checkpoint(d, "after_unmap", 0);
    pci_release_region(pdev, 0);
    probe_checkpoint(d, "after_release_region", 0);
    pci_disable_device(pdev);
    probe_checkpoint(d, "after_disable", 0);
    probe_diagnostics_log(d, "teardown", 0);
    pci_set_drvdata(pdev, NULL);
    kref_put(&d->refs, data_release);
    effective_dma_address_bits = 0;
    atomic_set(&occupied, 0);
}

static void gowin_shutdown(struct pci_dev *pdev)
{
    struct gowin_data *d = pci_get_drvdata(pdev);
    mutex_lock(&d->mutex);
    quiesce(d, true, "shutdown");
    mutex_unlock(&d->mutex);
}

static const struct pci_device_id device_ids[] = {
    { PCI_DEVICE(0x22c2, 0x1100) },
    { }
};
MODULE_DEVICE_TABLE(pci, device_ids);
static struct pci_driver gowin_driver = {
    .name = DRIVER_NAME,
    .id_table = device_ids,
    .probe = device_probe,
    .remove = device_remove,
    .shutdown = gowin_shutdown,
    .driver = { .suppress_bind_attrs = true },
};
static int __init gowin_init(void)
{
    if (!gowin_dma_address_bits_valid(dma_address_bits)) {
        pr_err(DRIVER_NAME ": dma_address_bits must be 32 or 64\n");
        return -EINVAL;
    }
    return pci_register_driver(&gowin_driver);
}

static void __exit gowin_exit(void)
{
    pci_unregister_driver(&gowin_driver);
}
module_init(gowin_init);
module_exit(gowin_exit);
#ifdef GROADGPU_TANG_RELEASE
MODULE_DESCRIPTION("GROADGPU Tang PCIe upscaler and DMA driver");
#else
MODULE_DESCRIPTION("Gowin PCIe example diagnostic driver, bounded DMA lifetime");
#endif
MODULE_AUTHOR("Huang Mingtao <mingtao@gowinsemi.com>; GROADGPU diagnostic adaptation");
MODULE_LICENSE("GPL");
MODULE_VERSION("0.2");
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 13, 0)
MODULE_IMPORT_NS("DMA_BUF");
#else
MODULE_IMPORT_NS(DMA_BUF);
#endif
