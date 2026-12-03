// SPDX-License-Identifier: GPL-2.0
/* Experimental bounded Tang transport, BAR4 control v1 only.
 * No canonical Gowin BAR0 ABI, userspace DMA mappings, IRQs, or reset recovery.
 * Module lifetime is permanently pinned BEFORE the first possible submission.
 */
#include <linux/compat.h>
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/fs.h>
#include <linux/jiffies.h>
#include <linux/kref.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/pci.h>
#include <linux/random.h>
#include <linux/sched/signal.h>
#include <linux/slab.h>
#include <linux/uaccess.h>

#include "../include/taau_control.h"
#include "../include/taau_transport.h"
#include "taau_frame_validate.h"
#include "taau_frame_regs.h"

#define DRIVER_NAME "taau_transport"
#define CONTROL_BAR 4
#define CONTROL_MIN_SIZE 0x74
#define CONTROL_SIZE FRAME_WINDOW_END
#define BUFFER_BYTES 4096
#define TRANSFER_TIMEOUT_MS 1000
#define STATUS_MASK (TAAU_CTL_STATUS_ENABLED | TAAU_CTL_STATUS_BUSY | \
                     TAAU_CTL_STATUS_DONE | TAAU_CTL_STATUS_FAULT | \
                     TAAU_CTL_STATUS_MARKER | TAAU_CTL_STATUS_ACK)

static char *target_bdf;
module_param(target_bdf, charp, 0400);
MODULE_PARM_DESC(target_bdf, "Required exact PCI BDF to probe, e.g. 0000:03:00.0");

struct taau_device {
    struct pci_dev *pdev;
    struct miscdevice misc;
    struct mutex mutex;
    struct kref refs;
    char *name;
    void __iomem *bar;
    void *payload;
    __le32 *marker;
    dma_addr_t payload_dma, marker_dma;
    u64 epoch;
    u32 sequence, ddr_bytes, mapped_bytes;
    struct taau_frame_config frame_config;
    u32 frame_sequence;
    u64 frame_id;
    bool frame_configured, frame_have_id, frame_output_owned, frame_retained;
    unsigned int frame_next_bank;
    bool pci_enabled, region_owned, opened, usable, removed;
    bool ever_submitted, inflight, quarantined;
};

static_assert(sizeof(struct taau_transport_xfer) == 32);
static_assert(TAAU_TRANSPORT_MAX_BYTES == TAAU_CTL_MAX_BYTES);
static_assert(sizeof(struct taau_frame_config) == 80);
static_assert(sizeof(struct taau_frame_descriptor) == 88);
static_assert(sizeof(struct taau_frame_exec) == 120);
static_assert(sizeof(struct taau_frame_release) == 16);

static u32 reg_read(struct taau_device *d, unsigned int offset)
{
    return readl(d->bar + offset);
}

static void reg_write(struct taau_device *d, unsigned int offset, u32 value)
{
    writel(value, d->bar + offset);
}

static void pin_submission(struct taau_device *d)
{
    if (!d->ever_submitted) {
        /* No balance: remove cannot veto an unload already in module_exit. */
        __module_get(THIS_MODULE);
        d->ever_submitted = true;
    }
}

/* Caller holds mutex. Clearing bus master is containment, NOT a DMA drain.
 * Neither coherent mappings nor BAR/PCI ownership may be released afterward.
 * The permanent module reference already exists before any possible SUBMIT.
 */
static void quarantine(struct taau_device *d, int error)
{
    pci_clear_master(d->pdev);
    d->usable = false;
    if (!d->quarantined) {
        d->quarantined = true;
        dev_err(&d->pdev->dev,
                "DMA quarantine (%d): coherent buffers and BAR retained; no software recovery\n",
                error);
    }
}

static int session_failure(struct taau_device *d, int error)
{
    d->usable = false;
    if (d->ever_submitted)
        quarantine(d, error);
    else
        pci_clear_master(d->pdev);
    return error;
}

static void release_object(struct kref *ref)
{
    struct taau_device *d = container_of(ref, struct taau_device, refs);

    pci_dev_put(d->pdev);
    kfree(d->name);
    kfree(d);
}

/* Only pre-submit or exactly retired, nonquarantined ownership reaches here.
 * Never use devm allocations: their automatic unwind violates quarantine.
 */
static void release_resources(struct taau_device *d)
{
    if (WARN_ON_ONCE(d->quarantined || d->inflight))
        return;
    if (d->marker) {
        dma_free_coherent(&d->pdev->dev, BUFFER_BYTES, d->marker, d->marker_dma);
        d->marker = NULL;
    }
    if (d->payload) {
        dma_free_coherent(&d->pdev->dev, BUFFER_BYTES, d->payload, d->payload_dma);
        d->payload = NULL;
    }
    if (d->bar) {
        pci_iounmap(d->pdev, d->bar);
        d->bar = NULL;
    }
    if (d->region_owned) {
        pci_release_region(d->pdev, CONTROL_BAR);
        d->region_owned = false;
    }
    if (d->pci_enabled) {
        pci_disable_device(d->pdev);
        d->pci_enabled = false;
    }
}

/* Read-only identity/epoch checks; no writes can conceal a rejected request.
 * All-ones/disconnected and unexpected reserved status bits are failures.
 */
static void log_check_register(struct taau_device *d, const char *phase,
                               unsigned int offset, u32 actual, u32 expected,
                               int error)
{
    dev_err(&d->pdev->dev,
            "BAR4 check failed: phase=%s offset=0x%03x actual=0x%08x expected=0x%08x errno=%d\n",
            phase, offset, actual, expected, error);
}

static int check_status(struct taau_device *d, u32 *status, const char *phase)
{
    u32 actual;

    if (pci_dev_is_disconnected(d->pdev)) {
        dev_err(&d->pdev->dev,
                "BAR4 check failed: phase=%s PCI device disconnected; no register read errno=%d\n",
                phase, -ENODEV);
        return -ENODEV;
    }
    *status = reg_read(d, TAAU_CTL_STATUS);
    if ((*status & ~STATUS_MASK) || !(*status & TAAU_CTL_STATUS_ENABLED) ||
        (*status & TAAU_CTL_STATUS_FAULT)) {
        dev_err(&d->pdev->dev,
                "BAR4 check failed: phase=%s offset=0x%03x actual=0x%08x allowed_mask=0x%08x required=0x%08x forbidden=0x%08x errno=%d\n",
                phase, TAAU_CTL_STATUS, *status, (u32)STATUS_MASK,
                TAAU_CTL_STATUS_ENABLED, TAAU_CTL_STATUS_FAULT, -EIO);
        return -EIO;
    }
    /* Preserve the original || short-circuit order. Log only each value
     * already sampled for its predicate; never reread BAR4 after a failure.
     */
    actual = reg_read(d, TAAU_CTL_REJECT);
    if (actual != TAAU_REJECT_NONE) {
        log_check_register(d, phase, TAAU_CTL_REJECT, actual,
                           TAAU_REJECT_NONE, -EIO);
        return -EIO;
    }
    actual = reg_read(d, TAAU_CTL_EPOCH_LO);
    if (actual != lower_32_bits(d->epoch)) {
        log_check_register(d, phase, TAAU_CTL_EPOCH_LO, actual,
                           lower_32_bits(d->epoch), -EIO);
        return -EIO;
    }
    actual = reg_read(d, TAAU_CTL_EPOCH_HI);
    if (actual != upper_32_bits(d->epoch)) {
        log_check_register(d, phase, TAAU_CTL_EPOCH_HI, actual,
                           upper_32_bits(d->epoch), -EIO);
        return -EIO;
    }
    return 0;
}

static int check_idle(struct taau_device *d, const char *phase)
{
    u32 status, actual;
    int ret = check_status(d, &status, phase);

    if (ret)
        return ret;
    if (status != TAAU_CTL_STATUS_ENABLED) {
        log_check_register(d, phase, TAAU_CTL_STATUS, status,
                           TAAU_CTL_STATUS_ENABLED, -EPROTO);
        return -EPROTO;
    }
    actual = reg_read(d, TAAU_CTL_ACCEPTED_SEQ);
    if (actual != d->sequence) {
        log_check_register(d, phase, TAAU_CTL_ACCEPTED_SEQ, actual,
                           d->sequence, -EPROTO);
        return -EPROTO;
    }
    return 0;
}

static u32 frame_read(struct taau_device *d, unsigned int offset)
{
    return reg_read(d, FRAME_WINDOW + offset);
}

static void frame_write(struct taau_device *d, unsigned int offset, u32 value)
{
    reg_write(d, FRAME_WINDOW + offset, value);
}

static int frame_status(struct taau_device *d, u32 *status)
{
    if (pci_dev_is_disconnected(d->pdev))
        return -ENODEV;
    *status = frame_read(d, F_STATUS);
    if ((*status & ~F_STATUS_MASK) || !(*status & F_ENABLED) ||
        !(*status & F_SYSTEM_READY) || (*status & (F_FAULT | F_TRANSPORT_BUSY)) ||
        frame_read(d, F_REJECT) ||
        frame_read(d, F_EPOCH_LO) != lower_32_bits(d->epoch) ||
        frame_read(d, F_EPOCH_HI) != upper_32_bits(d->epoch))
        return -EIO;
    return 0;
}

/* Called only while the transport is idle under the shared operation mutex. */
static int frame_idle(struct taau_device *d, u32 *status)
{
    int ret;

    if (!d->frame_configured) {
        *status = 0;
        return 0;
    }
    ret = frame_status(d, status);
    if (ret)
        return ret;
    if ((*status & (F_BUSY | F_DONE | F_PENDING)) ||
        !!(*status & F_OUTPUT_OWNED) != d->frame_output_owned ||
        !!(*status & F_RETAINED) != d->frame_retained ||
        !!(*status & F_NEXT_BANK) != d->frame_next_bank ||
        frame_read(d, F_ACCEPTED_SEQ) != d->frame_sequence)
        return -EPROTO;
    return 0;
}

static int configure_frame(struct taau_device *d, const struct taau_frame_config *config)
{
    u32 status;
    unsigned int i;
    int ret;

    if (d->frame_configured)
        return -EBUSY;
    if (!taau_frame_config_valid(config, d->ddr_bytes))
        return -EINVAL;
    if (d->mapped_bytes < FRAME_WINDOW_END)
        return -ENODEV;
    ret = check_idle(d, "frame-config-idle");
    if (ret)
        return session_failure(d, ret);
    if (frame_read(d, F_MAGIC) != 0x46415447 || frame_read(d, F_VERSION) != 0x00010000 ||
        frame_read(d, F_CAPS) != 15 || frame_read(d, F_MAX_PIXELS) != 4194304 ||
        frame_read(d, F_DDR_BYTES) != d->ddr_bytes)
        return -ENODEV; /* Old transport-only image remains usable. */
    /* Reset status includes NEXT_BANK=1 and current board readiness. */
    if (frame_read(d, F_STATUS) != (F_NEXT_BANK | F_SYSTEM_READY) ||
        frame_read(d, F_ENABLE) || frame_read(d, F_EPOCH_LO) || frame_read(d, F_EPOCH_HI) ||
        frame_read(d, F_ACCEPTED_SEQ) || frame_read(d, F_REJECT) ||
        frame_read(d, F_DONE_SEQ) || frame_read(d, F_DONE_ERROR) || frame_read(d, F_DONE_PIXELS) ||
        frame_read(d, F_DONE_ID_LO) || frame_read(d, F_DONE_ID_HI))
        return session_failure(d, -EBUSY);
    for (i = 0; i < 6; i++) {
        frame_write(d, F_BANKS + i * 12, config->banks[i].base);
        frame_write(d, F_BANKS + i * 12 + 4, config->banks[i].stride);
        frame_write(d, F_BANKS + i * 12 + 8, config->banks[i].capacity);
    }
    frame_write(d, F_EPOCH_LO, lower_32_bits(d->epoch));
    frame_write(d, F_EPOCH_HI, upper_32_bits(d->epoch));
    frame_write(d, F_ENABLE, 1);
    ret = frame_status(d, &status);
    if (ret || status != (F_ENABLED | F_NEXT_BANK | F_SUBMIT_READY | F_SYSTEM_READY))
        return session_failure(d, ret ? ret : -EPROTO);
    /* Verify fixed reservations before treating the hardware guard as active. */
    for (i = 0; i < 6; i++)
        if (frame_read(d, F_BANKS + i * 12) != config->banks[i].base ||
            frame_read(d, F_BANKS + i * 12 + 4) != config->banks[i].stride ||
            frame_read(d, F_BANKS + i * 12 + 8) != config->banks[i].capacity)
            return session_failure(d, -EPROTO);
    d->frame_config = *config;
    d->frame_configured = true;
    d->frame_next_bank = 1;
    return 0;
}

static int execute_frame(struct taau_device *d, struct taau_frame_exec *exec)
{
    unsigned long deadline;
    const struct taau_frame_descriptor *f = &exec->frame;
    u32 words[21], status, accepted, previous = d->frame_sequence;
    unsigned int bank, i;
    int ret;

    if (!d->frame_configured)
        return -ENXIO;
    if (d->frame_output_owned)
        return -EBUSY;
    if (!taau_frame_exec_valid(exec, &d->frame_config, d->ddr_bytes, d->frame_have_id, d->frame_id))
        return -EINVAL;
    if (d->frame_sequence == U32_MAX)
        return -EOVERFLOW;
    ret = check_idle(d, "frame-exec-idle");
    if (!ret)
        ret = frame_idle(d, &status);
    if (ret)
        return session_failure(d, ret);
    if (!(status & F_SUBMIT_READY))
        return -EAGAIN;
    if (signal_pending(current))
        return -EINTR;
    bank = d->frame_next_bank;
    taau_frame_pack(words, f);
    for (i = 0; i < ARRAY_SIZE(words); i++)
        frame_write(d, F_METADATA + i * 4, words[i]);
    pin_submission(d);
    d->inflight = true;
    d->frame_sequence++;
    frame_write(d, F_SUBMIT, d->frame_sequence);
    deadline = jiffies + msecs_to_jiffies(FRAME_TIMEOUT_MS);
    for (;;) {
        accepted = frame_read(d, F_ACCEPTED_SEQ);
        ret = frame_status(d, &status);
        if (ret)
            goto uncertain;
        if (accepted != d->frame_sequence && accepted != previous) {
            ret = -EPROTO;
            goto uncertain;
        }
        if (accepted == d->frame_sequence) {
            if (!(status & F_BUSY)) {
                ret = -EPROTO;
                goto uncertain;
            }
            if (status & F_DONE) {
                exec->sequence = frame_read(d, F_DONE_SEQ);
                exec->pixels = frame_read(d, F_DONE_PIXELS);
                exec->bank_flags = frame_read(d, F_DONE_BANK);
                exec->output_base = frame_read(d, F_DONE_BASE);
                exec->output_stride = frame_read(d, F_DONE_STRIDE);
                exec->output_bytes = exec->output_stride * f->output_height;
                if (exec->sequence != d->frame_sequence || frame_read(d, F_DONE_ERROR) ||
                    frame_read(d, F_DONE_ID_LO) != lower_32_bits(f->frame_id) ||
                    frame_read(d, F_DONE_ID_HI) != upper_32_bits(f->frame_id) ||
                    exec->pixels != f->output_width * f->output_height ||
                    (exec->bank_flags & ~3u) || (exec->bank_flags & 1) != bank ||
                    exec->output_base != d->frame_config.banks[4 + bank].base ||
                    exec->output_stride != d->frame_config.banks[4 + bank].stride ||
                    !(status & F_OUTPUT_OWNED) || (status & (F_PENDING | F_SUBMIT_READY)) ||
                    !!(status & F_NEXT_BANK) != (bank ^ 1) ||
                    !!(status & F_RETAINED) != !!(f->flags & TAAU_FRAME_FLAG_TEMPORAL)) {
                    ret = -EPROTO;
                    goto uncertain;
                }
                /* The engine has joined DDR work. ACK permits transport; the
                 * independent output lease stays held until FRAME_RELEASE.
                 */
                d->frame_id = f->frame_id;
                d->frame_have_id = true;
                d->frame_output_owned = true;
                d->frame_retained = !!(f->flags & TAAU_FRAME_FLAG_TEMPORAL);
                d->frame_next_bank = bank ^ 1;
                frame_write(d, F_DONE_ACK, d->frame_sequence);
                ret = frame_idle(d, &status);
                if (ret)
                    goto uncertain;
                d->inflight = false;
                return 0;
            }
        }
        if (signal_pending(current)) {
            ret = -EINTR;
            goto uncertain;
        }
        if (time_after_eq(jiffies, deadline)) {
            ret = -ETIMEDOUT;
            goto uncertain;
        }
        usleep_range(100, 200);
    }
uncertain:
    quarantine(d, ret);
    return ret;
}

static int release_frame(struct taau_device *d, const struct taau_frame_release *release)
{
    u32 status;
    int ret;

    if (release->abi_version != TAAU_FRAME_TRANSPORT_VERSION)
        return -EINVAL;
    if (!d->frame_output_owned)
        return -ENOENT;
    if (release->frame_id != d->frame_id || (release->sequence && release->sequence != d->frame_sequence))
        return -EINVAL;
    ret = check_idle(d, "frame-release-idle");
    if (!ret)
        ret = frame_idle(d, &status);
    if (ret)
        return session_failure(d, ret);
    frame_write(d, F_RELEASE, d->frame_sequence);
    d->frame_output_owned = false;
    ret = frame_idle(d, &status);
    if (ret) {
        /* A rejected/lost release retains the software lease too. */
        d->frame_output_owned = true;
        return session_failure(d, ret);
    }
    return 0;
}

/* Separate ordered commit observation establishes host visibility. Read each
 * little-endian word once AFTER dma_rmb(); MMIO TX/idle status is insufficient.
 */
static int marker_state(struct taau_device *d, u32 sequence, u16 tag)
{
    u32 words[TAAU_CTL_MARKER_BYTES / sizeof(u32)];
    u32 commit = le32_to_cpu(READ_ONCE(d->marker[TAAU_CTL_MARKER_COMMIT_WORD]));
    unsigned int i;

    if (!commit)
        return 0;
    if (commit != sequence)
        return -EPROTO;
    dma_rmb();
    for (i = 0; i < ARRAY_SIZE(words); i++)
        words[i] = le32_to_cpu(READ_ONCE(d->marker[i]));
    return taau_marker_matches(words, d->epoch, sequence, tag) ? 1 : -EPROTO;
}

static int await_completion(struct taau_device *d, u32 previous,
                            const struct taau_transport_xfer *xfer)
{
    unsigned long deadline = jiffies + msecs_to_jiffies(TRANSFER_TIMEOUT_MS);
    bool host_ack_sent = false;
    u32 status, accepted;
    int ret, marker;

    for (;;) {
        /* Read acceptance first: status sampled before acceptance may still
         * be idle even though a later ACCEPTED_SEQ read already sees the job.
         */
        accepted = reg_read(d, TAAU_CTL_ACCEPTED_SEQ);
        ret = check_status(d, &status, "transfer-poll-status");
        if (ret) {
            /* Log only the acceptance already sampled above and software-owned
             * metadata. Failure must not cause another BAR read or submission.
             */
            dev_err(&d->pdev->dev,
                    "transfer snapshot: previous=%u accepted=%u submitted=%u direction=%u bytes=%u ddr=0x%08x payload_dma=%pad errno=%d; no BAR rereads\n",
                    previous, accepted, d->sequence, xfer->direction,
                    xfer->bytes, xfer->ddr_offset, &d->payload_dma, ret);
            return ret;
        }
        if (accepted != d->sequence && accepted != previous)
            return -EPROTO;
        if (accepted == d->sequence) {
            if (!(status & TAAU_CTL_STATUS_BUSY))
                return -EPROTO;
            if (xfer->direction == TAAU_TRANSPORT_C2H && !host_ack_sent) {
                if (status & (TAAU_CTL_STATUS_DONE | TAAU_CTL_STATUS_ACK))
                    return -EPROTO;
                marker = marker_state(d, d->sequence, xfer->tag);
                if (marker < 0)
                    return marker;
                if (marker && (status & TAAU_CTL_STATUS_MARKER)) {
                    reg_write(d, TAAU_CTL_ACK_EPOCH_LO, lower_32_bits(d->epoch));
                    reg_write(d, TAAU_CTL_ACK_EPOCH_HI, upper_32_bits(d->epoch));
                    reg_write(d, TAAU_CTL_HOST_ACK, d->sequence);
                    host_ack_sent = true;
                }
            } else if (status & TAAU_CTL_STATUS_DONE) {
                u32 marker_flags = status & (TAAU_CTL_STATUS_MARKER | TAAU_CTL_STATUS_ACK);

                if (reg_read(d, TAAU_CTL_DONE_SEQ) != d->sequence ||
                    reg_read(d, TAAU_CTL_DONE_TAG) != xfer->tag ||
                    reg_read(d, TAAU_CTL_DONE_BYTES) != xfer->bytes ||
                    reg_read(d, TAAU_CTL_DONE_ERROR) != 0 ||
                    (xfer->direction == TAAU_TRANSPORT_C2H ?
                     marker_flags != (TAAU_CTL_STATUS_MARKER | TAAU_CTL_STATUS_ACK) :
                     marker_flags != 0))
                    return -EPROTO;
                reg_write(d, TAAU_CTL_DONE_ACK, d->sequence);
                /* Readback flushes the doorbell and verifies it was accepted.
                 * A completed but unacknowledged result is still uncertainty.
                 */
                ret = check_idle(d, "transfer-done-ack-idle");
                if (ret)
                    return ret;
                d->inflight = false;
                return 0;
            }
        }
        if (signal_pending(current))
            return -EINTR;
        if (time_after_eq(jiffies, deadline))
            return -ETIMEDOUT;
        usleep_range(50, 100);
    }
}

static int submit_transfer(struct taau_device *d, struct taau_transport_xfer *xfer)
{
    u32 previous = d->sequence;
    u32 status;
    void __user *user = u64_to_user_ptr(xfer->user_ptr);
    int ret;

    if (xfer->abi_version != TAAU_TRANSPORT_ABI_VERSION ||
        xfer->direction > TAAU_TRANSPORT_C2H || xfer->reserved ||
        xfer->sequence || xfer->tag || xfer->bytes < 32 ||
        xfer->bytes > TAAU_TRANSPORT_MAX_BYTES || (xfer->bytes & 31) ||
        (xfer->ddr_offset & 31) || xfer->ddr_offset > d->ddr_bytes ||
        xfer->bytes > d->ddr_bytes - xfer->ddr_offset)
        return -EINVAL;
    if (!xfer->user_ptr || !access_ok(user, xfer->bytes))
        return -EFAULT;
    if (d->sequence == U32_MAX)
        return -EOVERFLOW;
    ret = check_idle(d, "transfer-submit-idle");
    if (!ret)
        ret = frame_idle(d, &status);
    if (ret)
        return session_failure(d, ret);
    /* Known range denial is rejected BEFORE the posted doorbell. It does not
     * consume a sequence or quarantine an otherwise healthy epoch.
     */
    if (d->frame_configured && xfer->direction == TAAU_TRANSPORT_H2C &&
        !taau_frame_write_allowed(&d->frame_config, d->frame_retained, d->frame_next_bank,
                                  xfer->ddr_offset, xfer->bytes, d->ddr_bytes))
        return -EPERM;
    /* Preparing memory cannot start DMA. A user-copy failure here is safe. */
    memset(d->payload, 0, BUFFER_BYTES);
    memset(d->marker, 0, BUFFER_BYTES);
    if (xfer->direction == TAAU_TRANSPORT_H2C &&
        copy_from_user(d->payload, user, xfer->bytes))
        return -EFAULT;
    if (signal_pending(current))
        return -EINTR;
    dma_wmb();
    xfer->sequence = previous + 1;
    xfer->tag = (u16)xfer->sequence;
    reg_write(d, TAAU_CTL_DIRECTION, xfer->direction);
    reg_write(d, TAAU_CTL_HOST_LO, lower_32_bits(d->payload_dma));
    reg_write(d, TAAU_CTL_HOST_HI, upper_32_bits(d->payload_dma));
    reg_write(d, TAAU_CTL_DDR_ADDR, xfer->ddr_offset);
    reg_write(d, TAAU_CTL_BYTES, xfer->bytes);
    reg_write(d, TAAU_CTL_TAG, xfer->tag);
    reg_write(d, TAAU_CTL_MARKER_LO, lower_32_bits(d->marker_dma));
    reg_write(d, TAAU_CTL_MARKER_HI, upper_32_bits(d->marker_dma));
    pin_submission(d);
    d->inflight = true;
    d->sequence = xfer->sequence;
    reg_write(d, TAAU_CTL_SUBMIT, d->sequence);
    ret = await_completion(d, previous, xfer);
    if (ret) {
        quarantine(d, ret);
        return ret;
    }
    if (xfer->direction == TAAU_TRANSPORT_C2H &&
        copy_to_user(user, d->payload, xfer->bytes))
        return -EFAULT; /* Exact retirement already proved; no live DMA. */
    return 0;
}

static long transport_ioctl(struct file *file, unsigned int command, unsigned long arg)
{
    struct taau_device *d = file->private_data;
    union {
        struct taau_transport_xfer xfer;
        struct taau_frame_config config;
        struct taau_frame_exec exec;
        struct taau_frame_release release;
    } request;
    void __user *argument = (void __user *)arg;
    int ret;

    if (command != TAAU_TRANSPORT_XFER && command != TAAU_FRAME_CONFIG &&
        command != TAAU_FRAME_EXEC && command != TAAU_FRAME_RELEASE)
        return -ENOTTY;
    if (mutex_lock_interruptible(&d->mutex))
        return -ERESTARTSYS;
    if (d->removed || !d->usable || d->quarantined) {
        ret = -ENODEV;
        goto unlock;
    }
    if (copy_from_user(&request, argument, _IOC_SIZE(command))) {
        ret = -EFAULT;
        goto unlock;
    }
    switch (command) {
    case TAAU_TRANSPORT_XFER: ret = submit_transfer(d, &request.xfer); break;
    case TAAU_FRAME_CONFIG: ret = configure_frame(d, &request.config); break;
    case TAAU_FRAME_EXEC: ret = execute_frame(d, &request.exec); break;
    case TAAU_FRAME_RELEASE: ret = release_frame(d, &request.release); break;
    default: ret = -ENOTTY; break;
    }
    if (!ret && (command == TAAU_TRANSPORT_XFER || command == TAAU_FRAME_EXEC) &&
        copy_to_user(argument, &request, _IOC_SIZE(command)))
        ret = -EFAULT;
unlock:
    mutex_unlock(&d->mutex);
    return ret;
}

static int transport_open(struct inode *inode, struct file *file)
{
    struct miscdevice *misc = file->private_data;
    struct taau_device *d = container_of(misc, struct taau_device, misc);
    int ret = 0;

    mutex_lock(&d->mutex);
    if (d->removed || !d->usable || d->quarantined)
        ret = -ENODEV;
    else if (d->opened)
        ret = -EBUSY;
    else {
        kref_get(&d->refs);
        d->opened = true;
        file->private_data = d;
        nonseekable_open(inode, file);
    }
    mutex_unlock(&d->mutex);
    return ret;
}

static int transport_release(struct inode *inode, struct file *file)
{
    struct taau_device *d = file->private_data;

    mutex_lock(&d->mutex);
    d->opened = false;
    mutex_unlock(&d->mutex);
    kref_put(&d->refs, release_object);
    return 0;
}

static const struct file_operations transport_fops = {
    .owner = THIS_MODULE,
    .open = transport_open,
    .release = transport_release,
    .unlocked_ioctl = transport_ioctl,
#ifdef CONFIG_COMPAT
    .compat_ioctl = compat_ptr_ioctl,
#endif
};

/* Log only the value already read for this predicate. In particular, do not
 * dump or reread BAR4 after an error: another MMIO request can change the
 * observed failure or obscure the first failing stage.
 */
static bool probe_expect_reg(struct taau_device *d, unsigned int offset,
                             u32 expected, int error)
{
    u32 actual = reg_read(d, offset);

    if (actual == expected)
        return true;
    dev_err(&d->pdev->dev,
            "BAR4 probe register mismatch: offset=0x%03x actual=0x%08x expected=0x%08x errno=%d\n",
            offset, actual, expected, error);
    return false;
}

static int probe_identity(struct taau_device *d)
{
    if (!probe_expect_reg(d, TAAU_CTL_MAGIC, TAAU_CTL_MAGIC_VALUE, -ENODEV) ||
        !probe_expect_reg(d, TAAU_CTL_VERSION, TAAU_CTL_VERSION_VALUE, -ENODEV) ||
        !probe_expect_reg(d, TAAU_CTL_CAPABILITIES,
            TAAU_CTL_CAP_BOUNDED_DMA | TAAU_CTL_CAP_ORDERED_MARKER, -ENODEV) ||
        !probe_expect_reg(d, TAAU_CTL_MAX_CHUNK, TAAU_CTL_MAX_BYTES, -ENODEV))
        return -ENODEV;
    d->ddr_bytes = reg_read(d, TAAU_CTL_DDR_BYTES);
    if (d->ddr_bytes < TAAU_CTL_MAX_BYTES || (d->ddr_bytes & 31)) {
        dev_err(&d->pdev->dev,
                "BAR4 probe DDR size invalid: offset=0x%03x actual=0x%08x minimum=%u alignment=32 errno=%d\n",
                TAAU_CTL_DDR_BYTES, d->ddr_bytes, TAAU_CTL_MAX_BYTES, -ENODEV);
        return -ENODEV;
    }
    /* Pristine hardware epoch only. Never adopt or reset a previous session. */
    if (!probe_expect_reg(d, TAAU_CTL_STATUS, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_ENABLE, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_EPOCH_LO, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_EPOCH_HI, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_ACCEPTED_SEQ, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_REJECT, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_DONE_SEQ, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_DONE_ERROR, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_DONE_BYTES, 0, -EBUSY) ||
        !probe_expect_reg(d, TAAU_CTL_DONE_TAG, 0, -EBUSY))
        return -EBUSY;
    return 0;
}

static int await_probe_ready(struct taau_device *d)
{
    unsigned long deadline = jiffies + msecs_to_jiffies(FRAME_TIMEOUT_MS);
    u32 ready = 0;
    bool ready_seen = false;
    int ret;

    for (;;) {
        if (pci_dev_is_disconnected(d->pdev)) {
            ret = -ENODEV;
            break;
        }
        ready = reg_read(d, TAAU_CTL_READY);
        ready_seen = true;
        if (ready == 1)
            return 0;
        if (ready != 0) {
            ret = -EIO;
            break;
        }
        if (signal_pending(current)) {
            ret = -EINTR;
            break;
        }
        if (time_after_eq(jiffies, deadline)) {
            ret = -ETIMEDOUT;
            break;
        }
        usleep_range(100, 200);
    }
    dev_err(&d->pdev->dev,
            "BAR4 probe READY failed: errno=%d read_seen=%u last=0x%08x expected=0x00000001\n",
            ret, ready_seen, ready);
    return ret;
}

static int transport_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
    struct taau_device *d;
    const char *stage = "allocate-object";
    bool epoch_written = false;
    u16 command;
    int ret;

    if (!target_bdf || strcmp(target_bdf, pci_name(pdev)))
        return -ENODEV;
    d = kzalloc(sizeof(*d), GFP_KERNEL);
    if (!d) {
        dev_err(&pdev->dev, "BAR4 probe failed: stage=%s errno=%d epoch_written=0; no SUBMIT written\n",
                stage, -ENOMEM);
        return -ENOMEM;
    }
    d->pdev = pci_dev_get(pdev);
    mutex_init(&d->mutex);
    kref_init(&d->refs);
    stage = "allocate-name";
    d->name = kasprintf(GFP_KERNEL, "taau-%s", pci_name(pdev));
    if (!d->name) {
        ret = -ENOMEM;
        goto fail;
    }
    stage = "pci-enable-memory";
    ret = pci_enable_device_mem(pdev);
    if (ret)
        goto fail;
    d->pci_enabled = true;
    pci_clear_master(pdev);
    stage = "bar4-resource";
    if (!(pci_resource_flags(pdev, CONTROL_BAR) & IORESOURCE_MEM) ||
        pci_resource_len(pdev, CONTROL_BAR) < CONTROL_MIN_SIZE) {
        ret = -ENODEV;
        goto fail;
    }
    stage = "bar4-region";
    ret = pci_request_region(pdev, CONTROL_BAR, DRIVER_NAME);
    if (ret)
        goto fail;
    d->region_owned = true;
    d->mapped_bytes = min_t(resource_size_t, pci_resource_len(pdev, CONTROL_BAR), CONTROL_SIZE);
    stage = "bar4-map";
    d->bar = pci_iomap(pdev, CONTROL_BAR, d->mapped_bytes);
    if (!d->bar) {
        ret = -ENOMEM;
        goto fail;
    }
    stage = "bar4-identity";
    ret = probe_identity(d);
    if (ret)
        goto fail;
    stage = "dma-mask";
    ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(64));
    if (ret)
        ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(32));
    if (ret)
        goto fail;
    stage = "dma-buffers";
    d->payload = dma_alloc_coherent(&pdev->dev, BUFFER_BYTES, &d->payload_dma, GFP_KERNEL);
    d->marker = dma_alloc_coherent(&pdev->dev, BUFFER_BYTES, &d->marker_dma, GFP_KERNEL);
    if (!d->payload || !d->marker) {
        ret = -ENOMEM;
        goto fail;
    }
    /* Require complete, distinct 4-KiB pages even on unusual DMA backends. */
    stage = "dma-buffer-layout";
    if ((d->payload_dma & (BUFFER_BYTES - 1)) ||
        (d->marker_dma & (BUFFER_BYTES - 1)) ||
        d->payload_dma == d->marker_dma ||
        d->payload_dma > U64_MAX - BUFFER_BYTES ||
        d->marker_dma > U64_MAX - BUFFER_BYTES) {
        ret = -ERANGE;
        goto fail;
    }
    memset(d->payload, 0, BUFFER_BYTES);
    memset(d->marker, 0, BUFFER_BYTES);
    dma_wmb();
    do {
        get_random_bytes(&d->epoch, sizeof(d->epoch));
    } while (!d->epoch);
    epoch_written = true;
    reg_write(d, TAAU_CTL_EPOCH_LO, lower_32_bits(d->epoch));
    reg_write(d, TAAU_CTL_EPOCH_HI, upper_32_bits(d->epoch));
    /* The active adapter gates native channels with session ENABLE. Establish
     * BME first; no descriptor addresses or SUBMIT have been written yet.
     * Native packetization is capped at 128 B, the minimum legal MPS/MRRS,
     * independently of a larger negotiated Device Control setting.
     */
    pci_set_master(pdev);
    stage = "bus-master-readback";
    ret = pci_read_config_word(pdev, PCI_COMMAND, &command);
    if (ret || !(command & PCI_COMMAND_MASTER)) {
        ret = -EIO;
        goto fail;
    }
    stage = "ready";
    ret = await_probe_ready(d);
    if (ret)
        goto fail;
    reg_write(d, TAAU_CTL_ENABLE, 1);
    stage = "enable-idle";
    ret = check_idle(d, "enable-idle");
    if (ret)
        goto fail;
    d->misc.minor = MISC_DYNAMIC_MINOR;
    d->misc.name = d->name;
    d->misc.fops = &transport_fops;
    d->misc.parent = &pdev->dev;
    d->misc.mode = 0600;
    d->usable = true;
    pci_set_drvdata(pdev, d);
    stage = "misc-register";
    ret = misc_register(&d->misc);
    if (ret) {
        pci_set_drvdata(pdev, NULL);
        goto fail;
    }
    dev_info(&pdev->dev, "experimental BAR4 transport enabled, max %u bytes; no DMA until ioctl\n",
             TAAU_TRANSPORT_MAX_BYTES);
    return 0;
fail:
    dev_err(&pdev->dev,
            "BAR4 probe failed: stage=%s errno=%d epoch_written=%u; no SUBMIT written\n",
            stage, ret, epoch_written);
    if (epoch_written)
        dev_err(&pdev->dev,
                "BAR4 probe software context: expected_epoch=0x%016llx expected_sequence=0x%08x; no additional register reads\n",
                (unsigned long long)d->epoch, d->sequence);
    if (d->pci_enabled)
        pci_clear_master(pdev);
    /* Probe never writes SUBMIT or descriptor addresses, so its allocations
     * have never been offered to DMA even if ENABLE itself was rejected.
     */
    release_resources(d);
    kref_put(&d->refs, release_object);
    return ret;
}

static void transport_remove(struct pci_dev *pdev)
{
    struct taau_device *d = pci_get_drvdata(pdev);
    u32 status;
    int ret = 0;

    /* Do not hold our mutex across misc_deregister: open holds the misc lock
     * while entering transport_open. Existing FDs retain their own kref.
     */
    misc_deregister(&d->misc);
    mutex_lock(&d->mutex);
    d->removed = true;
    d->usable = false;
    pci_clear_master(pdev);
    if (d->ever_submitted && !d->quarantined) {
        ret = d->inflight ? -EBUSY : check_idle(d, "remove-idle");
        if (!ret)
            ret = frame_idle(d, &status);
        if (ret)
            quarantine(d, ret);
    }
    if (!d->quarantined)
        release_resources(d);
    mutex_unlock(&d->mutex);
    pci_set_drvdata(pdev, NULL);
    /* Quarantine intentionally retains the original kref and pci_dev ref,
     * including after hot removal. Closing an old FD cannot free either.
     */
    if (!d->quarantined)
        kref_put(&d->refs, release_object);
}

static void transport_shutdown(struct pci_dev *pdev)
{
    struct taau_device *d = pci_get_drvdata(pdev);
    u32 status;

    mutex_lock(&d->mutex);
    d->usable = false;
    pci_clear_master(pdev);
    if (d->ever_submitted && (d->inflight || check_idle(d, "shutdown-idle") || frame_idle(d, &status)))
        quarantine(d, -ESHUTDOWN);
    /* Shutdown does not release any mapping or attempt an epoch reset. */
    mutex_unlock(&d->mutex);
}

static const struct pci_device_id transport_ids[] = {
    { PCI_DEVICE(0x22c2, 0x1100) },
    { }
};
/* Deliberately no MODULE_DEVICE_TABLE: no automatic PCI modalias loading. */
static struct pci_driver transport_driver = {
    .name = DRIVER_NAME,
    .id_table = transport_ids,
    .probe = transport_probe,
    .remove = transport_remove,
    .shutdown = transport_shutdown,
    .driver = { .suppress_bind_attrs = true },
};
module_pci_driver(transport_driver);

MODULE_DESCRIPTION("Experimental Tang bounded DMA proof transport, BAR4 v1");
MODULE_LICENSE("GPL");
MODULE_VERSION("0.1");
