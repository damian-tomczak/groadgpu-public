#!/usr/bin/env python3
"""Compile the actual libxdma stop helpers against bounded fake MMIO.

This is a host fault-injection test, not a kernel or PCIe hardware test. The
implementation is extracted verbatim so timeout/poison/online decisions are
not duplicated in a Python model. Kernel MMIO, locks and device refs are mocked.
"""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DMA = ROOT / "third_party/dma_ip_drivers/XDMA/linux-kernel/xdma"
source = (DMA / "libxdma.c").read_text()
header = (DMA / "libxdma.h").read_text()


def function(text, name):
    match = re.search(r"^(?:static\s+)?(?:inline\s+)?(?:int|bool|void)\s+" +
                      re.escape(name) + r"\([^;]*?\)\s*\{", text, re.M)
    if not match:
        raise AssertionError(f"Cannot extract production helper {name}")
    opening = text.index("{", match.start())
    depth = 1
    end = opening + 1
    while depth:
        depth += (text[end] == "{") - (text[end] == "}")
        end += 1
    return text[match.start():end] + "\n"


defines = "\n".join(line for line in header.splitlines()
                    if re.match(r"#define\s+(XDMA_CTRL_\w+|XDMA_STAT_BUSY|"
                                r"XDMA_ID_[HC]2[HC]|MAGIC_ENGINE|XDEV_FLAG_\w+)\b", line))
defines += "\n" + re.search(r"^#define XDMA_STOP_TIMEOUT_US .+$", source, re.M)[0]

stubs = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
typedef uint32_t u32;
typedef unsigned long dma_addr_t;
enum { DMA_TO_DEVICE = 1, DMA_FROM_DEVICE = 2, ENGINE_SHUTDOWN_REQUEST = 1 };
struct pci_dev { int dev, offline, refs, master; };
struct engine_regs { u32 control, status, identifier; };
struct engine_sgdma_regs { u32 credits; };
struct xdma_result { u32 payload[8]; };
struct xdma_desc { u32 payload[8]; };
struct xdma_poll_wb { u32 value; };
struct xdma_dev;
struct xdma_engine {
    unsigned long magic;
    struct xdma_dev *xdev;
    struct engine_regs *regs;
    struct engine_sgdma_regs *sgdma_regs;
    int dir, shutdown, running, streaming, lock;
    char name[16];
    u32 status, desc_max;
    void *poll_mode_addr_virt;
    struct xdma_desc *desc;
    struct xdma_result *cyclic_result;
    dma_addr_t poll_mode_bus, desc_bus, cyclic_result_bus;
};
struct xdma_dev {
    int lock;
    unsigned int flags, mask_irq_user;
    struct pci_dev *pdev;
    int h2c_channel_max, c2h_channel_max;
    struct xdma_engine engine_h2c[2], engine_c2h[2];
};
static unsigned int poll_mode, enable_st_c2h_credit;
static int init_calls, irq_calls, free_calls, write_calls, read_calls, module_refs;
static struct engine_regs registers[4];
static struct engine_sgdma_regs sgregisters[4];
static int busy_reads[4];
#define pr_err(...) ((void)0)
#define pr_info(...) ((void)0)
#define dbg_tfr(...) ((void)0)
#define dbg_sg(...) ((void)0)
#define dbg_init(...) ((void)0)
#define dev_err(...) ((void)0)
#define spin_lock_irqsave(lock, flags) ((flags) = 0)
#define spin_unlock_irqrestore(lock, flags) ((void)(flags))
#define write_register(value, addr, offset) fake_write(value, addr)
static void fake_write(u32 value, void *addr) { *(u32 *)addr = value; write_calls++; }
static u32 read_register(void *addr) {
    read_calls++;
    for (int i = 0; i < 4; i++) {
        if (addr == &registers[i].status) {
            if (busy_reads[i] == -2) return ~0U;
            if (busy_reads[i] == -1) return XDMA_STAT_BUSY;
            if (busy_reads[i] > 0) { busy_reads[i]--; return XDMA_STAT_BUSY; }
        }
    }
    return *(u32 *)addr;
}
/* Fake elapsed-time steps replace sleeping; production predicates and timeout
 * handling remain in the extracted engine_wait_idle function. */
#define read_poll_timeout(op, value, condition, delay, timeout, sleep_before, arg) \
({ int result = -ETIMEDOUT; unsigned int attempt; \
   for (attempt = 0; attempt <= (timeout) / (delay); attempt++) { \
       (value) = op(arg); if (condition) { result = 0; break; } \
   } result; })
static int pci_channel_offline(struct pci_dev *pdev) { return pdev->offline; }
static void pci_dev_get(struct pci_dev *pdev) { pdev->refs++; }
static void pci_clear_master(struct pci_dev *pdev) { pdev->master = 0; }
#define THIS_MODULE NULL
static void __module_get(void *module) { (void)module; module_refs++; }
static void dma_free_coherent(void *dev, size_t n, void *ptr, dma_addr_t dma) {
    (void)dev; (void)n; (void)ptr; (void)dma; free_calls++;
}
static int debug_check_dev_hndl(const char *fn, struct pci_dev *pdev, void *h) {
    (void)fn; (void)pdev; (void)h; return 0;
}
static void engine_init_regs(struct xdma_engine *engine) { (void)engine; init_calls++; }
static void irq_setup(struct xdma_dev *xdev, struct pci_dev *pdev) {
    (void)xdev; (void)pdev; irq_calls++;
}
static void channel_interrupts_enable(struct xdma_dev *xdev, unsigned int mask) {
    (void)xdev; (void)mask; irq_calls++;
}
static void user_interrupts_enable(struct xdma_dev *xdev, unsigned int mask) {
    (void)xdev; (void)mask; irq_calls++;
}
static void read_interrupts(struct xdma_dev *xdev) { (void)xdev; irq_calls++; }
'''

helpers = "\n".join(function(header, name) for name in (
    "xdma_device_flag_check", "xdma_device_flag_test_n_set",
    "xdma_device_flag_set", "xdma_device_flag_clear"))
helpers += "\n".join(function(source, name) for name in (
    "xdma_engine_stop", "xdma_device_dma_unsafe", "xdma_mark_dma_unsafe",
    "engine_halt_begin", "engine_wait_idle", "xdma_device_quiesce",
    "engine_free_resource", "xdma_device_online"))

tests = r'''
static struct pci_dev pdev;
static struct xdma_dev xdev;
static void fixture(void) {
    memset(&pdev, 0, sizeof(pdev)); memset(&xdev, 0, sizeof(xdev));
    memset(registers, 0, sizeof(registers)); memset(sgregisters, 0, sizeof(sgregisters));
    memset(busy_reads, 0, sizeof(busy_reads));
    init_calls = irq_calls = free_calls = write_calls = read_calls = module_refs = 0;
    pdev.master = 1;
    xdev.pdev = &pdev; xdev.h2c_channel_max = xdev.c2h_channel_max = 2;
    for (int i = 0; i < 4; i++) {
        struct xdma_engine *engine = i < 2 ? &xdev.engine_h2c[i] : &xdev.engine_c2h[i-2];
        engine->magic = MAGIC_ENGINE; engine->xdev = &xdev;
        engine->regs = &registers[i]; engine->sgdma_regs = &sgregisters[i];
        engine->dir = i < 2 ? DMA_TO_DEVICE : DMA_FROM_DEVICE;
        engine->running = 1; engine->regs->control = XDMA_CTRL_RUN_STOP;
        engine->regs->identifier = (i < 2 ? XDMA_ID_H2C : XDMA_ID_C2H) << 16;
        engine->desc = (void *)0x1000; engine->poll_mode_addr_virt = (void *)0x2000;
        engine->cyclic_result = (void *)0x3000; engine->desc_max = 4;
    }
}
int main(void) {
    assert(xdma_device_quiesce(NULL) == -EINVAL);
    assert(xdma_device_dma_unsafe(NULL));
    fixture();
    busy_reads[0] = 3; busy_reads[1] = 7; busy_reads[3] = 2;
    assert(xdma_device_quiesce(&xdev) == 0);
    assert(write_calls == 4 && !xdma_device_dma_unsafe(&xdev));
    assert(xdev.flags & XDEV_FLAG_OFFLINE);
    for (int i = 0; i < 4; i++) assert(!(registers[i].control & XDMA_CTRL_RUN_STOP));
    assert(busy_reads[0] == 0 && busy_reads[1] == 0 && pdev.refs == 0);
    engine_free_resource(&xdev.engine_h2c[0]);
    assert(free_calls == 3 && !xdev.engine_h2c[0].desc);
    xdma_device_online(&pdev, &xdev);
    assert(init_calls == 4 && irq_calls == 4 && !(xdev.flags & XDEV_FLAG_OFFLINE));

    fixture(); busy_reads[0] = -1; busy_reads[3] = -1;
    assert(xdma_device_quiesce(&xdev) == -EIO);
    assert(xdma_device_dma_unsafe(&xdev) && pdev.refs == 1 && write_calls == 4);
    assert(module_refs == 1 && !pdev.master);
    assert(read_calls >= 2002); // Both failed engines receive bounded polling.
    engine_free_resource(&xdev.engine_h2c[0]);
    assert(free_calls == 0 && xdev.engine_h2c[0].desc == (void *)0x1000);
    busy_reads[0] = busy_reads[3] = 0;
    assert(xdma_device_quiesce(&xdev) == -EIO && pdev.refs == 1);
    xdma_device_online(&pdev, &xdev);
    assert(init_calls == 0 && irq_calls == 0 && (xdev.flags & XDEV_FLAG_OFFLINE));

    fixture(); busy_reads[2] = -2;
    assert(xdma_device_quiesce(&xdev) == -EIO); // All-ones reads are not idle.
    fixture(); registers[1].identifier = 0;
    assert(xdma_device_quiesce(&xdev) == -EIO); // Zero BAR reads are not proof.
    fixture(); pdev.offline = 1;
    assert(xdma_device_quiesce(&xdev) == -EIO && read_calls == 0);
    fixture(); busy_reads[0] = XDMA_STOP_TIMEOUT_US / 100;
    assert(xdma_device_quiesce(&xdev) == 0); // Idle on final allowed read.
    fixture(); busy_reads[0] = XDMA_STOP_TIMEOUT_US / 100 + 1;
    assert(xdma_device_quiesce(&xdev) == -EIO);
    puts("PASS actual XDMA stop/quiesce helpers: bounded BUSY, invalid MMIO, multi-engine failure, quarantine and sticky online rejection");
    return 0;
}
'''

with tempfile.TemporaryDirectory(prefix="groad-xdma-safety-") as directory:
    path = Path(directory)
    harness = path / "test.c"
    harness.write_text(defines + "\n" + stubs + helpers + tests)
    executable = path / "test"
    subprocess.run(["gcc", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                    "-O1", "-fsanitize=undefined", str(harness), "-o", str(executable)],
                   check=True)
    subprocess.run([str(executable)], check=True)
