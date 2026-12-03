/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GOWIN_GEN2_STARTUP_H
#define GOWIN_GEN2_STARTUP_H
#ifdef __KERNEL__
#include <linux/errno.h>
#include <linux/types.h>
#else
#include <stdbool.h>
#include <stdint.h>
#include <errno.h>
#endif

/* Internal policy only, not a userspace ABI. Values are standard PCIe fields.
 * capture() must reject failed/unavailable configuration accesses. No Target
 * Link Speed, status-clear, mask, reset or fallback write is made. */
struct gowin_gen2_state {
    uint32_t ep_cap, root_cap;
    uint16_t ep_flags, root_flags, ep_command;
    uint16_t ep_status, root_status, ep_link, root_link;
    uint16_t ep_ctl, root_ctl, root_ctl2;
    bool direct_root;
};
struct gowin_gen2_io {
    void *context;
    int (*capture)(void *, struct gowin_gen2_state *);
    int (*retrain_once)(void *, uint16_t);
    uint64_t (*now_ms)(void *);
    void (*sleep_ms)(void *, unsigned int);
};
enum gowin_gen2_action {
    G2_DISABLED, G2_PROBE_ONLY, G2_NOT_ROOT, G2_ALREADY_FAST,
    G2_TARGET_POLICY, G2_NOT_CAPABLE, G2_NOT_GEN1_X4, G2_RETRAIN
};
struct gowin_gen2_report {
    struct gowin_gen2_state before, after;
    enum gowin_gen2_action action;
    unsigned int samples, stable_samples;
    uint64_t elapsed_ms;
    bool write_attempted, confirmed;
};

static inline bool gowin_gen2_idle(const struct gowin_gen2_state *s)
{
    return !(s->ep_command & 4) &&
           !((s->ep_status | s->root_status) & 0x20);
}
static inline bool gowin_gen2_new_errors(const struct gowin_gen2_state *a,
                                        const struct gowin_gen2_state *b)
{
    return ((b->ep_status & ~a->ep_status) |
            (b->root_status & ~a->root_status)) & 0x0f;
}
static inline bool gowin_gen2_same(const struct gowin_gen2_state *a,
                                  const struct gowin_gen2_state *b)
{
    return a->ep_cap == b->ep_cap && a->root_cap == b->root_cap &&
           a->ep_flags == b->ep_flags && a->root_flags == b->root_flags &&
           a->ep_command == b->ep_command && a->ep_status == b->ep_status &&
           a->root_status == b->root_status && a->ep_link == b->ep_link &&
           a->root_link == b->root_link && a->ep_ctl == b->ep_ctl &&
           a->root_ctl == b->root_ctl && a->root_ctl2 == b->root_ctl2 &&
           a->direct_root == b->direct_root;
}
static inline bool gowin_gen2_up(const struct gowin_gen2_state *s)
{
    return (s->ep_link & 0x3ff) == 0x42 &&
           (s->root_link & 0x3ff) == 0x42 &&
           !((s->ep_link | s->root_link) & 0x800) &&
           !(s->ep_ctl & 0x10) && !(s->root_ctl & 0x30) &&
           (!(s->root_cap & 0x100000) || (s->root_link & 0x2000));
}

/* Returns zero for a deliberate skip or a confirmed single retrain. Failure
 * blocks operational probe before any BME/DMA. Polls are bounded even if the
 * supplied clock fails to advance; an individual config access is not preempted. */
static inline int gowin_gen2_startup(bool enabled, bool probe_only,
                const struct gowin_gen2_io *io, struct gowin_gen2_report *r)
{
    struct gowin_gen2_state s = {0};
    uint64_t started, now;
    unsigned int i;
    int rc;

    *r = (struct gowin_gen2_report){0};
    if (!enabled) { r->action = G2_DISABLED; return 0; }
    if (probe_only) { r->action = G2_PROBE_ONLY; return 0; }
    rc = io->capture(io->context, &r->before);
    if (rc) return rc;
    r->after = r->before;
    if (!r->before.direct_root) { r->action = G2_NOT_ROOT; return 0; }
    if ((r->before.ep_link & 15) >= 2 && (r->before.root_link & 15) >= 2) {
        r->action = G2_ALREADY_FAST; return 0;
    }
    if ((r->before.root_flags & 15) < 2 || (r->before.root_ctl2 & 15) != 2) {
        r->action = G2_TARGET_POLICY; return 0;
    }
    if ((r->before.ep_flags & 15) < 2 || (r->before.ep_cap & 15) < 2 ||
        (r->before.root_cap & 15) < 2 || ((r->before.ep_cap >> 4) & 63) < 4 ||
        ((r->before.root_cap >> 4) & 63) < 4) {
        r->action = G2_NOT_CAPABLE; return 0;
    }
    if ((r->before.ep_link & 0x3ff) != 0x41 ||
        (r->before.root_link & 0x3ff) != 0x41) {
        r->action = G2_NOT_GEN1_X4; return 0;
    }
    r->action = G2_RETRAIN;
    if (!gowin_gen2_idle(&r->before) ||
        ((r->before.ep_link | r->before.root_link) & 0x800) ||
        (r->before.ep_ctl & 0x10) || (r->before.root_ctl & 0x30)) return -EBUSY;
    rc = io->capture(io->context, &s);
    if (rc) return rc;
    r->after = s;
    if (!gowin_gen2_same(&r->before, &s)) return -EBUSY;
    started = io->now_ms(io->context);
    r->write_attempted = true;
    rc = io->retrain_once(io->context, s.root_ctl);
    if (rc) return rc;
    for (i = 0; i <= 20; ++i) {
        rc = io->capture(io->context, &s);
        if (rc) return rc;
        r->after = s; ++r->samples;
        now = io->now_ms(io->context);
        if (now < started) return -EIO;
        r->elapsed_ms = now - started;
        if (!s.direct_root || !gowin_gen2_idle(&s) ||
            gowin_gen2_new_errors(&r->before, &s) ||
            s.ep_cap != r->before.ep_cap || s.root_cap != r->before.root_cap ||
            s.ep_flags != r->before.ep_flags || s.root_flags != r->before.root_flags ||
            (s.root_ctl2 & 15) != 2) return -EIO;
        if (r->elapsed_ms >= 1000) return -ETIMEDOUT;
        r->stable_samples = gowin_gen2_up(&s) ? r->stable_samples + 1 : 0;
        if (r->stable_samples >= 3 && r->elapsed_ms >= 200) {
            r->confirmed = true; return 0;
        }
        if (i == 20) return -ETIMEDOUT;
        io->sleep_ms(io->context, 50);
    }
    return -ETIMEDOUT;
}
#endif
