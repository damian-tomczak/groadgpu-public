#!/usr/bin/env python3
"""Fault-inject the production xpdev_free teardown without loading a module."""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "third_party/dma_ip_drivers/XDMA/linux-kernel/xdma/xdma_mod.c"
text = SOURCE.read_text()
match = re.search(r"^static void xpdev_free\([^;]*?\)\s*\{", text, re.M)
if not match:
    raise AssertionError("Cannot extract production xpdev_free")
end = text.index("{", match.start()) + 1
depth = 1
while depth:
    depth += (text[end] == "{") - (text[end] == "}")
    end += 1
production = text[match.start():end]

stubs = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
struct list_head { int unused; };
struct pci_dev { int dev; };
struct xdma_dev { int unsafe; };
struct groad_drm_device { int quarantine; };
struct xdma_pci_dev {
    struct xdma_dev *xdev;
    struct groad_drm_device *groad_drm;
    struct pci_dev *pdev;
    struct list_head quarantine_entry;
};
static int xpdev_cnt, groad_quarantine_lock;
static struct list_head groad_quarantined_devices;
static int step, gpu_step, dma_step, unregister_step, interfaces_step, close_step;
static int record_step, free_step, pci_pins, module_pins, late_failure, xdev_live;
static struct xdma_pci_dev *expected;
#define pr_info(...) ((void)0)
#define dev_err(...) ((void)0)
#define THIS_MODULE NULL
static void groad_drm_quiesce(struct groad_drm_device *gdev) {
    assert(gdev == expected->groad_drm);
    assert(!step); gpu_step = ++step;
}
static int xdma_device_quiesce(struct xdma_dev *xdev) {
    assert(gpu_step && !unregister_step && xdev_live);
    assert(xdev == expected->xdev); dma_step = ++step;
    return xdev->unsafe ? -1 : 0;
}
static bool groad_drm_has_quarantine(struct groad_drm_device *gdev) {
    assert(gpu_step && !unregister_step);
    return gdev && gdev->quarantine;
}
static bool xdma_device_dma_unsafe(struct xdma_dev *xdev) {
    /* A query after close would inspect a freed or retained-invalid handle. */
    assert(xdev_live && !close_step && dma_step);
    return xdev->unsafe;
}
static void groad_drm_unregister(struct groad_drm_device *gdev) {
    assert(gdev == expected->groad_drm && gpu_step && !close_step);
    if (expected->xdev) assert(dma_step);
    unregister_step = ++step;
}
static void xpdev_destroy_interfaces(struct xdma_pci_dev *xpdev) {
    assert(xpdev == expected && unregister_step && !xpdev->groad_drm);
    interfaces_step = ++step;
}
static int xdma_device_close_checked(struct pci_dev *pdev, struct xdma_dev *xdev) {
    assert(pdev == expected->pdev && interfaces_step && !expected->xdev);
    close_step = ++step;
    /* NULL is the normal failed-probe cleanup, not a retained DMA device. */
    if (!xdev) return 0;
    assert(xdev_live);
    int result = xdev->unsafe || late_failure;
    xdev_live = 0;
    free(xdev); /* ASan also catches a new direct post-close dereference. */
    return result ? -1 : 0;
}
static void pci_dev_get(struct pci_dev *pdev) {
    assert(pdev == expected->pdev && close_step); pci_pins++;
}
static void __module_get(void *module) {
    (void)module; assert(close_step); module_pins++;
}
static void mutex_lock(int *lock) {
    assert(lock == &groad_quarantine_lock && !*lock); *lock = 1;
}
static void mutex_unlock(int *lock) {
    assert(lock == &groad_quarantine_lock && *lock); *lock = 0;
}
static void list_add_tail(struct list_head *entry, struct list_head *head) {
    assert(entry == &expected->quarantine_entry && head == &groad_quarantined_devices);
    assert(groad_quarantine_lock && pci_pins == 1 && module_pins == 1 && close_step);
    assert(!record_step); record_step = ++step;
}
static void kfree(void *xpdev) {
    assert(xpdev == expected && close_step && !record_step);
    free_step = ++step;
}
'''

tests = r'''
static void test_case(bool no_device, bool gpu_fault, bool dma_fault, bool late_fault) {
    struct pci_dev pdev = {0};
    struct groad_drm_device gdev = { .quarantine = gpu_fault };
    struct xdma_pci_dev xpdev = { .pdev = &pdev, .groad_drm = no_device ? NULL : &gdev };
    step = gpu_step = dma_step = unregister_step = interfaces_step = close_step = 0;
    record_step = free_step = pci_pins = module_pins = groad_quarantine_lock = 0;
    xpdev_cnt = 1; late_failure = late_fault; expected = &xpdev;
    xdev_live = !no_device;
    if (!no_device) {
        xpdev.xdev = malloc(sizeof(*xpdev.xdev));
        assert(xpdev.xdev); xpdev.xdev->unsafe = dma_fault;
    }
    xpdev_free(&xpdev);
    assert(xpdev_cnt == 0 && !xpdev.xdev && !xpdev.groad_drm && !xdev_live);
    assert(gpu_step < unregister_step && unregister_step < interfaces_step);
    assert(interfaces_step < close_step);
    if (!no_device) assert(gpu_step < dma_step && dma_step < unregister_step);
    else assert(!dma_step);
    bool quarantine = !no_device && (gpu_fault || dma_fault || late_fault);
    if (quarantine) {
        assert(record_step > close_step && !free_step && pci_pins == 1 && module_pins == 1);
    } else {
        assert(free_step > close_step && !record_step && !pci_pins && !module_pins);
    }
}
int main(void) {
    test_case(false, false, false, false); /* Clean teardown. */
    test_case(false, true, false, false);  /* Outstanding GPU DDR ownership. */
    test_case(false, false, true, false);  /* Already unsafe DMA. */
    test_case(false, false, false, true);  /* Failure discovered only by close. */
    test_case(false, true, true, true);    /* Combined faults pin exactly once. */
    test_case(true, false, false, false); /* Failed probe: NULL close is safe. */
    puts("PASS actual xpdev_free: 6 detach cases, late failure quarantine, cleanup order and post-close lifetime");
    return 0;
}
'''

with tempfile.TemporaryDirectory(prefix="groad-xdma-detach-") as directory:
    path = Path(directory)
    harness = path / "test.c"
    harness.write_text(stubs + "\n" + production + "\n" + tests)
    executable = path / "test"
    subprocess.run(["gcc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-pedantic",
                    "-O1", "-fsanitize=undefined,address", "-fno-sanitize-recover=all",
                    str(harness), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
