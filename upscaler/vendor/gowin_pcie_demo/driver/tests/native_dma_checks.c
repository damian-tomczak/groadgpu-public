/* SPDX-License-Identifier: GPL-2.0 */
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include "../../include/gowin_pcie_bar_drv_uapi.h"
#include "../gowin_frame_dmabuf.h"
#include "../gowin_native_dma.h"
#include "../gowin_dma_status.h"

typedef uint32_t u32;
typedef uint64_t u64;
#define U64_MAX UINT64_MAX
#define current NULL
#define __user
#define READ_ONCE(value) (value)
#define ARRAY_SIZE(value) (sizeof(value) / sizeof((value)[0]))
#define BIT(value) (1u << (value))
#define lower_32_bits(value) ((u32)(value))
#define upper_32_bits(value) ((u32)((value) >> 32))
#define DMA_CONTEXTS 16
#define DMA_MAX_BYTES (4u * 1024u * 1024u)

struct dma_context;
struct gowin_frame_buffer {
    struct dma_context *allocation;
    u64 generation;
    u64 active_frame;
    u32 content_y, covered;
    bool active, driver_reference;
};
struct dma_context {
    void *cpu;
    u64 dma;
    size_t size;
    struct gowin_frame_buffer *frame;
};
struct gowin_data {
    struct dma_context buffers[DMA_CONTEXTS];
    u64 descriptor_address[2], generation;
    u32 descriptor_words[2], triggered;
    bool removed, quarantined, irq_fault, opened, stopped, stream_busy;
    u64 irq_count[2];
    int irq_wait[2], selected;
    void *pdev;
    int mutex;
};
struct access { bool write; u32 offset, value; };
static struct access accesses[16];
static unsigned int access_count, quarantine_count, read_barriers, write_barriers;
static bool fail_copy_from, fail_copy_to;
static u32 h2c_status, c2h_status;
static void (*write_hook)(struct gowin_data *, u32, u32);
static bool mmio_available = true;
static u64 clock_ns, clock_step_ns, lock_wait_ns, copy_wait_ns;
static bool pending_signal;
static void (*read_hook)(struct gowin_data *, u32);
static struct gowin_data *settle_device;
static void (*settle_hook)(struct gowin_data *);
static unsigned settle_calls, settle_usecs;
static u64 ktime_get_ns(void)
{
    u64 result = clock_ns;
    clock_ns += clock_step_ns;
    return result;
}
static int signal_pending(void *task) { (void)task; return pending_signal; }

static void mutex_lock(int *mutex) { assert(*mutex == 0); *mutex = 1; clock_ns += lock_wait_ns; }
static void mutex_unlock(int *mutex) { assert(*mutex == 1); *mutex = 0; }
static unsigned long copy_from_user(void *to, const void *from, size_t bytes)
{
    if (fail_copy_from)
        return bytes;
    clock_ns += copy_wait_ns;
    memcpy(to, from, bytes);
    return 0;
}
static unsigned long copy_to_user(void *to, const void *from, size_t bytes)
{
    if (fail_copy_to)
        return bytes;
    memcpy(to, from, bytes);
    return 0;
}
static u32 reg_read(struct gowin_data *d, u32 offset)
{
    assert(mmio_available && d->mutex == 1 && access_count < ARRAY_SIZE(accesses));
    assert(offset == 0x114 || offset == 0x214);
    u32 value = offset == 0x114 ? h2c_status : c2h_status;
    accesses[access_count++] = (struct access){false, offset, value};
    if (read_hook) read_hook(d, offset);
    return value;
}
static void reg_write(struct gowin_data *d, u32 offset, u32 value)
{
    assert(mmio_available && d->mutex == 1 && access_count < ARRAY_SIZE(accesses));
    accesses[access_count++] = (struct access){true, offset, value};
    if (offset == 0x20c)
        settle_device = d;
    if (write_hook)
        write_hook(d, offset, value);
}
static void dma_rmb(void) { ++read_barriers; }
static void dma_wmb(void) { ++write_barriers; }
static void udelay(unsigned int microseconds)
{
    assert(microseconds == 1 && settle_device && settle_device->mutex == 1);
    assert(access_count == 4 && write_barriers == 4 && !read_barriers);
    for (unsigned i = 0; i < 4; ++i)
        assert(accesses[i].write && accesses[i].offset == 0x200 + i * 4);
    ++settle_calls;
    settle_usecs += microseconds;
    clock_ns += (u64)microseconds * 1000;
    if (settle_hook)
        settle_hook(settle_device);
}
static int quiesce(struct gowin_data *d, bool force, const char *reason)
{
    assert(d->mutex == 1 && force && reason && d->triggered);
    ++quarantine_count;
    d->quarantined = true;
    for (unsigned i = 0; i < DMA_CONTEXTS; ++i)
        if (d->buffers[i].frame)
            d->buffers[i].frame->active = false;
    return -EIO;
}

/* Compiled directly from the production source by test_native_dma_ioctl.py. */
#include "native_dma_driver_functions.h"

_Static_assert(sizeof(struct gowin_native_dma_h2c_status_caps) == 16, "H2C discovery ABI");
_Static_assert(sizeof(struct gowin_native_dma_h2c_status_read) == 32, "H2C read ABI");
_Static_assert(offsetof(struct gowin_native_dma_h2c_status_read, remaining_ns) == 16, "aligned H2C budget");
_Static_assert(_IOC_NR(GOWIN_NATIVE_DMA_H2C_STATUS_CAPS) == 0x2c, "H2C caps number");
_Static_assert(_IOC_NR(GOWIN_NATIVE_DMA_H2C_STATUS_READ) == 0x2d, "H2C read number");
_Static_assert(sizeof(struct gowin_native_dma_caps) == 16, "fixed caps ABI");
_Static_assert(sizeof(struct gowin_native_dma_submit) == 32, "fixed submit ABI");
_Static_assert(offsetof(struct gowin_native_dma_submit, address) == 8, "aligned DMA");
_Static_assert(sizeof(struct gowin_native_dma_status) == 16, "fixed pair ABI");
_Static_assert(_IOC_SIZE(GOWIN_NATIVE_DMA_CAPS) == 16, "caps ioctl size");
_Static_assert(_IOC_SIZE(GOWIN_NATIVE_DMA_SUBMIT) == 32, "submit ioctl size");
_Static_assert(_IOC_SIZE(GOWIN_NATIVE_DMA_STATUS_PAIR) == 16, "pair ioctl size");
_Static_assert(sizeof(struct gowin_native_dma_c2h_submit_status) == 56, "C2H joint ABI");
_Static_assert(offsetof(struct gowin_native_dma_c2h_submit_status, remaining_ns) == 48, "C2H aligned budget");
_Static_assert(_IOC_NR(GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) == 0x2e, "C2H caps number");
_Static_assert(_IOC_NR(GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS) == 0x2f, "C2H joint number");
_Static_assert(_IOC_SIZE(GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS) == 56, "C2H joint ioctl size");

static struct gowin_data setup(void)
{
    struct gowin_data d = {.opened = true, .generation = 7};
    d.buffers[0] = (struct dma_context){(void *)1, UINT64_C(0x123450000), 16384, NULL};
    d.buffers[1] = (struct dma_context){(void *)1, UINT64_C(0x678900000), 16384, NULL};
    access_count = quarantine_count = read_barriers = write_barriers = 0;
    fail_copy_from = fail_copy_to = false;
    write_hook = NULL;
    mmio_available = true;
    clock_ns = clock_step_ns = lock_wait_ns = copy_wait_ns = 0;
    pending_signal = false;
    read_hook = NULL;
    settle_device = NULL;
    settle_hook = NULL;
    settle_calls = settle_usecs = 0;
    h2c_status = c2h_status = UINT32_C(0xc0000000);
    return d;
}
static struct gowin_native_dma_submit request(void)
{
    return (struct gowin_native_dma_submit){
        .version = GOWIN_NATIVE_DMA_VERSION, .channel = 0,
        .address = UINT64_C(0x123450400), .bytes = 3072, .tag = 16,
    };
}
static void rejected(struct gowin_data *d, struct gowin_native_dma_submit p)
{
    assert(native_dma_ioctl(d, GOWIN_NATIVE_DMA_SUBMIT, &p) == -EINVAL);
    assert(!access_count && !quarantine_count && !d->triggered);
    assert(!d->descriptor_address[0] && !d->descriptor_address[1]);
    assert(!d->descriptor_words[0] && !d->descriptor_words[1]);
}
static void invalid_requests(void)
{
    struct gowin_data d = setup();
    struct gowin_native_dma_submit p = request(), bad;
#define BAD(field, value) do { bad = p; bad.field = (value); rejected(&d, bad); } while (0)
    BAD(version, 0); BAD(version, 2); BAD(channel, 2);
    BAD(tag, 15); BAD(tag, 32); BAD(status, 1); BAD(flags, 2);
    BAD(bytes, 0); BAD(bytes, 31); BAD(bytes, 33); BAD(bytes, 3104); BAD(bytes, 8192);
    BAD(address, p.address + 1); BAD(address, p.address + 16);
    BAD(address, p.address + 2048); /* Host4KiB page crossing. */
    BAD(address, UINT64_C(0xffffffff00000000));
#undef BAD
    fail_copy_from = true;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == -EFAULT);
    assert(!access_count && !d.triggered);
}
static void submit_sequence(void)
{
    for (unsigned channel = 0; channel < 2; ++channel) {
        for (unsigned flush = 0; flush < 2; ++flush) {
            struct gowin_data d = setup();
            struct gowin_native_dma_submit p = request();
            p.channel = channel;
            p.flags = flush ? GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH : 0;
            assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == 0);
            assert(access_count == 4 + flush && write_barriers == 4);
            assert(read_barriers == flush && d.triggered == BIT(channel));
            assert(d.descriptor_address[channel] == p.address);
            assert(d.descriptor_words[channel] == p.bytes / 4);
            const u32 values[] = {lower_32_bits(p.address), upper_32_bits(p.address), 768, 16};
            for (unsigned i = 0; i < 4; ++i) {
                assert(accesses[i].write && accesses[i].value == values[i]);
                assert(accesses[i].offset == 0x100 + channel * 0x100 + i * 4);
            }
            assert(p.status == (flush ? UINT32_C(0xc0000000) : 0));
            if (flush)
                assert(!accesses[4].write && accesses[4].offset == 0x114 + channel * 0x100);
        }
    }
    struct gowin_data d = setup();
    struct gowin_native_dma_submit p = request();
    p.flags = GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH;
    h2c_status = 0; /* Busy remains an observation, not an ioctl failure. */
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == 0 && p.status == 0);
}
static void query_and_pairs(void)
{
    struct gowin_data d = setup();
    struct gowin_native_dma_caps caps;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_CAPS, &caps) == 0);
    assert(caps.version == 1 && caps.max_bytes == 3072 && caps.features == 3 && !caps.reserved);
    /* Independent legacy16B contract, including callers with strict old masks. */
    struct { uint32_t version,features,max_bytes,reserved; } legacy;
    _Static_assert(sizeof legacy == 16, "legacy caps layout");
    memcpy(&legacy,&caps,sizeof legacy);
    assert(legacy.version == 1 && !(legacy.features & ~UINT32_C(3)) &&
           legacy.features == 3 && legacy.max_bytes == 3072 && !legacy.reserved);
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_STREAM_CAPS, &caps) == 0);
    assert(caps.version == 1 && caps.max_bytes == GOWIN_FRAME_CONTENT_BYTES &&
           caps.features == GOWIN_NATIVE_DMA_F_STREAM_READ && !caps.reserved);
    assert(!access_count);
    struct gowin_native_dma_status status = {.version = 1};
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_STATUS_PAIR, &status) == 0);
    assert(access_count == 2 && !accesses[0].write && !accesses[1].write);
    assert(accesses[0].offset == 0x114 && accesses[1].offset == 0x214);
    assert(status.h2c_status == h2c_status && status.c2h_status == c2h_status);
    for (unsigned invalid = 0; invalid < 4; ++invalid) {
        d = setup(); status = (struct gowin_native_dma_status){.version = 1};
        if (invalid == 0) status.version = 2;
        if (invalid == 1) status.h2c_status = 1;
        if (invalid == 2) status.c2h_status = 1;
        if (invalid == 3) status.reserved = 1;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_STATUS_PAIR, &status) == -EINVAL);
        assert(!access_count);
    }
    d = setup(); h2c_status = UINT32_MAX;
    status = (struct gowin_native_dma_status){.version = 1};
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_STATUS_PAIR, &status) == -EIO);
    assert(access_count == 1 && !quarantine_count);
    d = setup(); c2h_status = UINT32_MAX;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_STATUS_PAIR, &status) == -EIO);
    assert(access_count == 2 && !quarantine_count);
}
static void submitted_failures(void)
{
    for (unsigned flush = 0; flush < 2; ++flush) {
        struct gowin_data d = setup();
        struct gowin_native_dma_submit p = request();
        p.flags = flush ? GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH : 0;
        fail_copy_to = true;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == -EFAULT);
        assert(d.quarantined && quarantine_count == 1 && access_count == 4 + flush);
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == -EIO);
        assert(access_count == 4 + flush);
    }
    struct gowin_data d = setup();
    struct gowin_native_dma_submit p = request();
    p.flags = GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH;
    h2c_status = UINT32_MAX;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == -EIO);
    assert(d.quarantined && quarantine_count == 1 && access_count == 5);
    d = setup();
    struct gowin_native_dma_caps caps;
    fail_copy_to = true;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_CAPS, &caps) == -EFAULT);
    assert(!access_count && !d.quarantined);
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_STREAM_CAPS, &caps) == -EFAULT);
    assert(!access_count && !d.quarantined);
}
static void frame_coverage(void)
{
    struct gowin_data d = setup();
    struct gowin_frame_buffer frame = {.generation = 7, .active = true, .driver_reference = true};
    d.buffers[2] = (struct dma_context){(void *)1, UINT64_C(0x444440000), GOWIN_FRAME_CONTENT_BYTES, &frame};
    struct gowin_native_dma_submit p = request();
    p.channel = 1; p.address = d.buffers[2].dma; p.bytes = 3008;
    struct gowin_native_dma_submit bad = p;
    bad.channel = 0; rejected(&d, bad);
    bad = p; bad.bytes = 3072; rejected(&d, bad);
    frame.active = false; rejected(&d, p); frame.active = true;
    frame.driver_reference = false; rejected(&d, p); frame.driver_reference = true;
    frame.generation = 6; rejected(&d, p); frame.generation = 7;
    bad = p; bad.address += 32; rejected(&d, bad);
    while (frame.covered < GOWIN_FRAME_CONTENT_BYTES) {
        p.address = d.buffers[2].dma + frame.covered;
        p.bytes = GOWIN_FRAME_CONTENT_BYTES - frame.covered;
        const u32 page_left = 4096 - (u32)(p.address & 4095);
        if (p.bytes > 3008) p.bytes = 3008;
        if (p.bytes > page_left) p.bytes = page_left;
        const u32 before = frame.covered;
        access_count = 0;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == 0);
        assert(frame.covered == before + p.bytes && access_count == 4);
    }
    access_count = 0;
    p.address = d.buffers[2].dma; p.bytes = 32;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == -EINVAL && !access_count);
    d = setup(); frame.covered = 0; frame.active = true;
    d.buffers[2] = (struct dma_context){(void *)1, p.address, GOWIN_FRAME_CONTENT_BYTES, &frame};
    fail_copy_to = true;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == -EFAULT);
    assert(frame.covered == 32 && !frame.active && d.quarantined);
}
static void invalid_sessions(void)
{
    for (unsigned state = 0; state < 5; ++state) {
        struct gowin_data d = setup();
        struct gowin_native_dma_submit p = request();
        int expected = -EIO;
        if (state == 0) { d.removed = true; expected = -ENODEV; }
        if (state == 1) d.quarantined = true;
        if (state == 2) d.irq_fault = true;
        if (state == 3) { d.opened = false; expected = -ESHUTDOWN; }
        if (state == 4) { d.stopped = true; expected = -ESHUTDOWN; }
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == expected);
        assert(!access_count && !d.triggered);
    }
}
static struct gowin_native_dma_h2c_status_read h2c_request(unsigned int count)
{
    return (struct gowin_native_dma_h2c_status_read){
        .version = 1, .read_count = count, .remaining_ns = 1000
    };
}
static struct gowin_data submitted_h2c(void)
{
    struct gowin_data d = setup();
    struct gowin_native_dma_submit p = request();
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_SUBMIT, &p) == 0);
    access_count = read_barriers = write_barriers = 0;
    return d;
}
static void second_sample_busy(struct gowin_data *d, u32 offset)
{ (void)d; assert(offset == 0x114); h2c_status = 0; }
static void remove_after_read(struct gowin_data *d, u32 offset)
{ assert(offset == 0x114); d->removed = true; }
static void revoke_after_read(struct gowin_data *d, u32 offset)
{ assert(offset == 0x114); d->buffers[0].cpu = NULL; }
static void signal_after_read(struct gowin_data *d, u32 offset)
{ (void)d; assert(offset == 0x114); pending_signal = true; }
static void readonly_h2c_bundle(void)
{
    struct gowin_data d = setup();
    struct gowin_native_dma_h2c_status_caps caps = {0};
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_H2C_STATUS_CAPS, &caps) == 0);
    assert(caps.version == 1 && caps.features == GOWIN_NATIVE_DMA_F_H2C_STATUS_BUNDLE &&
           caps.max_reads == 2 && !caps.reserved && !access_count && !d.triggered);
    for (unsigned count = 1; count <= 2; ++count) {
        d = submitted_h2c();
        struct gowin_native_dma_h2c_status_read p = h2c_request(count);
        read_hook = second_sample_busy;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_H2C_STATUS_READ, &p) == 0);
        assert(p.status[0] == UINT32_C(0xc0000000));
        assert(p.status[1] == 0 && p.remaining_ns == 1000 && access_count == count);
        assert(read_barriers == count && !write_barriers && !quarantine_count);
        for (unsigned i = 0; i < count; ++i)
            assert(!accesses[i].write && accesses[i].offset == 0x114);
    }
    for (unsigned bad = 0; bad < 9; ++bad) {
        d = setup();
        struct gowin_native_dma_h2c_status_read p = h2c_request(2);
        switch (bad) {
        case 0: p.version = 0; break;
        case 1: p.read_count = 0; break;
        case 2: p.read_count = 3; break;
        case 3: p.status[0] = 1; break;
        case 4: p.status[1] = 1; break;
        case 5: p.remaining_ns = 0; break;
        case 6: p.remaining_ns = GOWIN_NATIVE_DMA_H2C_STATUS_MAX_NS + 1; break;
        case 7: p.reserved[0] = 1; break;
        default: p.reserved[1] = 1;
        }
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_H2C_STATUS_READ, &p) == -EINVAL);
        assert(!access_count && !quarantine_count);
    }
    for (unsigned failure = 0; failure < 8; ++failure) {
        d = submitted_h2c();
        struct gowin_native_dma_h2c_status_read p = h2c_request(2);
        int expected;
        switch (failure) {
        case 0: fail_copy_from = true; expected = -EFAULT; break;
        case 1: fail_copy_to = true; expected = -EFAULT; break;
        case 2: h2c_status = UINT32_MAX; expected = -EIO; break;
        case 3: pending_signal = true; expected = -EINTR; break;
        case 4: lock_wait_ns = 1000; expected = -ETIMEDOUT; break;
        case 5: clock_step_ns = 500; expected = -ETIMEDOUT; break;
        case 6: read_hook = revoke_after_read; expected = -EINVAL; break;
        default: read_hook = signal_after_read; expected = -EINTR;
        }
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_H2C_STATUS_READ, &p) == expected);
        assert(!access_count || !accesses[0].write);
        assert(quarantine_count == (failure ? 1u : 0u));
    }
    d = submitted_h2c();
    struct gowin_native_dma_h2c_status_read p = h2c_request(2);
    read_hook = remove_after_read;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_H2C_STATUS_READ, &p) == -ENODEV);
    assert(access_count == 1 && !quarantine_count);
    d = setup(); p = h2c_request(2);
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_H2C_STATUS_READ, &p) == -EINVAL);
    assert(!access_count && !quarantine_count);
    puts("H2C read-only bundle: discovery, layout, ordering, ownership, faults, deadline and quarantine pass");
}

static struct gowin_native_dma_c2h_submit_status c2h_request(void)
{
    struct gowin_native_dma_c2h_submit_status p = {
        .submit = {
            .version = 1, .channel = 1, .address = UINT64_C(0x678900400),
            .bytes = 3072, .tag = 16
        },
        .status = {.version = 1},
        .remaining_ns = 1000000
    };
    return p;
}

static void c2h_invalid_requests(void)
{
    struct gowin_native_dma_c2h_submit_status p = c2h_request(), bad;
#define BAD_C2H(field, value) do { \
    struct gowin_data d = setup(); \
    bad = p; bad.field = (value); \
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &bad) == -EINVAL); \
    assert(!access_count && !quarantine_count && !d.triggered && !settle_calls); \
} while (0)
    BAD_C2H(submit.version, 0);
    BAD_C2H(submit.channel, 0);
    BAD_C2H(submit.channel, 2);
    BAD_C2H(submit.address, p.submit.address + 1);
    BAD_C2H(submit.address, p.submit.address + 2048);
    BAD_C2H(submit.address, UINT64_C(0xffffffffffffffe0));
    BAD_C2H(submit.bytes, 0);
    BAD_C2H(submit.bytes, 33);
    BAD_C2H(submit.bytes, 3104);
    BAD_C2H(submit.tag, 15);
    BAD_C2H(submit.tag, 32);
    BAD_C2H(submit.flags, GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH);
    BAD_C2H(submit.status, 1);
    BAD_C2H(status.version, 0);
    BAD_C2H(status.h2c_status, 1);
    BAD_C2H(status.c2h_status, 1);
    BAD_C2H(status.reserved, 1);
    BAD_C2H(remaining_ns, 0);
    BAD_C2H(remaining_ns, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_MAX_NS + 1);
#undef BAD_C2H
    struct gowin_data d = setup();
    d.triggered = BIT(0) | BIT(1);
    bad = p;
    bad.status.reserved = 1;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &bad) == -EINVAL);
    assert(!access_count && !quarantine_count && d.triggered == (BIT(0) | BIT(1)));
    d = setup();
    fail_copy_from = true;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == -EFAULT);
    assert(!access_count && !quarantine_count && !d.triggered);
    d = setup();
    clock_ns = U64_MAX - 100;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == -EINVAL);
    assert(!access_count && !quarantine_count && !d.triggered);
}

static void c2h_submit_status_sequence(void)
{
    struct gowin_data d = setup();
    struct gowin_native_dma_caps caps = {};
    d.stream_busy = true;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS, &caps) == 0);
    assert(caps.version == 1 && caps.features == GOWIN_NATIVE_DMA_F_C2H_SUBMIT_STATUS &&
           caps.max_bytes == 3072 && !caps.reserved);
    assert(!access_count && !d.triggered);
    for (unsigned busy = 0; busy < 2; ++busy) {
        d = setup();
        struct gowin_native_dma_c2h_submit_status p = c2h_request();
        if (busy)
            c2h_status = UINT32_C(0x40000000);
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == 0);
        const unsigned pairs = 1;
        assert(access_count == 4u + pairs * 2u && write_barriers == 4 && read_barriers == pairs * 2u);
        for (unsigned i = 0; i < 4; ++i) {
            assert(accesses[i].write && accesses[i].offset == 0x200 + i * 4);
        }
        assert(!accesses[4].write && accesses[4].offset == 0x114);
        assert(!accesses[5].write && accesses[5].offset == 0x214);
        for (unsigned i = 0; i < pairs; ++i) {
            assert(!accesses[4u + i * 2u].write && accesses[4u + i * 2u].offset == 0x114);
            assert(!accesses[5u + i * 2u].write && accesses[5u + i * 2u].offset == 0x214);
        }
        assert(p.status.version == 1 && p.status.h2c_status == h2c_status &&
               p.status.c2h_status == c2h_status && !p.status.reserved);
        assert(p.remaining_ns == 1000000 && !p.submit.status && !p.submit.flags);
        assert(d.triggered == BIT(1) && !quarantine_count);
        assert(settle_calls == 1 && settle_usecs == 1);
    }
}

enum c2h_failure { C2H_DEADLINE, C2H_SIGNAL, C2H_REMOVE, C2H_STOP };
static enum c2h_failure c2h_injection;

static void c2h_write_fault(struct gowin_data *d, u32 offset, u32 value)
{
    (void)value;
    if (offset == 0x208 && c2h_injection == C2H_STOP)
        d->stopped = true;
    if (offset != 0x20c)
        return;
    if (c2h_injection == C2H_DEADLINE)
        clock_ns = 1000000;
    if (c2h_injection == C2H_SIGNAL)
        pending_signal = true;
    if (c2h_injection == C2H_REMOVE)
        d->removed = true;
}

static void c2h_read_fault(struct gowin_data *d, u32 offset)
{
    (void)d;
    if (offset != 0x114)
        return;
    if (c2h_injection == C2H_DEADLINE)
        clock_ns = 1000000;
    if (c2h_injection == C2H_SIGNAL)
        pending_signal = true;
}

static void c2h_submit_status_failures(void)
{
    struct gowin_data d;
    struct gowin_native_dma_c2h_submit_status p;
    for (unsigned state = 0; state < 12; ++state) {
        d = setup();
        p = c2h_request();
        struct gowin_frame_buffer frame = {0};
        int expected = -EINVAL;
        switch (state) {
        case 0: d.buffers[1].cpu = NULL; break;
        case 1: p.submit.address = d.buffers[0].dma + 1024; break;
        case 2: d.stream_busy = true; expected = -EBUSY; break;
        case 3: d.opened = false; expected = -ESHUTDOWN; break;
        case 4: d.removed = true; expected = -ENODEV; break;
        case 5: pending_signal = true; expected = -EINTR; break;
        case 6: lock_wait_ns = p.remaining_ns; expected = -ETIMEDOUT; break;
        case 7: d.stopped = true; expected = -ESHUTDOWN; break;
        case 8: d.buffers[1].frame = &frame; break;
        case 9: d.irq_fault = true; expected = -EIO; break;
        case 10: d.quarantined = true; expected = -EIO; break;
        case 11: copy_wait_ns = p.remaining_ns; expected = -ETIMEDOUT; break;
        }
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == expected);
        assert(!access_count && !quarantine_count && !d.triggered);
        assert(!settle_calls);
    }
    for (unsigned failure = 0; failure < 2; ++failure) {
        d = setup();
        p = c2h_request();
        if (failure)
            c2h_status = UINT32_MAX;
        else
            h2c_status = UINT32_MAX;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == -EIO);
        assert(access_count == (failure ? 6u : 5u));
        assert(d.triggered == BIT(1) && d.quarantined && quarantine_count == 1);
    }
    d = setup();
    p = c2h_request();
    fail_copy_to = true;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == -EFAULT);
    assert(access_count == 6 && d.quarantined && quarantine_count == 1);
    for (unsigned fault = C2H_DEADLINE; fault <= C2H_REMOVE; ++fault) {
        d = setup();
        p = c2h_request();
        c2h_injection = fault;
        write_hook = c2h_write_fault;
        const int expected = fault == C2H_DEADLINE ? -ETIMEDOUT :
                             fault == C2H_SIGNAL ? -EINTR : -ENODEV;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == expected);
        assert(access_count == 4 && d.triggered == BIT(1));
        assert(quarantine_count == (fault == C2H_REMOVE ? 0u : 1u));
        assert(!settle_calls);
    }
    for (unsigned fault = C2H_DEADLINE; fault <= C2H_SIGNAL; ++fault) {
        d = setup();
        p = c2h_request();
        c2h_injection = fault;
        read_hook = c2h_read_fault;
        const int expected = fault == C2H_DEADLINE ? -ETIMEDOUT : -EINTR;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == expected);
        assert(access_count == 6 && d.triggered == BIT(1) && quarantine_count == 1);
    }
    /* A partial staging failure must quarantine any pre-existing submitted
     * work, while ownership/input rejection above has no new side effects. */
    d = setup();
    p = c2h_request();
    d.triggered = BIT(0);
    c2h_injection = C2H_STOP;
    write_hook = c2h_write_fault;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == -ESHUTDOWN);
    assert(access_count == 3 && d.triggered == BIT(0) && quarantine_count == 1);
}

enum c2h_settle_event {
    SETTLE_READY, SETTLE_H2C_ONES, SETTLE_C2H_ONES, SETTLE_SIGNAL,
    SETTLE_DEADLINE, SETTLE_REMOVE, SETTLE_IRQ_FAULT, SETTLE_CLOSED,
    SETTLE_STOPPED, SETTLE_QUARANTINED
};
static enum c2h_settle_event settle_event;

static void c2h_settle_fault(struct gowin_data *d)
{
    switch (settle_event) {
    case SETTLE_READY:
        h2c_status = c2h_status = GOWIN_DMA_IDLE;
        break;
    case SETTLE_H2C_ONES: h2c_status = UINT32_MAX; break;
    case SETTLE_C2H_ONES: c2h_status = UINT32_MAX; break;
    case SETTLE_SIGNAL: pending_signal = true; break;
    case SETTLE_DEADLINE: clock_ns = 1000000; break;
    case SETTLE_REMOVE: d->removed = true; break;
    case SETTLE_IRQ_FAULT: d->irq_fault = true; break;
    case SETTLE_CLOSED: d->opened = false; break;
    case SETTLE_STOPPED: d->stopped = true; break;
    case SETTLE_QUARANTINED: d->quarantined = true; break;
    }
}

static void c2h_settle_pair_fault(struct gowin_data *d, u32 offset)
{
    if (offset == 0x214)
        c2h_settle_fault(d);
}

static void c2h_status_settle(void)
{
    struct gowin_data d = setup();
    struct gowin_native_dma_c2h_submit_status p = c2h_request();
    h2c_status = c2h_status = UINT32_C(0x40000000);
    settle_event = SETTLE_READY;
    settle_hook = c2h_settle_fault;
    assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == 0);
    assert(access_count == 6 && settle_calls == 1 && settle_usecs == 1);
    assert(p.status.h2c_status == GOWIN_DMA_IDLE && p.status.c2h_status == GOWIN_DMA_IDLE);
    assert(!quarantine_count && d.triggered == BIT(1));

    /* Still-busy status is returned from the one fresh pair. Userspace keeps
     * ownership of its conservative guard, packet and deadline validation. */
    for (unsigned channel = 0; channel < 2; ++channel) {
        d = setup();
        p = c2h_request();
        h2c_status = channel ? GOWIN_DMA_IDLE : UINT32_C(0x40000000);
        c2h_status = channel ? UINT32_C(0x40000000) : GOWIN_DMA_IDLE;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == 0);
        assert(access_count == 6 && write_barriers == 4 && read_barriers == 2);
        assert(settle_calls == 1 && settle_usecs == 1);
        assert(p.status.h2c_status == h2c_status && p.status.c2h_status == c2h_status);
        assert(!quarantine_count && d.triggered == BIT(1));
    }
    for (unsigned event = SETTLE_H2C_ONES; event <= SETTLE_QUARANTINED; ++event) {
        d = setup();
        p = c2h_request();
        h2c_status = c2h_status = UINT32_C(0x40000000);
        settle_event = event;
        settle_hook = c2h_settle_fault;
        const int expected = event == SETTLE_SIGNAL ? -EINTR :
                             event == SETTLE_DEADLINE ? -ETIMEDOUT :
                             event == SETTLE_REMOVE ? -ENODEV :
                             event == SETTLE_CLOSED || event == SETTLE_STOPPED ?
                             -ESHUTDOWN : -EIO;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == expected);
        assert(settle_calls == 1 && settle_usecs == 1);
        const unsigned reads = event == SETTLE_H2C_ONES ? 1u :
                               event == SETTLE_C2H_ONES ? 2u : 0u;
        assert(access_count == 4u + reads);
        const unsigned quarantines = event == SETTLE_REMOVE || event == SETTLE_QUARANTINED ? 0u : 1u;
        assert(quarantine_count == quarantines && d.triggered == BIT(1));
        assert(!p.status.h2c_status && !p.status.c2h_status);
    }
    for (unsigned event = SETTLE_SIGNAL; event <= SETTLE_QUARANTINED; ++event) {
        d = setup();
        p = c2h_request();
        settle_event = event;
        read_hook = c2h_settle_pair_fault;
        const int expected = event == SETTLE_SIGNAL ? -EINTR :
                             event == SETTLE_DEADLINE ? -ETIMEDOUT :
                             event == SETTLE_REMOVE ? -ENODEV :
                             event == SETTLE_CLOSED || event == SETTLE_STOPPED ?
                             -ESHUTDOWN : -EIO;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == expected);
        assert(settle_calls == 1 && settle_usecs == 1 && access_count == 6);
        const unsigned quarantines = event == SETTLE_REMOVE || event == SETTLE_QUARANTINED ? 0u : 1u;
        assert(quarantine_count == quarantines && d.triggered == BIT(1));
        assert(!p.status.h2c_status && !p.status.c2h_status);
    }
    /* Even the minimum admitted budget includes settling. Expiry during the
     * delay returns without issuing either status-register read. */
    const u64 budgets[] = {1, 999, 1000, 2000};
    for (unsigned i = 0; i < ARRAY_SIZE(budgets); ++i) {
        d = setup();
        p = c2h_request();
        p.remaining_ns = budgets[i];
        const int expected = budgets[i] <= 1000 ? -ETIMEDOUT : 0;
        assert(native_dma_ioctl(&d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p) == expected);
        assert(settle_calls == 1 && settle_usecs == 1);
        assert(access_count == (expected ? 4u : 6u));
        assert(quarantine_count == (expected ? 1u : 0u));
        assert(p.remaining_ns == budgets[i]);
    }
}

int main(void)
{
    readonly_h2c_bundle();
    invalid_requests(); submit_sequence(); query_and_pairs();
    submitted_failures(); frame_coverage(); invalid_sessions();
    c2h_invalid_requests();
    c2h_submit_status_sequence();
    c2h_submit_status_failures();
    c2h_status_settle();
    puts("PASS: actual native ioctl ABI, prevalidation, MMIO order, status pairs, coverage and quarantine");
    return 0;
}
