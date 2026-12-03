#!/usr/bin/env python3
"""Execute production XDMA system-PM helpers with fake PCI/MMIO/IRQ services.

No module is loaded and no device is accessed. These tests cover software
ordering and failure propagation, not physical suspend, DDR retention or IRQs.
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
    depth, end = 1, opening + 1
    while depth:
        depth += (text[end] == "{") - (text[end] == "}")
        end += 1
    return text[match.start():end] + "\n"


defines = "\n".join(line for line in header.splitlines()
                    if re.match(r"#define\s+(XDMA_CTRL_\w+|XDMA_STAT_BUSY|"
                                r"XDMA_ID_[HC]2[HC]|MAGIC_ENGINE|XDEV_FLAG_\w+|"
                                r"XDMA_CHANNEL_NUM_MAX|XDMA_OFS_INT_CTRL)\b", line))
defines += "\n" + re.search(r"^#define XDMA_STOP_TIMEOUT_US .+$", source, re.M)[0]

stubs = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
typedef uint32_t u32;
typedef uint8_t u8;
enum { DMA_TO_DEVICE=1, DMA_FROM_DEVICE=2,
       ENGINE_SHUTDOWN_NONE=0, ENGINE_SHUTDOWN_REQUEST=1 };
struct pci_dev { int dev, offline, refs, master; };
struct engine_regs {
    u32 control, control_w1s, status, status_rc, identifier;
    u32 interrupt_enable_mask;
};
struct engine_sgdma_regs { u32 credits; };
struct interrupt_regs { u32 user_msi_vector[8], channel_msi_vector[8]; };
struct xdma_dev;
struct xdma_engine {
    unsigned long magic;
    struct xdma_dev *xdev;
    struct engine_regs *regs;
    struct engine_sgdma_regs *sgdma_regs;
    int dir, shutdown, running, streaming, lock, transfer_list;
    int desc_lock, desc_used, desc_idx, desc_dequeued, work, msix_irq_line;
    int non_incr_addr;
    void *xdma_perf;
    u32 status, interrupt_enable_mask_value;
    char name[16];
};
struct xdma_dev {
    int lock;
    unsigned int flags, mask_irq_user, mask_irq_h2c, mask_irq_c2h;
    struct pci_dev *pdev;
    int h2c_channel_max, c2h_channel_max, user_max, msix_enabled, msi_enabled;
    int irq_line, config_bar_idx;
    bool pm_suspended;
    void *bar[1];
    struct xdma_engine engine_h2c[XDMA_CHANNEL_NUM_MAX];
    struct xdma_engine engine_c2h[XDMA_CHANNEL_NUM_MAX];
};
static unsigned int poll_mode, enable_st_c2h_credit;
static int reads, writes, module_refs, sync_calls, cancel_calls;
static int init_calls, init_error_at, mask_readback_bad, fault_status;
static int irq_enable_calls, irq_disable_calls, routing_channel, routing_user;
static int pin_error, pin_value, intx_calls, nested_locks;
static struct pci_dev pdev;
static struct xdma_dev xdev;
static struct engine_regs regs[4];
static struct engine_sgdma_regs sgregs[4];
static union { uint64_t align; char bytes[XDMA_OFS_INT_CTRL + sizeof(struct interrupt_regs)]; } bar;
#define KERNEL_VERSION(a,b,c) (((a)<<16)|((b)<<8)|(c))
#define LINUX_VERSION_CODE KERNEL_VERSION(6,8,0)
#define PCI_INTERRUPT_PIN 0x3d
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x,y) ((x)=(y))
#define pr_err(...) ((void)0)
#define dbg_tfr(...) ((void)0)
#define dev_err(...) ((void)0)
#define spin_lock_irqsave(lock, flags) ((flags)=0)
#define spin_unlock_irqrestore(lock, flags) ((void)(flags))
#define local_irq_save(flags) ((flags)=0)
#define local_irq_restore(flags) ((void)(flags))
static void spin_lock_nested(int *lock, int subclass) {
    assert(!*lock); assert(subclass==nested_locks); *lock=1; nested_locks++;
}
static void spin_unlock(int *lock) { assert(*lock); *lock=0; nested_locks--; }
static int mutex_trylock(int *lock) { if (*lock) return 0; *lock=1; return 1; }
static void mutex_unlock(int *lock) { assert(*lock); *lock=0; }
static int list_empty(int *list) { return !*list; }
#define write_register(value, addr, offset) fake_write(value, addr)
static void fake_write(u32 value, void *addr) { *(u32 *)addr=value; writes++; }
static u32 read_register(void *addr) {
    reads++;
    for (int i=0; i<4; i++)
        if (addr==&regs[i].status && fault_status) return fault_status==1 ? XDMA_STAT_BUSY : ~0U;
    return *(u32 *)addr;
}
#define read_poll_timeout(op, value, condition, delay, timeout, sleep_before, arg) \
({ int result=-ETIMEDOUT; for (unsigned attempt=0; attempt<4; attempt++) { \
   value=op(arg); if (condition) { result=0; break; } } result; })
static int pci_channel_offline(struct pci_dev *p) { return p->offline; }
static void pci_dev_get(struct pci_dev *p) { p->refs++; }
static void pci_clear_master(struct pci_dev *p) { p->master=0; }
#define THIS_MODULE NULL
static void __module_get(void *module) { (void)module; module_refs++; }
static int debug_check_dev_hndl(const char *fn, struct pci_dev *p, void *h) {
    (void)fn; return p!=&pdev || h!=&xdev ? -EINVAL : 0;
}
static void synchronize_irq(int irq) { assert(irq>=0); assert(xdev.pm_suspended); sync_calls++; }
static int pci_irq_vector(struct pci_dev *p, int idx) { (void)p; return 100+idx; }
static void cancel_work_sync(int *work) { (void)work; assert(xdev.pm_suspended); cancel_calls++; }
static void channel_interrupts_disable(struct xdma_dev *x, u32 mask) {
    (void)x; (void)mask; irq_disable_calls++;
}
static void user_interrupts_disable(struct xdma_dev *x, u32 mask) {
    (void)x; (void)mask; irq_disable_calls++;
}
static void channel_interrupts_enable(struct xdma_dev *x, u32 mask) {
    assert(!x->pm_suspended); assert(mask==(x->mask_irq_h2c|x->mask_irq_c2h)); irq_enable_calls++;
}
static void user_interrupts_enable(struct xdma_dev *x, u32 mask) {
    assert(!x->pm_suspended); assert(mask==x->mask_irq_user); irq_enable_calls++;
}
static void read_interrupts(struct xdma_dev *x) { (void)x; }
static int engine_init_regs(struct xdma_engine *e) {
    init_calls++;
    if (init_calls==init_error_at) return -ENOMEM;
    e->interrupt_enable_mask_value=0x1234;
    e->regs->interrupt_enable_mask=mask_readback_bad ? 0 : 0x1234;
    return 0;
}
static void prog_irq_msix_channel(struct xdma_dev *x, bool clear) {
    (void)x; assert(!clear); routing_channel++;
}
static void prog_irq_msix_user(struct xdma_dev *x, bool clear) {
    (void)x; assert(!clear); routing_user++;
}
static int pci_read_config_byte(struct pci_dev *p, int reg, u8 *pin) {
    (void)p; assert(reg==PCI_INTERRUPT_PIN); *pin=pin_value; return pin_error;
}
static void pci_keep_intx_enabled(struct pci_dev *p) { (void)p; intx_calls++; }
'''

helpers = "\n".join(function(header, name) for name in (
    "xdma_device_flag_check", "xdma_device_flag_test_n_set",
    "xdma_device_flag_set", "xdma_device_flag_clear"))
helpers += "\n".join(function(source, name) for name in (
    "xdma_engine_stop", "xdma_device_dma_unsafe", "xdma_mark_dma_unsafe",
    "engine_halt_begin", "engine_wait_idle", "xdma_device_quiesce",
    "xdma_pm_engines", "xdma_pm_sync_irqs", "xdma_device_suspend",
    "xdma_pm_restore_irq_routing", "xdma_device_resume"))

tests = r'''
static void fixture(void) {
    memset(&pdev,0,sizeof(pdev)); memset(&xdev,0,sizeof(xdev));
    memset(regs,0,sizeof(regs)); memset(sgregs,0,sizeof(sgregs)); memset(&bar,0,sizeof(bar));
    poll_mode=enable_st_c2h_credit=0;
    reads=writes=module_refs=sync_calls=cancel_calls=0;
    init_calls=init_error_at=mask_readback_bad=fault_status=0;
    irq_enable_calls=irq_disable_calls=routing_channel=routing_user=0;
    pin_error=intx_calls=nested_locks=0; pin_value=1;
    pdev.master=1; xdev.pdev=&pdev; xdev.bar[0]=bar.bytes;
    xdev.h2c_channel_max=xdev.c2h_channel_max=2; xdev.user_max=2;
    xdev.msix_enabled=1; xdev.irq_line=50;
    xdev.mask_irq_h2c=3; xdev.mask_irq_c2h=12; xdev.mask_irq_user=3;
    for (int i=0; i<4; i++) {
        struct xdma_engine *e=i<2 ? &xdev.engine_h2c[i] : &xdev.engine_c2h[i-2];
        e->xdev=&xdev; e->magic=MAGIC_ENGINE; e->regs=&regs[i]; e->sgdma_regs=&sgregs[i];
        e->dir=i<2 ? DMA_TO_DEVICE : DMA_FROM_DEVICE;
        e->msix_irq_line=100+i; e->desc_idx=17; e->desc_dequeued=23; e->status=99;
        regs[i].identifier=(i<2 ? XDMA_ID_H2C : XDMA_ID_C2H)<<16;
    }
}
static void locks_released(void) {
    assert(!nested_locks);
    for (int i=0; i<2; i++) {
        assert(!xdev.engine_h2c[i].lock && !xdev.engine_c2h[i].lock);
        assert(!xdev.engine_h2c[i].desc_lock && !xdev.engine_c2h[i].desc_lock);
    }
}
int main(void) {
    /* Multiple PM cycles retain IRQ registrations and reset software state. */
    fixture(); xdev.engine_h2c[0].non_incr_addr=1;
    for (int cycle=0; cycle<3; cycle++) {
        assert(xdma_device_suspend(&pdev,&xdev)==0);
        assert(xdev.pm_suspended && (xdev.flags&XDEV_FLAG_OFFLINE));
        assert(!irq_enable_calls || cycle);
        assert(sync_calls==6*(cycle+1)); assert(cancel_calls==4*(cycle+1));
        locks_released();
        assert(xdma_device_resume(&pdev,&xdev)==0);
        assert(!xdev.pm_suspended && !xdev.flags);
        assert(xdev.engine_h2c[0].shutdown==ENGINE_SHUTDOWN_NONE);
        assert(!xdev.engine_h2c[0].running && !xdev.engine_h2c[0].desc_dequeued);
        assert(!xdev.engine_h2c[0].desc_idx && !xdev.engine_h2c[0].status);
        assert(regs[0].control_w1s==XDMA_CTRL_NON_INCR_ADDR);
        assert(routing_channel==cycle+1 && routing_user==cycle+1);
    }
    assert(init_calls==12 && irq_enable_calls==6);
    assert(xdma_device_resume(&pdev,&xdev)==-EIO);

    /* Refusal must not leave an online channel paused, even async/perf paths. */
    for (int kind=0; kind<4; kind++) {
        fixture();
        if (kind==0) xdev.engine_c2h[1].transfer_list=1;
        if (kind==1) xdev.engine_c2h[1].desc_used=1;
        if (kind==2) xdev.engine_c2h[1].running=1;
        if (kind==3) xdev.engine_c2h[1].xdma_perf=&xdev;
        assert(xdma_device_suspend(&pdev,&xdev)==-EBUSY);
        assert(!xdev.flags && !xdev.pm_suspended && !writes && !irq_disable_calls);
        locks_released();
    }
    fixture(); xdev.engine_c2h[0].desc_lock=1;
    assert(xdma_device_suspend(&pdev,&xdev)==-EBUSY);
    assert(!xdev.flags && !writes); xdev.engine_c2h[0].desc_lock=0; locks_released();
    fixture(); poll_mode=1;
    assert(xdma_device_suspend(&pdev,&xdev)==-EOPNOTSUPP);
    assert(!xdev.flags && !reads && !writes); locks_released();
    fixture(); xdev.flags=XDEV_FLAG_OFFLINE;
    assert(xdma_device_suspend(&pdev,&xdev)==-EIO && !reads && !writes);
    fixture(); xdev.flags=XDEV_FLAG_DMA_UNSAFE|XDEV_FLAG_OFFLINE;
    assert(xdma_device_suspend(&pdev,&xdev)==-EIO && !reads && !writes);
    assert(xdma_device_resume(&pdev,&xdev)==-EIO && !reads && !writes);
    fixture(); pdev.offline=1;
    assert(xdma_device_suspend(&pdev,&xdev)==-EIO && !reads && !writes);
    fixture(); assert(xdma_device_suspend(&pdev,NULL)==-EINVAL);

    /* Idle proof failures preserve quarantine and do not unmask callbacks. */
    for (int fault=1; fault<=2; fault++) {
        fixture(); fault_status=fault;
        assert(xdma_device_suspend(&pdev,&xdev)==-EIO);
        assert((xdev.flags&(XDEV_FLAG_DMA_UNSAFE|XDEV_FLAG_OFFLINE))==3);
        assert(module_refs==1 && pdev.refs==1 && !pdev.master);
        assert(!xdev.pm_suspended && !irq_enable_calls); locks_released();
    }
    for (int fault=1; fault<=2; fault++) {
        fixture(); assert(xdma_device_suspend(&pdev,&xdev)==0); fault_status=fault;
        assert(xdma_device_resume(&pdev,&xdev)==-ETIMEDOUT);
        assert(xdev.pm_suspended && (xdev.flags&XDEV_FLAG_DMA_UNSAFE));
        assert(!irq_enable_calls && !init_calls);
    }
    fixture(); assert(xdma_device_suspend(&pdev,&xdev)==0); regs[0].identifier=0;
    assert(xdma_device_resume(&pdev,&xdev)==-ETIMEDOUT);
    assert(xdev.pm_suspended && (xdev.flags&XDEV_FLAG_DMA_UNSAFE));
    fixture(); assert(xdma_device_suspend(&pdev,&xdev)==0); init_error_at=2;
    assert(xdma_device_resume(&pdev,&xdev)==-ENOMEM);
    assert(xdev.pm_suspended && (xdev.flags&XDEV_FLAG_OFFLINE)); assert(!irq_enable_calls);
    fixture(); assert(xdma_device_suspend(&pdev,&xdev)==0); mask_readback_bad=1;
    assert(xdma_device_resume(&pdev,&xdev)==-EIO);
    assert(xdev.pm_suspended && (xdev.flags&XDEV_FLAG_OFFLINE)); assert(!irq_enable_calls);

    /* MSI and all four legacy pins rebuild hardware routing, no request_irq. */
    for (int mode=0; mode<=4; mode++) {
        fixture(); xdev.msix_enabled=0; xdev.msi_enabled=mode==0;
        pin_value=mode;
        memset(&bar,0xa5,sizeof(bar));
        assert(xdma_device_suspend(&pdev,&xdev)==0); assert(sync_calls==1);
        assert(xdma_device_resume(&pdev,&xdev)==0);
        struct interrupt_regs *irq=(void *)(bar.bytes+XDMA_OFS_INT_CTRL);
        u32 expected=mode ? (mode-1)*0x01010101U : 0;
        for (int i=0; i<4; i++) assert(irq->user_msi_vector[i]==expected);
        for (int i=0; i<2; i++) assert(irq->channel_msi_vector[i]==expected);
        assert(!routing_channel && !routing_user && intx_calls==1);
    }
    for (int fail=0; fail<3; fail++) {
        fixture(); xdev.msix_enabled=0;
        assert(xdma_device_suspend(&pdev,&xdev)==0);
        if (fail==0) pin_error=1;
        if (fail==1) pin_value=0;
        if (fail==2) pin_value=5;
        assert(xdma_device_resume(&pdev,&xdev)==-EIO);
        assert(xdev.pm_suspended && (xdev.flags&XDEV_FLAG_OFFLINE)); assert(!irq_enable_calls);
    }
    puts("PASS: XDMA PM cycles, admission/locks, DMA quarantine, restore errors and IRQ routing");
    return 0;
}
'''

# Ensure source-level IRQ access guards exist outside the extracted PM unit.
for name, owner in (("xdma_isr", "xdev"), ("xdma_channel_irq", "xdev"),
                    ("xdma_user_irq", "user_irq->xdev")):
    match = re.search(r"static irqreturn_t " + name + r"\([^;]*?\)\s*\{", source)
    assert match, name
    end = source.index("\n}\n", match.end())
    body = source[match.start():end]
    assert f"READ_ONCE({owner}->pm_suspended)" in body, name
    if "irq_regs =" in body:
        assert body.index("pm_suspended") < body.index("irq_regs ="), name
assert "request_irq" not in function(source, "xdma_device_resume")
assert "irq_setup" not in function(source, "xdma_device_resume")

with tempfile.TemporaryDirectory(prefix="groad-xdma-pm-") as tmp:
    path = Path(tmp) / "xdma_pm_test.c"
    path.write_text(defines + stubs + helpers + tests)
    exe = Path(tmp) / "xdma_pm_test"
    subprocess.run(["cc", "-std=gnu11", "-Wall", "-Wextra", "-Werror", "-O1",
                    str(path), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
