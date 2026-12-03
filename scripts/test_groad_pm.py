#!/usr/bin/env python3
"""Exercise production GROAD power-management helpers without FPGA access.

The C functions are extracted verbatim from the driver, then compiled against
fault-injected MMIO, workqueue and locking callbacks. These tests establish
ordering and failure containment, not Linux PM scheduling or hardware resume.
"""
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
DMA = ROOT / "third_party/dma_ip_drivers/XDMA/linux-kernel/xdma"


def function(source, name):
    match = re.search(
        r"^(?:static\s+)?(?:inline\s+)?(?:int|bool|void|unsigned int|unsigned long long)\s+"
        + re.escape(name) + r"\([^;]*?\)\s*\{", source, re.M)
    if not match:
        raise AssertionError(f"Cannot extract production function {name}")
    opening = source.index("{", match.start())
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[match.start():end] + "\n"


def execute(source):
    with tempfile.TemporaryDirectory(prefix="groad-pm-") as directory:
        path = Path(directory)
        harness = path / "test.c"
        executable = path / "test"
        harness.write_text(source)
        subprocess.run([
            "cc", "-std=gnu11", "-Wall", "-Wextra", "-Werror", "-O1",
            "-Wno-unused-parameter",
            "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
            "-I", str(DMA), str(harness), "-o", str(executable),
        ], check=True)
        subprocess.run([str(executable)], check=True)


STUBS = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include "groad_recovery.h"
typedef uint8_t u8;
typedef uint32_t u32;
typedef uint64_t u64;
typedef size_t resource_size_t;
typedef struct { unsigned long long counter; } atomic64_t;
typedef struct { int counter; } atomic_t;
struct list_head { bool empty; };
struct pci_dev { bool offline; };
struct xdma_dev { bool unsafe; };
struct xdma_pci_dev { struct pci_dev *pdev; struct xdma_dev *xdev; };
struct drm_device { void *dev; };
struct groad_context { bool cancelled; unsigned long long recovery_epoch; };
struct groad_drm_device {
    struct drm_device drm;
    struct xdma_pci_dev *xpdev;
    int submit_lock, hw_lock;
    void *wq;
    bool stopping, suspending, recovering, wedged, dma_uncertain;
    u32 pm_raster_version;
    atomic64_t recovery_epoch;
    atomic_t vram_slot;
    struct { bool valid; } texture_cache_binding;
    struct list_head quarantined_jobs;
    u8 *user_bar;
    resource_size_t user_bar_size;
};
#define __iomem
#define READ_ONCE(value) (value)
#define WRITE_ONCE(value, new_value) ((value) = (new_value))
#define NSEC_PER_MSEC 1000000ULL
#define dev_warn(...) ((void)0)
#define dev_err(...) ((void)0)
#define dev_info(...) ((void)0)
#define min_t(type, a, b) ((type)(a) < (type)(b) ? (type)(a) : (type)(b))
#define lockdep_assert_held(lock) assert(*(lock))
static struct groad_drm_device gdev;
static struct xdma_pci_dev xpdev;
static struct pci_dev pdev;
static struct xdma_dev xdev;
static u32 registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_CONTROL_BAR_SIZE) / 4];
static unsigned long long now;
static unsigned int mmio_reads, mmio_writes, drain_calls, completed_resets;
static unsigned long long pre_suspend_epoch;
static bool fault_after_drain, lose_dma_after_drain, lose_context_after_drain;
static bool stop_after_drain;
static bool recovery_fail, recovery_stall, stale_generation;
static bool magic_changes_after_reset, version_changes_after_reset;
static unsigned int readiness_delay, cases;
static int groad_context_status(struct groad_drm_device *, struct groad_context *);
static int groad_control_read_u32(struct groad_drm_device *, u32, u32 *);
static bool list_empty(const struct list_head *list) { return list->empty; }
static bool xdma_device_dma_unsafe(struct xdma_dev *dev) { return dev->unsafe; }
static bool pci_channel_offline(struct pci_dev *dev) { return dev->offline; }
static unsigned long long atomic64_read(const atomic64_t *value) { return value->counter; }
static void atomic64_inc(atomic64_t *value) { value->counter++; }
static void atomic_set(atomic_t *value, int next) { value->counter = next; }
static void mutex_lock(int *lock) { assert(!*lock); *lock = 1; }
static void mutex_unlock(int *lock) { assert(*lock); *lock = 0; }
static unsigned long long ktime_get_ns(void) { return now * NSEC_PER_MSEC; }
static void usleep_range(unsigned int low, unsigned int high) {
    assert(low <= high); now++;
}
static u32 ioread32(const void *address) {
    uintptr_t byte = (uintptr_t)address - (uintptr_t)registers;
    assert(gdev.hw_lock && byte < sizeof(registers) && !(byte & 3));
    mmio_reads++;
    if (byte == GROAD_DIAG_STATUS_REG && readiness_delay) {
        readiness_delay--;
        return 0;
    }
    return registers[byte / 4];
}
static void iowrite32(u32 value, void *address) {
    uintptr_t byte = (uintptr_t)address - (uintptr_t)registers;
    assert(gdev.hw_lock && byte == GROAD_RECOVERY_CONTROL_REG && value == 1);
    mmio_writes++;
    if (recovery_stall) {
        registers[GROAD_RECOVERY_STATUS_REG / 4] = GROAD_RECOVERY_BUSY;
    } else if (recovery_fail) {
        registers[GROAD_RECOVERY_STATUS_REG / 4] = GROAD_RECOVERY_FAILED;
        registers[GROAD_RECOVERY_REASON_REG / 4] = 2;
    } else {
        registers[GROAD_RECOVERY_STATUS_REG / 4] = GROAD_RECOVERY_DONE |
            GROAD_RECOVERY_DRAINED;
        if (!stale_generation) registers[GROAD_RECOVERY_GENERATION_REG / 4]++;
        completed_resets++;
        if (magic_changes_after_reset)
            registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_MAGIC) / 4] = 0;
        if (version_changes_after_reset)
            registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_VERSION) / 4]++;
    }
}
static void flush_workqueue(void *queue) {
    struct groad_context queued = { .recovery_epoch = pre_suspend_epoch };
    u32 status;
    assert(queue == gdev.wq && queue && gdev.suspending);
    assert(!gdev.stopping && !gdev.submit_lock && !gdev.hw_lock);
    assert(gdev.recovery_epoch.counter != pre_suspend_epoch);
    assert(groad_context_status(&gdev, &queued) != 0);
    /* A job which already owns hardware must still be able to finish. */
    mutex_lock(&gdev.hw_lock);
    assert(groad_control_read_u32(&gdev, GROAD_REG_STATUS, &status) == 0);
    mutex_unlock(&gdev.hw_lock);
    drain_calls++;
    if (fault_after_drain) gdev.wedged = true;
    if (lose_dma_after_drain) gdev.dma_uncertain = true;
    if (lose_context_after_drain) gdev.quarantined_jobs.empty = false;
    if (stop_after_drain) gdev.stopping = true;
}
'''


TESTS = r'''
static void fixture(void) {
    memset(&gdev, 0, sizeof(gdev));
    memset(&xpdev, 0, sizeof(xpdev));
    memset(&pdev, 0, sizeof(pdev));
    memset(&xdev, 0, sizeof(xdev));
    memset(registers, 0, sizeof(registers));
    gdev.xpdev = &xpdev; xpdev.pdev = &pdev; xpdev.xdev = &xdev;
    gdev.wq = &gdev;
    gdev.user_bar = (u8 *)registers; gdev.user_bar_size = sizeof(registers);
    gdev.quarantined_jobs.empty = true;
    gdev.texture_cache_binding.valid = true;
    gdev.recovery_epoch.counter = pre_suspend_epoch = 41;
    gdev.vram_slot.counter = 7;
    registers[GROAD_DIAG_MAGIC_REG / 4] = GROAD_DIAG_MAGIC;
    registers[GROAD_DIAG_STATUS_REG / 4] = GROAD_DIAG_READY;
    registers[GROAD_RECOVERY_MAGIC_REG / 4] = GROAD_RECOVERY_MAGIC;
    registers[GROAD_RECOVERY_GENERATION_REG / 4] = 17;
    registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_MAGIC) / 4] = GROAD_RASTER_MAGIC;
    registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_VERSION) / 4] = 0x000f00a5;
    now = mmio_reads = mmio_writes = drain_calls = completed_resets = 0;
    fault_after_drain = lose_dma_after_drain = lose_context_after_drain = false;
    recovery_fail = recovery_stall = stale_generation = stop_after_drain = false;
    magic_changes_after_reset = version_changes_after_reset = false;
    readiness_delay = 0;
}
static void unlocked(void) { assert(!gdev.submit_lock && !gdev.hw_lock); }
static void suspend_success(void) {
    pre_suspend_epoch = gdev.recovery_epoch.counter;
    assert(groad_drm_pm_suspend(&gdev) == 0);
    unlocked();
    assert(gdev.suspending && gdev.stopping && !gdev.wedged);
    assert(!gdev.texture_cache_binding.valid);
    assert(gdev.recovery_epoch.counter != pre_suspend_epoch);
    assert(gdev.pm_raster_version == 0x000f00a5);
    cases++;
}
static void resume_success(void) {
    struct groad_context old = { .recovery_epoch = pre_suspend_epoch };
    unsigned long long residency_epoch = gdev.recovery_epoch.counter;
    assert(groad_drm_pm_resume(&gdev) == 0);
    unlocked();
    assert(!gdev.suspending && !gdev.stopping && !gdev.wedged);
    assert(!gdev.texture_cache_binding.valid && gdev.vram_slot.counter == -1);
    assert(gdev.recovery_epoch.counter != residency_epoch);
    assert(groad_context_status(&gdev, &old) == -EIO);
    old.recovery_epoch = gdev.recovery_epoch.counter;
    assert(groad_context_status(&gdev, &old) == 0);
    cases++;
}
static void suspend_failure(int error) {
    assert(groad_drm_pm_suspend(&gdev) == error);
    unlocked(); assert(gdev.stopping && gdev.wedged);
    unsigned int writes = mmio_writes;
    assert(groad_drm_pm_resume(&gdev) < 0);
    assert(mmio_writes == writes && gdev.stopping && gdev.wedged);
    cases++;
}
static void resume_failure(int error) {
    unsigned long long epoch = gdev.recovery_epoch.counter;
    assert(groad_drm_pm_resume(&gdev) == error);
    unlocked(); assert(gdev.stopping && gdev.wedged);
    assert(!gdev.texture_cache_binding.valid);
    assert(gdev.recovery_epoch.counter == epoch);
    unsigned int writes = mmio_writes;
    assert(groad_drm_pm_resume(&gdev) < 0);
    assert(mmio_writes == writes && gdev.stopping && gdev.wedged);
    cases++;
}
static void ready_failure(u32 status) {
    fixture(); registers[GROAD_DIAG_STATUS_REG / 4] = status;
    mutex_lock(&gdev.hw_lock);
    assert(groad_pm_wait_ready(&gdev) == -ETIMEDOUT);
    mutex_unlock(&gdev.hw_lock);
    assert(now == GROAD_PM_TIMEOUT_MS && !mmio_writes);
    cases++;
}
int main(void) {
    assert(groad_drm_pm_suspend(NULL) == 0);
    assert(groad_drm_pm_resume(NULL) == 0);
    groad_drm_pm_fail(NULL);

    fixture();
    for (unsigned int i = 0; i < 4; i++) {
        suspend_success();
        assert(mmio_writes == i * 2 + 1 && drain_calls == i + 1);
        /* Normal worker MMIO remains forbidden while suspended. */
        u32 value; unsigned int before = mmio_reads;
        assert(groad_control_read_u32(&gdev, GROAD_REG_STATUS, &value) == -ENODEV);
        assert(mmio_reads == before);
        gdev.texture_cache_binding.valid = true; /* A stale cache cannot survive resume. */
        resume_success();
        assert(mmio_writes == i * 2 + 2);
    }
    assert(completed_resets == 8);

    for (unsigned int bit = 0; bit < 5; bit++)
        ready_failure(GROAD_DIAG_READY & ~(1u << bit));
    ready_failure(GROAD_DIAG_READY | (1u << 5)); /* DDR UI held in reset. */
    ready_failure(~0u); /* A poisoned BAR read must never count as ready. */
    fixture(); readiness_delay = GROAD_PM_TIMEOUT_MS;
    mutex_lock(&gdev.hw_lock); assert(groad_pm_wait_ready(&gdev) == 0);
    mutex_unlock(&gdev.hw_lock); assert(now == GROAD_PM_TIMEOUT_MS); cases++;
    fixture(); readiness_delay = GROAD_PM_TIMEOUT_MS + 1;
    suspend_failure(-ETIMEDOUT); assert(!mmio_writes);

    for (unsigned int bad = 0; bad < 2; bad++) {
        fixture(); registers[GROAD_DIAG_MAGIC_REG / 4] = bad ? ~0u : 0;
        suspend_failure(-ENODEV); assert(!mmio_writes && now == 0);
    }
    fixture(); gdev.user_bar = NULL;
    /* No queued hardware work is modeled for a missing aperture. */
    mutex_lock(&gdev.hw_lock); assert(groad_pm_wait_ready(&gdev) == -ENODEV);
    mutex_unlock(&gdev.hw_lock); assert(!mmio_reads && !mmio_writes); cases++;
    fixture(); pdev.offline = true;
    mutex_lock(&gdev.hw_lock); assert(groad_pm_wait_ready(&gdev) == -ENODEV);
    mutex_unlock(&gdev.hw_lock); assert(!mmio_reads && !mmio_writes); cases++;

    fixture(); registers[GROAD_RECOVERY_MAGIC_REG / 4] = 0;
    assert(groad_drm_pm_suspend(&gdev) == -EOPNOTSUPP);
    assert(!gdev.suspending && !gdev.stopping && !gdev.wedged && !mmio_writes);
    assert(gdev.recovery_epoch.counter != pre_suspend_epoch); unlocked(); cases++;
    fixture(); registers[GROAD_RECOVERY_MAGIC_REG / 4] = ~0u;
    suspend_failure(-ENODEV); assert(!mmio_writes);

    fixture(); gdev.wedged = true;
    assert(groad_drm_pm_suspend(&gdev) == -EBUSY);
    assert(gdev.wedged && !gdev.suspending && !drain_calls && !mmio_reads); cases++;
    fixture(); gdev.stopping = true;
    assert(groad_drm_pm_suspend(&gdev) == -EBUSY);
    assert(gdev.stopping && !drain_calls && !mmio_reads); cases++;
    fixture(); gdev.suspending = true;
    assert(groad_drm_pm_suspend(&gdev) == -EBUSY);
    assert(!drain_calls && !mmio_reads); cases++;
    fixture(); fault_after_drain = true; suspend_failure(-EIO); assert(!mmio_writes);
    fixture(); lose_dma_after_drain = true; suspend_failure(-EIO); assert(gdev.dma_uncertain);
    fixture(); lose_context_after_drain = true; suspend_failure(-EIO);
    assert(!gdev.quarantined_jobs.empty);
    fixture(); stop_after_drain = true; suspend_failure(-EIO);
    fixture(); xdev.unsafe = true; suspend_failure(-EIO); assert(xdev.unsafe);
    fixture(); registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_MAGIC) / 4] = 0;
    suspend_failure(-ENODEV); assert(!mmio_writes);
    for (unsigned int bad = 0; bad < 2; bad++) {
        fixture(); registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_VERSION) / 4] = bad ? ~0u : 0;
        suspend_failure(-ENODEV); assert(!mmio_writes);
    }

    fixture(); recovery_fail = true; suspend_failure(-EIO); assert(mmio_writes == 1);
    fixture(); recovery_stall = true; suspend_failure(-EIO);
    assert(mmio_writes == 1 && now == GROAD_PM_TIMEOUT_MS);
    fixture(); stale_generation = true; suspend_failure(-EIO);
    assert(mmio_writes == 1 && now == GROAD_PM_TIMEOUT_MS);
    fixture(); registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_STATUS) / 4] = 1;
    suspend_failure(-EIO); assert(mmio_writes == 1);
    /* Identity is valid before REQUEST and changes only at reset completion. */
    fixture(); magic_changes_after_reset = true;
    suspend_failure(-ENODEV); assert(mmio_writes == 1 && completed_resets == 1);
    fixture(); version_changes_after_reset = true;
    suspend_failure(-ENODEV); assert(mmio_writes == 1 && completed_resets == 1);

    fixture(); resume_failure(-EIO); assert(!mmio_reads && !mmio_writes);
    fixture(); suspend_success(); gdev.dma_uncertain = true;
    resume_failure(-EIO); assert(gdev.dma_uncertain && mmio_writes == 1);
    fixture(); suspend_success(); xdev.unsafe = true;
    resume_failure(-EIO); assert(xdev.unsafe && mmio_writes == 1);
    fixture(); suspend_success(); gdev.quarantined_jobs.empty = false;
    resume_failure(-EIO); assert(!gdev.quarantined_jobs.empty && mmio_writes == 1);
    fixture(); suspend_success(); pdev.offline = true;
    resume_failure(-ENODEV); assert(mmio_writes == 1);
    fixture(); suspend_success(); registers[GROAD_DIAG_STATUS_REG / 4] = 0;
    resume_failure(-ETIMEDOUT); assert(mmio_writes == 1);
    fixture(); suspend_success();
    registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_VERSION) / 4]++;
    resume_failure(-ENODEV); assert(mmio_writes == 1);
    fixture(); suspend_success();
    registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_MAGIC) / 4] = ~0u;
    resume_failure(-ENODEV); assert(mmio_writes == 1);
    fixture(); suspend_success(); recovery_fail = true;
    resume_failure(-EIO); assert(mmio_writes == 2);
    fixture(); suspend_success(); registers[GROAD_RECOVERY_MAGIC_REG / 4] = ~0u;
    resume_failure(-EIO); assert(mmio_writes == 1);
    fixture(); suspend_success(); magic_changes_after_reset = true;
    resume_failure(-ENODEV); assert(mmio_writes == 2 && completed_resets == 2);
    fixture(); suspend_success(); version_changes_after_reset = true;
    resume_failure(-ENODEV); assert(mmio_writes == 2 && completed_resets == 2);
    fixture(); suspend_success();
    registers[GROAD_RECOVERY_STATUS_REG / 4] = GROAD_RECOVERY_BRIDGE_FAULT;
    resume_failure(-EIO); assert(mmio_writes == 1);
    fixture(); suspend_success();
    registers[(GROAD_CONTROL_BAR_OFFSET + GROAD_REG_STATUS) / 4] = ~0u;
    resume_failure(-EIO); assert(mmio_writes == 2);
    fixture(); suspend_success(); groad_drm_pm_fail(&gdev);
    assert(gdev.wedged && gdev.stopping && !gdev.texture_cache_binding.valid);
    resume_failure(-EIO); assert(mmio_writes == 1);

    printf("PASS actual GROAD PM helpers: %u cases, admission/drain/MMIO ordering, repeated resume, VRAM epochs, readiness/reset faults and sticky containment\n", cases);
    return 0;
}
'''


MODULE_STUBS = r'''
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
struct device { void *data; };
struct pci_dev { struct device dev; bool master; };
struct xdma_dev { bool unsafe, offline, suspended; };
struct groad_drm_device { bool suspended, failed; };
struct xdma_pci_dev {
    struct pci_dev *pdev;
    struct xdma_dev *xdev;
    struct groad_drm_device *groad_drm;
};
struct dev_pm_ops {
    int (*suspend)(struct device *), (*resume)(struct device *);
    int (*freeze)(struct device *), (*thaw)(struct device *);
    int (*poweroff)(struct device *), (*restore)(struct device *);
};
#define dev_info(...) ((void)0)
#define dev_err(...) ((void)0)
#define XDEV_FLAG_OFFLINE 1
#define to_pci_dev(device_ptr) ((struct pci_dev *)((char *)(device_ptr) - offsetof(struct pci_dev, dev)))
static struct pci_dev pdev;
static struct xdma_dev xdev;
static struct groad_drm_device gdev;
static struct xdma_pci_dev xpdev;
static int step, gpu_stop_step, dma_stop_step, dma_start_step, gpu_start_step;
static int master_on_step, master_off_step, fail_step, quiesce_step, cases;
static int gpu_suspend_error, gpu_resume_error, dma_suspend_error, dma_resume_error;
static bool poison_suspend, offline_suspend;
static void *dev_get_drvdata(struct device *dev) { return dev->data; }
static int groad_drm_pm_suspend(struct groad_drm_device *dev) {
    assert(dev == xpdev.groad_drm && !gpu_stop_step && !dma_stop_step);
    gpu_stop_step = ++step;
    if (!gpu_suspend_error && dev) dev->suspended = true;
    return gpu_suspend_error;
}
static int xdma_device_suspend(struct pci_dev *pci, struct xdma_dev *dev) {
    assert(pci == &pdev && dev == &xdev && pdev.master);
    assert(gpu_stop_step && !master_off_step && (!xpdev.groad_drm || gdev.suspended));
    dma_stop_step = ++step;
    if (!dma_suspend_error) dev->suspended = true;
    if (!dma_suspend_error || offline_suspend) dev->offline = true;
    if (poison_suspend) dev->unsafe = true;
    return dma_suspend_error;
}
static int xdma_device_resume(struct pci_dev *pci, struct xdma_dev *dev) {
    assert(pci == &pdev && dev == &xdev && !pdev.master);
    assert(!master_on_step && !gpu_start_step);
    dma_start_step = ++step;
    if (!dma_resume_error) { dev->suspended = false; dev->offline = false; }
    return dma_resume_error;
}
static int groad_drm_pm_resume(struct groad_drm_device *dev) {
    assert(dev == xpdev.groad_drm && pdev.master && !xdev.offline);
    assert(!dev || dev->suspended);
    assert(dma_stop_step || dma_start_step);
    gpu_start_step = ++step;
    if (!gpu_resume_error && dev) dev->suspended = false;
    return gpu_resume_error;
}
static void groad_drm_pm_fail(struct groad_drm_device *dev) {
    assert(dev == xpdev.groad_drm && !quiesce_step);
    fail_step = ++step;
    if (dev) dev->failed = true;
}
static int xdma_device_quiesce(struct xdma_dev *dev) {
    assert(dev == &xdev && fail_step && !master_off_step);
    quiesce_step = ++step; dev->offline = true; return 0;
}
static bool xdma_device_dma_unsafe(struct xdma_dev *dev) { return dev->unsafe; }
static bool xdma_device_flag_check(struct xdma_dev *dev, unsigned int flag) {
    assert(flag == XDEV_FLAG_OFFLINE); return dev->offline;
}
static void pci_clear_master(struct pci_dev *dev) {
    assert(dev == &pdev && !master_off_step);
    assert((dma_stop_step && !dma_suspend_error) || quiesce_step);
    dev->master = false; master_off_step = ++step;
}
static void pci_set_master(struct pci_dev *dev) {
    assert(dev == &pdev && dma_start_step && !dma_resume_error && !dev->master);
    master_on_step = ++step; dev->master = true;
}
'''


MODULE_TESTS = r'''
static void fixture(bool resume) {
    memset(&pdev, 0, sizeof(pdev)); memset(&xdev, 0, sizeof(xdev));
    memset(&gdev, 0, sizeof(gdev)); memset(&xpdev, 0, sizeof(xpdev));
    pdev.dev.data = &xpdev; pdev.master = !resume;
    xpdev.pdev = &pdev; xpdev.xdev = &xdev; xpdev.groad_drm = &gdev;
    xdev.suspended = xdev.offline = gdev.suspended = resume;
    step = gpu_stop_step = dma_stop_step = dma_start_step = gpu_start_step = 0;
    master_on_step = master_off_step = fail_step = quiesce_step = 0;
    gpu_suspend_error = gpu_resume_error = dma_suspend_error = dma_resume_error = 0;
    poison_suspend = offline_suspend = false;
}
static void assert_failed(void) {
    assert(gdev.failed && xdev.offline && !pdev.master);
    assert(fail_step < quiesce_step && quiesce_step < master_off_step);
    cases++;
}
int main(void) {
    int (*down[])(struct device *) = {
        xdma_pm_ops.suspend, xdma_pm_ops.freeze, xdma_pm_ops.poweroff,
    };
    int (*up[])(struct device *) = {
        xdma_pm_ops.resume, xdma_pm_ops.thaw, xdma_pm_ops.restore,
    };
    for (unsigned int i = 0; i < 3; i++) {
        fixture(false); assert(down[i](&pdev.dev) == 0);
        assert(gpu_stop_step < dma_stop_step && dma_stop_step < master_off_step);
        assert(!pdev.master && xdev.suspended && gdev.suspended && !fail_step);
        fixture(true); assert(up[i](&pdev.dev) == 0);
        assert(dma_start_step < master_on_step && master_on_step < gpu_start_step);
        assert(pdev.master && !xdev.suspended && !gdev.suspended && !fail_step);
        cases += 2;
    }
    fixture(false); pdev.dev.data = NULL;
    assert(xdma_pm_suspend(&pdev.dev) == 0 && !step); cases++;
    fixture(true); pdev.dev.data = NULL;
    assert(xdma_pm_resume(&pdev.dev) == 0 && !step); cases++;

    fixture(false); gpu_suspend_error = -EBUSY;
    assert(xdma_pm_suspend(&pdev.dev) == -EBUSY);
    assert(gpu_stop_step && !dma_stop_step && !master_off_step && pdev.master); cases++;
    int rollback_errors[] = { -EBUSY, -EOPNOTSUPP };
    for (unsigned int i = 0; i < 2; i++) {
        fixture(false); dma_suspend_error = rollback_errors[i];
        assert(xdma_pm_suspend(&pdev.dev) == rollback_errors[i]);
        assert(dma_stop_step < gpu_start_step && !gdev.suspended);
        assert(pdev.master && !master_off_step && !fail_step); cases++;

        fixture(false); dma_suspend_error = rollback_errors[i]; gpu_resume_error = -ENODEV;
        assert(xdma_pm_suspend(&pdev.dev) == rollback_errors[i]);
        assert(gpu_start_step < fail_step); assert_failed();

        fixture(false); dma_suspend_error = rollback_errors[i]; poison_suspend = true;
        assert(xdma_pm_suspend(&pdev.dev) == rollback_errors[i]);
        assert(!gpu_start_step && xdev.unsafe); assert_failed();

        fixture(false); dma_suspend_error = rollback_errors[i]; offline_suspend = true;
        assert(xdma_pm_suspend(&pdev.dev) == rollback_errors[i]);
        assert(!gpu_start_step); assert_failed();
    }
    fixture(false); dma_suspend_error = -EIO;
    assert(xdma_pm_suspend(&pdev.dev) == -EIO);
    assert(!gpu_start_step); assert_failed();

    fixture(true); dma_resume_error = -EIO;
    assert(xdma_pm_resume(&pdev.dev) == -EIO);
    assert(!master_on_step && !gpu_start_step); assert_failed();
    fixture(true); gpu_resume_error = -ENODEV;
    assert(xdma_pm_resume(&pdev.dev) == -ENODEV);
    assert(dma_start_step < master_on_step && master_on_step < gpu_start_step);
    assert(gpu_start_step < fail_step); assert_failed();

    /* XDMA-only devices retain transport sleep/resume when no DRM is registered. */
    fixture(false); xpdev.groad_drm = NULL;
    assert(xdma_pm_suspend(&pdev.dev) == 0 && !pdev.master); cases++;
    fixture(true); xpdev.groad_drm = NULL;
    assert(xdma_pm_resume(&pdev.dev) == 0 && pdev.master); cases++;
    printf("PASS actual PCI PM callbacks: %d cases, all system-sleep hooks, rollback, bus mastering order and failure containment\n", cases);
    return 0;
}
'''


def main():
    source = (DMA / "groad_drm.c").read_text()
    defines = "\n".join(line for line in source.splitlines() if re.match(
        r"#define\s+(?:GROAD_CONTROL_BAR_(?:OFFSET|SIZE)|GROAD_DIAG_\w+|"
        r"GROAD_PM_TIMEOUT_MS|GROAD_REG_(?:MAGIC|STATUS|VERSION)|GROAD_RASTER_MAGIC)\b",
        line))
    helpers = "\n".join(function(source, name) for name in (
        "groad_context_status", "groad_control_read_u32", "groad_drm_has_quarantine",
        "groad_recovery_milliseconds", "groad_recovery_wait", "groad_pm_read",
        "groad_pm_write", "groad_pm_wait_ready", "groad_pm_reset_renderer",
        "groad_drm_pm_fail", "groad_drm_pm_suspend", "groad_drm_pm_resume",
    ))
    execute(defines + "\n" + STUBS + "\n" + helpers + "\n" + TESTS)
    module = (DMA / "xdma_mod.c").read_text()
    callbacks = "\n".join(function(module, name) for name in (
        "xdma_pm_suspend", "xdma_pm_resume",
    ))
    ops = re.search(r"^static const struct dev_pm_ops xdma_pm_ops = \{.*?^\};",
                    module, re.M | re.S)
    if not ops:
        raise AssertionError("Cannot extract production system PM callback registration")
    execute(MODULE_STUBS + "\n" + callbacks + "\n" + ops.group(0) + "\n" + MODULE_TESTS)


if __name__ == "__main__":
    main()
