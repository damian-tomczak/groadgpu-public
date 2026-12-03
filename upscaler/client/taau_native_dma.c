/* SPDX-License-Identifier: GPL-2.0 */
#define _POSIX_C_SOURCE 200809L
#include "taau_native_dma_test.h"
#include "../vendor/gowin_pcie_demo/include/gowin_pcie_bar_drv_uapi.h"
#include "../vendor/gowin_pcie_demo/include/gowin_frame_dmabuf_uapi.h"
#include "../vendor/gowin_pcie_demo/include/gowin_native_dma_uapi.h"
#include "../vendor/gowin_pcie_demo/driver/gowin_stream_read.h"
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
#include "taau_profile_support.h"
#endif
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#if defined(__x86_64__) && defined(__SSE2__) && (defined(__GNUC__) || defined(__clang__))
#include <emmintrin.h>
#define HAVE_MAPPED_VECTOR_READS 1
#endif

#define ALLOCATION 16384u
#define OFFSET 1024u
#define IDLE UINT32_C(0xc0000000)
#define H2C_IDLE_FLUSH_PACING_NS INT64_C(1000)
#define H2C_IDLE_FLUSH_CLOCK_READS 4096u
_Static_assert(OFFSET + TAAU_NATIVE_DMA_MAX_BYTES <= ALLOCATION,
               "native packet must fit inside the guarded allocation");
_Static_assert(sizeof(void *) == 8, "vendor ioctl backend requires native 64-bit userspace");
_Static_assert(sizeof(struct gowin_iotcl_param) == 32, "vendor native ioctl layout changed");

#if defined(__GNUC__) || defined(__clang__)
/* These mappings are coherent DMA RAM, not BAR registers. Keep volatile reads
 * while allowing an aligned RAM word to alias the byte-oriented test/storage
 * buffers. memcpy is used only for ordinary CPU memory, never to discard
 * volatile on a mapping. Other compilers/misaligned maps retain byte reads. */
typedef uint64_t mapped_word __attribute__((__may_alias__));
#define HAVE_MAPPED_WORD_READS 1
_Static_assert(ALLOCATION % sizeof(mapped_word) == 0 &&
               OFFSET % sizeof(mapped_word) == 0, "DMA guard word alignment");
#endif

struct taau_native_dma {
    struct taau_native_dma_io io;
    int fd, fault;
    unsigned timeout_ms, tag;
    uint32_t native_features, native_max_bytes;
    struct taau_native_dma_profile profile;
    bool profiling;
    bool h2c_status_bundle;
    bool c2h_submit_status;
    bool allocated[2], submitted, aborted;
    unsigned char *mapping[2];
    uint64_t dma[2];
    unsigned char source[ALLOCATION];
    unsigned char packet[TAAU_NATIVE_DMA_MAX_BYTES];
    bool diagnostics, active, completed, rx_observed, source_observed;
    bool status_observed[2];
    bool doorbell_attempted[2], doorbell_ioctl_completed[2];
    uint32_t status[2], command_opcode;
    uint64_t operation, command_nonce, command_sequence;
    size_t frame_offset;
    unsigned command_poll, operation_tag;
    unsigned diagnostic_records, diagnostic_suppressed;
    size_t operation_bytes, source_bytes;
    int packet_accept;
    const char *stage, *kind;
    enum taau_native_reply_observation reply_observation;
    struct taau_native_frame frames[GOWIN_FRAME_SLOTS];
    bool frame_exported[GOWIN_FRAME_SLOTS], frame_active;
    unsigned frame_slot;
    uint64_t frame_id;
};
static const char *reply_name(enum taau_native_reply_observation observation)
{
    switch (observation) {
    case TAAU_NATIVE_REPLY_ECHO_WAIT: return "exact-current-request-echo-wait";
    case TAAU_NATIVE_REPLY_UNMATCHED: return "CRC-valid-unmatched-command";
    case TAAU_NATIVE_REPLY_BUSY: return "matching-busy-header";
    case TAAU_NATIVE_REPLY_DONE: return "matching-done-header";
    case TAAU_NATIVE_REPLY_ERROR: return "matching-error-header";
    default: return "not-observed";
    }
}
static const char *failure_kind(const struct taau_native_dma *d, int error)
{
    if (d->active) {
        if (error != ETIMEDOUT) return "native-transfer-error";
        const bool idle = d->status_observed[0] && d->status_observed[1] &&
            (d->status[0] & IDLE) == IDLE && (d->status[1] & IDLE) == IDLE;
        if (!idle) return "native-channel-idle-not-established-timeout";
        if (d->packet_accept == 1)
            return "native-deadline-expired-despite-idle-and-valid-packet";
        return d->kind && !strcmp(d->kind, "echo") ?
            "native-echo-idle-bytes-mismatch-timeout" :
            "native-reply-idle-packet-not-accepted-timeout";
    }
    if (!d->completed) return "setup-or-external-abort";
    if (error == ETIMEDOUT) {
        if (d->reply_observation == TAAU_NATIVE_REPLY_ECHO_WAIT ||
            d->reply_observation == TAAU_NATIVE_REPLY_UNMATCHED ||
            d->reply_observation == TAAU_NATIVE_REPLY_BUSY)
            return "protocol-no-matching-DONE-before-deadline";
        return "protocol-deadline-after-completed-native-DMA";
    }
    return d->reply_observation == TAAU_NATIVE_REPLY_ERROR ?
        "protocol-matching-error-response" : "protocol-response-rejected";
}
static void hex_bytes(char *out, const unsigned char *in, size_t bytes)
{
    static const char digits[] = "0123456789abcdef";
    for (size_t i = 0; i < bytes; ++i) {
        out[i * 2u] = digits[in[i] >> 4];
        out[i * 2u + 1u] = digits[in[i] & 15u];
    }
    out[bytes * 2u] = 0;
}
static void diagnostic(struct taau_native_dma *d, const char *event, int error,
                        bool snapshots)
{
    if (!d->diagnostics) return;
    /* Keep diagnostics from turning a bounded WAIT loop into a large log.
     * Failure is never suppressed; its caches always describe the final
     * normal operation, including operations beyond this information limit. */
    if (!error && d->diagnostic_records >= 64u) {
        if (d->diagnostic_suppressed < UINT_MAX) ++d->diagnostic_suppressed;
        return;
    }
    if (d->diagnostic_records < UINT_MAX) ++d->diagnostic_records;
    const int saved = errno;
    char tx[TAAU_NATIVE_DMA_MAX_BYTES * 2u + 1u];
    char rx[TAAU_NATIVE_DMA_MAX_BYTES * 2u + 1u];
    const size_t bytes = d->operation_bytes;
    const bool tx_present = snapshots && d->source_observed && bytes;
    const bool rx_present = snapshots && d->rx_observed && bytes;
    if (tx_present) hex_bytes(tx, d->source + OFFSET, d->source_bytes);
    if (rx_present) hex_bytes(rx, d->packet, bytes);
    flockfile(stderr);
    fprintf(stderr,
        "TAAU_NATIVE_DIAGNOSTIC {\"schema\":\"groad-native-operation-v1\","
        "\"event\":\"%s\",\"operation\":%" PRIu64 ",\"kind\":\"%s\","
        "\"informational_record_limit\":64,\"informational_records_suppressed\":%u,"
        "\"stage\":\"%s\",\"errno\":%d,\"failure_kind\":\"%s\","
        "\"opcode\":%" PRIu32 ",\"nonce\":\"0x%016" PRIx64 "\","
        "\"sequence\":\"0x%016" PRIx64 "\",\"poll_index\":%u,"
        "\"tag\":%u,\"bytes\":%zu,\"addresses_valid\":%s,"
        "\"source_dma_allocation\":\"0x%016" PRIx64 "\","
        "\"destination_dma_allocation\":\"0x%016" PRIx64 "\","
        "\"h2c_descriptor_address\":\"0x%016" PRIx64 "\","
        "\"c2h_descriptor_address\":\"0x%016" PRIx64 "\","
        "\"h2c_status_observed\":%s,\"h2c_status\":\"0x%08" PRIx32 "\","
        "\"h2c_status_valid\":%s,"
        "\"c2h_status_observed\":%s,\"c2h_status\":\"0x%08" PRIx32 "\","
        "\"c2h_status_valid\":%s,"
        "\"h2c_doorbell_attempted\":%s,\"h2c_doorbell_ioctl_completed\":%s,"
        "\"c2h_doorbell_attempted\":%s,\"c2h_doorbell_ioctl_completed\":%s,"
        "\"packet_accept\":%d,\"native_transfer_completed\":%s,"
        "\"protocol_observation\":\"%s\","
        "\"snapshot_scope\":\"CPU request copy and last normal-poll RX copy; neither is guaranteed coherent or proof of DMA completion\","
        "\"tx_snapshot_bytes\":%zu,\"rx_snapshot_bytes\":%zu,\"tx_hex\":",
        event, d->operation, d->kind ? d->kind : "setup", d->diagnostic_suppressed,
        d->stage ? d->stage : "setup", error, error ? failure_kind(d, error) : "none",
        d->command_opcode, d->command_nonce, d->command_sequence, d->command_poll,
        d->operation_tag, bytes, d->mapping[0] && d->mapping[1] ? "true" : "false",
        d->dma[0], d->kind && !strcmp(d->kind,"frame-pixels") ?
            d->frames[d->frame_slot].dma_address : d->dma[1], d->dma[0] + OFFSET,
        d->kind && !strcmp(d->kind,"frame-pixels") ?
            d->frames[d->frame_slot].dma_address + d->frame_offset : d->dma[1] + OFFSET,
        d->status_observed[0] ? "true" : "false", d->status[0],
        d->status_observed[0] && d->status[0] != UINT32_MAX ? "true" : "false",
        d->status_observed[1] ? "true" : "false", d->status[1],
        d->status_observed[1] && d->status[1] != UINT32_MAX ? "true" : "false",
        d->doorbell_attempted[0] ? "true" : "false",
        d->doorbell_ioctl_completed[0] ? "true" : "false",
        d->doorbell_attempted[1] ? "true" : "false",
        d->doorbell_ioctl_completed[1] ? "true" : "false",
        d->packet_accept, d->completed ? "true" : "false", reply_name(d->reply_observation),
        tx_present ? d->source_bytes : 0, rx_present ? bytes : 0);
    if (tx_present) fprintf(stderr, "\"%s\"", tx); else fputs("null", stderr);
    fputs(",\"rx_hex\":", stderr);
    if (rx_present) fprintf(stderr, "\"%s\"", rx); else fputs("null", stderr);
    fputs("}\n", stderr);
    funlockfile(stderr);
    errno = saved;
}
void taau_native_dma_diagnostic_command(struct taau_native_dma *d, uint32_t opcode,
                                       uint64_t nonce, uint64_t sequence)
{
    if (!d) return;
    d->command_opcode = opcode; d->command_nonce = nonce;
    d->command_sequence = sequence; d->command_poll = 0;
    d->reply_observation = TAAU_NATIVE_REPLY_UNKNOWN;
    d->active = d->completed = d->rx_observed = d->source_observed = false;
    d->status_observed[0] = d->status_observed[1] = false;
    d->doorbell_attempted[0] = d->doorbell_attempted[1] = false;
    d->doorbell_ioctl_completed[0] = d->doorbell_ioctl_completed[1] = false;
    d->operation_bytes = 0; d->packet_accept = -2;
    d->stage = "mailbox-command-start"; d->kind = NULL;
}
void taau_native_dma_diagnostic_reply(struct taau_native_dma *d,
                                     enum taau_native_reply_observation observation)
{
    if (!d) return;
    d->reply_observation = observation;
    diagnostic(d, "protocol-observation", 0, false);
}
static int system_open(void *p, const char *s, int f) { (void)p; return open(s, f); }
static int system_close(void *p, int f) { (void)p; return close(f); }
static int system_stat(void *p, int f, struct stat *s) { (void)p; return fstat(f, s); }
static int system_ioctl(void *p, int f, unsigned long c, void *a)
{ (void)p; return ioctl(f, c, a); }
static void *system_map(void *p, size_t n, int f)
{ (void)p; return mmap(NULL, n, PROT_READ | PROT_WRITE, MAP_SHARED, f, 0); }
static int system_unmap(void *p, void *v, size_t n) { (void)p; return munmap(v, n); }
static int64_t system_now(void *p)
{
    struct timespec t; (void)p;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) return -1;
    return (int64_t)t.tv_sec * INT64_C(1000000000) + t.tv_nsec;
}
static int system_pause(void *p)
{ struct timespec t = {0, 20000}; (void)p; return nanosleep(&t, NULL); }
static void profile_count(struct taau_native_dma *d, uint64_t *count)
{
    if (*count == UINT64_MAX) d->profile.overflow = 1;
    else ++*count;
}
static int call(struct taau_native_dma *d, unsigned long code, void *arg)
{
    if (d->profiling) {
        profile_count(d, &d->profile.ioctls);
        if (code == GOWIN_NATIVE_DMA_SUBMIT || code == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS)
            profile_count(d, &d->profile.descriptor_submits);
        if (code == GOWIN_NATIVE_DMA_STATUS_PAIR) profile_count(d, &d->profile.status_pairs);
        if (code == GOWIN_BAR_READ_DWORD) profile_count(d, &d->profile.bar_reads);
        if (code == GOWIN_BAR_WRITE_DWORD) profile_count(d, &d->profile.bar_writes);
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
        if (code == GOWIN_NATIVE_DMA_STREAM_READ) profile_count(d, &d->profile.stream_reads);
#endif
    }
    return d->io.ioctl(d->io.opaque, d->fd, code, arg);
}
void taau_native_dma_profile_begin(struct taau_native_dma *d)
{
    memset(&d->profile, 0, sizeof d->profile);
    d->profiling = true;
}
void taau_native_dma_profile_end(struct taau_native_dma *d, struct taau_native_dma_profile *out)
{
    d->profiling = false;
    *out = d->profile;
}
static int failed(struct taau_native_dma *d, int error)
{
    if (!d->fault) {
        d->fault = error ? error : EIO;
        /* No fresh MMIO or mapping reads here. ABORT may invalidate transport
         * state; preserve only copies already obtained by normal execution. */
        diagnostic(d, "first-failure-before-abort", d->fault, true);
    }
    if (d->submitted && !d->aborted) {
        d->aborted = true;
        (void)call(d, GOWIN_ABORT, NULL);
    }
    errno = d->fault;
    return -1;
}
static int read_reg(struct taau_native_dma *d, uint32_t off, uint32_t *value)
{
    struct gowin_iotcl_param p = {0};
    p.bar_idx = 0; p.bar_type = 2; p.bar_offset = off;
    const int channel = off == 0x114 ? 0 : off == 0x214 ? 1 : -1;
    if (channel >= 0) d->status_observed[channel] = false;
    if (call(d, GOWIN_BAR_READ_DWORD, &p)) return failed(d, errno);
    if (channel >= 0) {
        d->status[channel] = p.bar_dword; d->status_observed[channel] = true;
    }
    if (p.bar_dword == UINT32_MAX) return failed(d, EIO);
    *value = p.bar_dword;
    return 0;
}
static int read_status_pair(struct taau_native_dma *d, uint32_t *h2c, uint32_t *c2h)
{
    if (!(d->native_features & GOWIN_NATIVE_DMA_F_STATUS_PAIR)) {
        if (read_reg(d, 0x114, h2c) || read_reg(d, 0x214, c2h)) return -1;
        return 0;
    }
    struct gowin_native_dma_status p = {.version = GOWIN_NATIVE_DMA_VERSION};
    d->status_observed[0] = d->status_observed[1] = false;
    if (call(d, GOWIN_NATIVE_DMA_STATUS_PAIR, &p)) return failed(d, errno);
    if (p.version != GOWIN_NATIVE_DMA_VERSION || p.reserved)
        return failed(d, EPROTO);
    if (p.h2c_status == UINT32_MAX || p.c2h_status == UINT32_MAX)
        return failed(d, EIO);
    *h2c = d->status[0] = p.h2c_status;
    *c2h = d->status[1] = p.c2h_status;
    d->status_observed[0] = d->status_observed[1] = true;
    return 0;
}
static int write_reg(struct taau_native_dma *d, uint32_t off, uint32_t value)
{
    struct gowin_iotcl_param p = {0};
    p.bar_idx = 0; p.bar_type = 2; p.bar_offset = off; p.bar_dword = value;
    /* Doorbell may be posted even when the syscall ultimately fails. */
    const int channel = off == 0x10c ? 0 : off == 0x20c ? 1 : -1;
    if (channel >= 0) {
        d->submitted = true; d->doorbell_attempted[channel] = true;
    }
    if (call(d, GOWIN_BAR_WRITE_DWORD, &p)) return failed(d, errno);
    if (channel >= 0) d->doorbell_ioctl_completed[channel] = true;
    return 0;
}
static int config(struct taau_native_dma *d, uint32_t off, uint32_t *value)
{
    struct gowin_iotcl_param p = {0}; p.cfg_type = 2; p.cfg_where = off;
    if (call(d, GOWIN_CONFIG_READ_DWORD, &p)) return failed(d, errno);
    if (p.cfg_dword == UINT32_MAX) return failed(d, EIO);
    *value = p.cfg_dword; return 0;
}
static int allocate(struct taau_native_dma *d, unsigned i)
{
    struct gowin_iotcl_param p = {0};
    p.dma_idx = (int32_t)i; p.dma_size = ALLOCATION;
    d->allocated[i] = true;
    if (call(d, GOWIN_REQUEST_DMA_MEM, &p)) return failed(d, errno);
    d->dma[i] = p.dma_handle;
    if (p.dma_addr || (d->dma[i] & (ALLOCATION - 1u)) ||
        d->dma[i] > UINT64_MAX - ALLOCATION) return failed(d, EPROTO);
    memset(&p, 0, sizeof p); p.index = (int32_t)i; p.dma_select = 1;
    if (call(d, GOWIN_SWITCH_BAR_OR_MEM, &p)) return failed(d, errno);
    void *m = d->io.mmap(d->io.opaque, ALLOCATION, d->fd);
    if (m == MAP_FAILED) return failed(d, errno);
    d->mapping[i] = m;
    return 0;
}
int taau_native_dma_open_with_io(struct taau_native_dma **out, const char *path,
                                unsigned timeout_ms, const struct taau_native_dma_io *io)
{
    struct stat st;
    if (out) *out = NULL;
    if (!out || !path || path[0] != '/' || !timeout_ms || timeout_ms > 10000u ||
        !io || !io->open || !io->close || !io->fstat || !io->ioctl || !io->mmap ||
        !io->munmap || !io->now_ns || !io->pause) { errno = EINVAL; return -1; }
    struct taau_native_dma *d = calloc(1, sizeof *d);
    if (!d) return -1;
    d->io = *io; d->fd = -1; d->timeout_ms = timeout_ms; d->tag = 16;
    const char *trace = getenv("GROAD_TANG_NATIVE_DIAGNOSTICS");
    d->diagnostics = trace && !strcmp(trace, "1");
    d->stage = "device-open"; d->packet_accept = -2;
    diagnostic(d, "setup-start", 0, false);
    d->fd = io->open(io->opaque, path, O_RDWR | O_CLOEXEC);
    if (d->fd < 0) goto error;
    if (io->fstat(io->opaque, d->fd, &st)) goto error;
    if (!S_ISCHR(st.st_mode)) { errno = ENODEV; goto error; }
    /* Old native drivers copy32B before rejecting an unknown ioctl. Keep the
     * capability probe that large and only fall back on explicit ENOTTY.
     * Neither this query nor its rejection submits any device work. */
    union {
        struct gowin_native_dma_caps caps;
        struct gowin_native_dma_h2c_status_caps h2c_caps;
        unsigned char legacy_argument[sizeof(struct gowin_iotcl_param)];
    } query = {0};
    if (call(d, GOWIN_NATIVE_DMA_CAPS, &query)) {
        if (errno != ENOTTY) goto error;
    } else {
        const struct gowin_native_dma_caps *caps = &query.caps;
        if (caps->version != GOWIN_NATIVE_DMA_VERSION || caps->reserved ||
            caps->max_bytes < 32u || caps->max_bytes > GOWIN_NATIVE_DMA_MAX_BYTES ||
            (caps->max_bytes & 31u)) { errno = EPROTO; goto error; }
        d->native_features = caps->features &
            (GOWIN_NATIVE_DMA_F_SUBMIT | GOWIN_NATIVE_DMA_F_STATUS_PAIR);
        d->native_max_bytes = caps->max_bytes;
    }
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
    /* Explicit stream builds discover the extension separately. Legacy
     * builds retain their exact capability query and device-call sequence. */
    memset(&query,0,sizeof query);
    if (call(d,GOWIN_NATIVE_DMA_STREAM_CAPS,&query)) {
        if (errno!=ENOTTY) goto error;
    } else {
        const struct gowin_native_dma_caps *caps=&query.caps;
        if (caps->version!=GOWIN_NATIVE_DMA_VERSION || caps->reserved ||
            caps->max_bytes!=GOWIN_FRAME_CONTENT_BYTES ||
            !(caps->features&GOWIN_NATIVE_DMA_F_STREAM_READ)) { errno=EPROTO; goto error; }
        d->native_features|=caps->features&GOWIN_NATIVE_DMA_F_STREAM_READ;
    }
    memset(&query, 0, sizeof query);
    if (call(d, GOWIN_NATIVE_DMA_H2C_STATUS_CAPS, &query)) {
        if (errno != ENOTTY) goto error;
    } else {
        const struct gowin_native_dma_h2c_status_caps *caps = &query.h2c_caps;
        if (caps->version != GOWIN_NATIVE_DMA_VERSION || caps->reserved ||
            caps->features != GOWIN_NATIVE_DMA_F_H2C_STATUS_BUNDLE ||
            caps->max_reads != GOWIN_NATIVE_DMA_H2C_STATUS_MAX_READS) {
            errno = EPROTO;
            goto error;
        }
        d->h2c_status_bundle = true;
    }
    memset(&query, 0, sizeof query);
    if (call(d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS, &query)) {
        if (errno != ENOTTY)
            goto error;
    } else {
        const struct gowin_native_dma_caps *caps = &query.caps;
        const uint32_t required = GOWIN_NATIVE_DMA_F_SUBMIT | GOWIN_NATIVE_DMA_F_STATUS_PAIR;
        if (caps->version != GOWIN_NATIVE_DMA_VERSION || caps->reserved ||
            caps->features != GOWIN_NATIVE_DMA_F_C2H_SUBMIT_STATUS ||
            caps->max_bytes != GOWIN_NATIVE_DMA_MAX_BYTES ||
            (d->native_features & required) != required) {
            errno = EPROTO;
            goto error;
        }
        d->c2h_submit_status = true;
    }
#endif
    d->stage = "native-DMA-setup";
    uint32_t identity, capability, devctl, ctrl, h2c, c2h;
    if (config(d, 0, &identity) || identity != UINT32_C(0x110022c2) ||
        config(d, 0x80, &capability) || (capability & 255u) != 0x10u) {
        if (!d->fault) errno = ENODEV;
        goto error;
    }
    if (config(d, 0x88, &devctl)) goto error;
    if (write_reg(d, 0x20, devctl & 0xffffu) ||
        write_reg(d, 0x08, 0) || read_reg(d, 0, &ctrl) ||
        read_reg(d, 0x114, &h2c) || read_reg(d, 0x214, &c2h)) goto error;
    if ((h2c & IDLE) != IDLE || (c2h & IDLE) != IDLE) { errno = EBUSY; goto error; }
    if (allocate(d, 0) || allocate(d, 1)) goto error;
    if (d->dma[0] == d->dma[1]) { errno = EPROTO; goto error; }
    memset(d->source, 0x69, ALLOCATION);
    memcpy(d->mapping[0], d->source, ALLOCATION);
    memset(d->mapping[1], 0x96, ALLOCATION);
    if (write_reg(d, 0, ctrl | 1u)) goto error;
    d->stage = "native-DMA-setup-complete";
    diagnostic(d, "setup-complete", 0, false);
    *out = d; return 0;
error:
    {
        const int saved = errno ? errno : EIO;
        diagnostic(d, "setup-failed", saved, false);
        (void)taau_native_dma_close(d); errno = saved; return -1;
    }
}
int taau_native_dma_open(struct taau_native_dma **out, const char *path, unsigned timeout_ms)
{
    const struct taau_native_dma_io io = {NULL, system_open, system_close, system_stat,
        system_ioctl, system_map, system_unmap, system_now, system_pause};
    return taau_native_dma_open_with_io(out, path, timeout_ms, &io);
}
static int before_deadline(struct taau_native_dma *d, int64_t start, int64_t deadline)
{
    const int64_t now = d->io.now_ns(d->io.opaque);
    if (now < start) return failed(d, EIO);
    if (now >= deadline) return failed(d, ETIMEDOUT);
    return 0;
}
static int descriptor_at(struct taau_native_dma *d, unsigned channel,
                          uint64_t address, size_t bytes,
                          int64_t start, int64_t deadline, bool flush)
{
    if ((d->native_features & GOWIN_NATIVE_DMA_F_SUBMIT) &&
        bytes <= d->native_max_bytes) {
        struct gowin_native_dma_submit p = {
            .version = GOWIN_NATIVE_DMA_VERSION, .channel = channel,
            .address = address, .bytes = (uint32_t)bytes, .tag = d->tag,
            .flags = flush ? GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH : 0u
        };
        if (before_deadline(d, start, deadline)) return -1;
        /* Any error can occur after the doorbell. Never retry this batch or
         * fall back to individual writes after a submission attempt. */
        d->submitted = true;
        d->doorbell_attempted[channel] = true;
        if (flush) d->status_observed[channel] = false;
        if (call(d, GOWIN_NATIVE_DMA_SUBMIT, &p)) return failed(d, errno);
        d->doorbell_ioctl_completed[channel] = true;
        if (p.version != GOWIN_NATIVE_DMA_VERSION || p.channel != channel ||
            p.address != address || p.bytes != bytes || p.tag != d->tag ||
            p.flags != (flush ? GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH : 0u) ||
            (!flush && p.status)) return failed(d, EPROTO);
        if (flush) {
            d->status[channel] = p.status;
            d->status_observed[channel] = true;
            if (p.status == UINT32_MAX) return failed(d, EIO);
        }
        return before_deadline(d, start, deadline);
    }
    const uint32_t base = channel ? 0x200u : 0x100u;
    const uint32_t values[] = {(uint32_t)address, (uint32_t)(address >> 32),
                                (uint32_t)(bytes / 4u), d->tag};
    for (unsigned i = 0; i < 4; ++i)
        if (before_deadline(d, start, deadline) ||
            write_reg(d, base + i * 4u, values[i])) return -1;
    if (flush) {
        uint32_t status;
        if (read_reg(d, channel ? 0x214u : 0x114u, &status) ||
            before_deadline(d, start, deadline)) return -1;
    }
    return 0;
}
static int descriptor(struct taau_native_dma *d, unsigned channel, size_t bytes,
                       int64_t start, int64_t deadline)
{ return descriptor_at(d, channel, d->dma[channel] + OFFSET, bytes, start, deadline, false); }

static int submit_c2h_status(struct taau_native_dma *d, size_t bytes,
                              int64_t start, int64_t deadline, uint32_t *h2c, uint32_t *c2h)
{
    const int64_t current = d->io.now_ns(d->io.opaque);
    if (current < start)
        return failed(d, EIO);
    if (current >= deadline)
        return failed(d, ETIMEDOUT);
    struct gowin_native_dma_c2h_submit_status p = {
        .submit = {
            .version = GOWIN_NATIVE_DMA_VERSION,
            .channel = 1u,
            .address = d->dma[1] + OFFSET,
            .bytes = (uint32_t)bytes,
            .tag = d->tag
        },
        .status = {.version = GOWIN_NATIVE_DMA_VERSION},
        .remaining_ns = (uint64_t)(deadline - current)
    };
    const uint64_t budget = p.remaining_ns;
    d->submitted = true;
    d->doorbell_attempted[1] = true;
    d->status_observed[0] = d->status_observed[1] = false;
    /* A failed call may already have submitted its sole descriptor. Never
     * resubmit or fall back after attempting this negotiated operation. */
    if (call(d, GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS, &p))
        return failed(d, errno);
    d->doorbell_ioctl_completed[1] = true;
    if (p.submit.version != GOWIN_NATIVE_DMA_VERSION || p.submit.channel != 1u ||
        p.submit.address != d->dma[1] + OFFSET || p.submit.bytes != bytes ||
        p.submit.tag != d->tag || p.submit.status || p.submit.flags ||
        p.status.version != GOWIN_NATIVE_DMA_VERSION || p.status.reserved ||
        p.remaining_ns != budget)
        return failed(d, EPROTO);
    if (p.status.h2c_status == UINT32_MAX || p.status.c2h_status == UINT32_MAX)
        return failed(d, EIO);
    *h2c = d->status[0] = p.status.h2c_status;
    *c2h = d->status[1] = p.status.c2h_status;
    d->status_observed[0] = d->status_observed[1] = true;
    return before_deadline(d, start, deadline);
}
static int read_h2c_status_bundle(struct taau_native_dma *d, unsigned count,
                                   int64_t start, int64_t deadline, uint32_t samples[2])
{
    const int64_t now = d->io.now_ns(d->io.opaque);
    if (now < start) return failed(d, EIO);
    if (now >= deadline) return failed(d, ETIMEDOUT);
    struct gowin_native_dma_h2c_status_read p = {
        .version = GOWIN_NATIVE_DMA_VERSION, .read_count = count,
        .remaining_ns = (uint64_t)(deadline - now)
    };
    const uint64_t budget = p.remaining_ns;
    d->status_observed[0] = false;
    if (call(d, GOWIN_NATIVE_DMA_H2C_STATUS_READ, &p)) return failed(d, errno);
    if (p.version != GOWIN_NATIVE_DMA_VERSION || p.read_count != count ||
        p.remaining_ns != budget || p.reserved[0] || p.reserved[1] ||
        (count == 1u && p.status[1])) return failed(d, EPROTO);
    for (unsigned i = 0; i < count; ++i) {
        if (p.status[i] == UINT32_MAX) return failed(d, EIO);
        samples[i] = p.status[i];
    }
    return before_deadline(d, start, deadline);
}

static int await_h2c(struct taau_native_dma *d, int64_t start, int64_t deadline,
                      bool posting_flushed)
{
    /* The native RAM reader has no read-after-write interlock. A posted H2C
     * doorbell followed by a single status readback must not immediately
     * launch C2H: the upload can still be outstanding. Keep both operations
     * within the original deadline and never resubmit a descriptor.
     *
     * Readback uses the driver's ordered, non-posted BAR read. Confirm IDLE
     * with a further read before issuing C2H, rather than accepting the first
     * sample or requiring BUSY to have been observed (a fast DMA can finish
     * before the first sample). Pool-empty is a header-level indication, not
     * a standalone RAM-write-completion fence. The confirming read supplies
     * a further ordered MMIO round trip before the C2H descriptor writes;
     * the native payload tail still requires qualification for each image.
     * No fixed sleep is substituted for completion. */
    uint32_t readback;
    d->stage = "echo-H2C-readback";
    if (!posting_flushed &&
        (before_deadline(d, start, deadline) ||
         read_reg(d, 0x114, &readback) ||
         before_deadline(d, start, deadline))) return -1;
    /* Flush posted command writes first. Its status may still describe the
     * enqueue edge; do not count it as a completion observation. A native
     * SUBMIT_F_FLUSH already supplied that checked read inside its ioctl.
     * Both paths require two new ordered IDLE observations below. */
    if (posting_flushed && (d->status[0] & IDLE) == IDLE) {
        /* Native FLUSH may sample IDLE before BUSY. Pace that observation
         * within the original deadline. A coarse clock bounds this optional
         * delay by its sample cap. Two new ordered IDLE checks still follow. */
        int64_t previous = start, target = 0;
        for (unsigned sample = 0; sample < H2C_IDLE_FLUSH_CLOCK_READS; ++sample) {
            const int64_t current = d->io.now_ns(d->io.opaque);
            if (current < previous) return failed(d, EIO);
            if (current >= deadline) return failed(d, ETIMEDOUT);
            if (!sample) {
                const int64_t remaining = deadline - current;
                target = current + (remaining < H2C_IDLE_FLUSH_PACING_NS ?
                                    remaining : H2C_IDLE_FLUSH_PACING_NS);
            } else if (current >= target) break;
            previous = current;
        }
    }
    unsigned idle_samples = 0;
    unsigned hot_busy = 4u;
    while (idle_samples < 2u) {
        uint32_t samples[2];
        const unsigned count = d->h2c_status_bundle && !idle_samples && hot_busy >= 2u ? 2u : 1u;
        d->stage = idle_samples ? "echo-H2C-idle-confirm" : "echo-H2C-await-idle";
        if (d->h2c_status_bundle) {
            if (read_h2c_status_bundle(d, count, start, deadline, samples)) return -1;
        } else if (before_deadline(d, start, deadline) ||
                   read_reg(d, 0x114, &samples[0]) ||
                   before_deadline(d, start, deadline)) return -1;
        for (unsigned i = 0; i < count; ++i) {
            d->status[0] = samples[i];
            d->status_observed[0] = true;
            if ((samples[i] & IDLE) == IDLE) ++idle_samples;
            else {
                idle_samples = 0;
                /* Two reads are grouped only while neither can require a
                 * pause. Preserve the global four-BUSY budget and consume
                 * every returned observation in its original order. */
                if (hot_busy) --hot_busy;
                else if (d->io.pause(d->io.opaque)) return failed(d, errno);
            }
            if (d->h2c_status_bundle && before_deadline(d, start, deadline)) return -1;
        }
    }
    return 0;
}
static bool guards(struct taau_native_dma *d, size_t bytes)
{
    volatile const unsigned char *s = d->mapping[0], *t = d->mapping[1];
#if HAVE_MAPPED_VECTOR_READS
    if ((((uintptr_t)s | (uintptr_t)t) & 15u) == 0) {
        /* Coherent RAM permits aligned SIMD loads. Volatile applies to each
         * complete load; every source and protected destination byte is read
         * on every poll. The payload is checked separately below. */
        for (size_t i = 0; i < ALLOCATION; i += 16u) {
            const __m128i actual = *(volatile const __m128i *)(s + i);
            const __m128i expected = _mm_loadu_si128((const __m128i *)(d->source + i));
            if (_mm_movemask_epi8(_mm_cmpeq_epi8(actual, expected)) != 0xffff)
                return false;
        }
        const __m128i poison = _mm_set1_epi8((char)0x96);
        for (size_t i = 0; i < OFFSET; i += 16u) {
            const __m128i actual = *(volatile const __m128i *)(t + i);
            if (_mm_movemask_epi8(_mm_cmpeq_epi8(actual, poison)) != 0xffff)
                return false;
        }
        for (size_t i = OFFSET + bytes; i < ALLOCATION; i += 16u) {
            const __m128i actual = *(volatile const __m128i *)(t + i);
            if (_mm_movemask_epi8(_mm_cmpeq_epi8(actual, poison)) != 0xffff)
                return false;
        }
        return true;
    }
#endif
#if HAVE_MAPPED_WORD_READS
    if ((((uintptr_t)s | (uintptr_t)t) & (sizeof(mapped_word) - 1u)) == 0) {
        const uint64_t poison = UINT64_C(0x9696969696969696);
        /* Every legal payload and guard boundary is a multiple of 32 bytes.
         * Check the same source/guard bytes on every poll as the byte path. */
        for (size_t i = 0; i < ALLOCATION; i += sizeof(mapped_word)) {
            uint64_t expected;
            memcpy(&expected, d->source + i, sizeof expected);
            if (*(volatile const mapped_word *)(s + i) != expected ||
                ((i < OFFSET || i >= OFFSET + bytes) &&
                 *(volatile const mapped_word *)(t + i) != poison)) return false;
        }
        return true;
    }
#endif
    for (size_t i = 0; i < ALLOCATION; ++i)
        if (s[i] != d->source[i] ||
            ((i < OFFSET || i >= OFFSET + bytes) && t[i] != 0x96)) return false;
    return true;
}
static void copy_from_mapping(unsigned char *dst,
                              volatile const unsigned char *src, size_t bytes)
{
#if HAVE_MAPPED_VECTOR_READS
    if ((((uintptr_t)src | bytes) & 15u) == 0) {
        for (size_t i = 0; i < bytes; i += 16u) {
            const __m128i block = *(volatile const __m128i *)(src + i);
            memcpy(dst + i, &block, sizeof block);
        }
        return;
    }
#endif
#if HAVE_MAPPED_WORD_READS
    if ((((uintptr_t)src | bytes) & (sizeof(mapped_word) - 1u)) == 0) {
        for (size_t i = 0; i < bytes; i += sizeof(mapped_word)) {
            const uint64_t word = *(volatile const mapped_word *)(src + i);
            memcpy(dst + i, &word, sizeof word);
        }
        return;
    }
#endif
    for (size_t i = 0; i < bytes; ++i) dst[i] = src[i];
}
static int transfer(struct taau_native_dma *d, const void *request, void *dst,
                     size_t bytes, taau_native_dma_accept accept, void *opaque)
{
    if (!d || (!request && (!dst || !accept)) || !bytes ||
        bytes > TAAU_NATIVE_DMA_MAX_BYTES || (bytes & 31u)) { errno = EINVAL; return -1; }
    if (d->fault) { errno = d->fault; return -1; }
    const int64_t start = d->io.now_ns(d->io.opaque);
    const int64_t span = (int64_t)d->timeout_ms * INT64_C(1000000);
    if (start < 0 || start > INT64_MAX - span) return failed(d, EIO);
    const int64_t deadline = start + span;
    ++d->operation;
    d->kind = request ? "echo" : "reply-poll";
    d->stage = "prepare-existing-DMA-buffers"; d->active = true;
    d->completed = d->rx_observed = false;
    d->status_observed[0] = d->status_observed[1] = false;
    d->doorbell_attempted[0] = d->doorbell_attempted[1] = false;
    d->doorbell_ioctl_completed[0] = d->doorbell_ioctl_completed[1] = false;
    d->reply_observation = TAAU_NATIVE_REPLY_UNKNOWN;
    d->operation_bytes = bytes; d->operation_tag = d->tag;
    d->packet_accept = -2;
    if (!request) ++d->command_poll;
    diagnostic(d, "operation-start", 0, false);
    if (request) {
        memset(d->source, 0x69, ALLOCATION);
        memcpy(d->source + OFFSET, request, bytes);
        memcpy(d->mapping[0], d->source, ALLOCATION);
        d->source_observed = true; d->source_bytes = bytes;
    }
    memset(d->mapping[1], 0x96, ALLOCATION);
    unsigned char *const target = d->mapping[1] + OFFSET;
#if HAVE_MAPPED_VECTOR_READS
    if (request) {
        const __m128i mask = _mm_set1_epi8(1);
        for (size_t i = 0; i < bytes; i += 16u) {
            const __m128i source = _mm_loadu_si128((const __m128i *)(d->source + OFFSET + i));
            _mm_storeu_si128((__m128i *)(target + i), _mm_xor_si128(source, mask));
        }
    } else {
        static const unsigned char initial[16] = {
            0x96, 0x97, 0x98, 0x99, 0x9a, 0x9b, 0x9c, 0x9d,
            0x9e, 0x9f, 0xa0, 0xa1, 0xa2, 0xa3, 0xa4, 0xa5
        };
        __m128i poison = _mm_loadu_si128((const __m128i *)initial);
        const __m128i step = _mm_set1_epi8(16);
        for (size_t i = 0; i < bytes; i += 16u) {
            _mm_storeu_si128((__m128i *)(target + i), poison);
            poison = _mm_add_epi8(poison, step);
        }
    }
#else
    if (request) {
        for (size_t i = 0; i < bytes; ++i)
            target[i] = (unsigned char)(d->source[OFFSET + i] ^ 1u);
    } else {
        for (size_t i = 0; i < bytes; ++i)
            target[i] = (unsigned char)(0x96u + i);
    }
#endif
    __sync_synchronize();
    if (request) {
        d->stage = "echo-H2C-descriptor";
        const bool posting_flushed = (d->native_features & GOWIN_NATIVE_DMA_F_SUBMIT) &&
                                     bytes <= d->native_max_bytes;
        if (descriptor_at(d, 0, d->dma[0] + OFFSET, bytes, start, deadline,
                          posting_flushed)) return -1;
        if (await_h2c(d, start, deadline, posting_flushed)) return -1;
    }
    d->stage = request ? "echo-C2H-descriptor" : "reply-C2H-descriptor";
    uint32_t first_h2c = 0, first_c2h = 0;
    bool first_pair = d->c2h_submit_status && bytes <= d->native_max_bytes &&
                      bytes <= GOWIN_NATIVE_DMA_MAX_BYTES;
    if (first_pair) {
        if (submit_c2h_status(d, bytes, start, deadline, &first_h2c, &first_c2h))
            return -1;
    } else if (descriptor(d, 1, bytes, start, deadline)) {
        return -1;
    }
    d->stage = request ? "echo-await-idle-and-bytes" : "reply-await-idle-and-packet";
    bool hot_pair_retry = first_pair;
    for (;;) {
        uint32_t h2c, c2h;
        if (first_pair) {
            h2c = first_h2c;
            c2h = first_c2h;
            first_pair = false;
        } else if (read_status_pair(d, &h2c, &c2h)) {
            return -1;
        }
        __sync_synchronize();
        if (!guards(d, bytes)) return failed(d, EOVERFLOW);
        volatile const unsigned char *mapped = d->mapping[1] + OFFSET;
        copy_from_mapping(d->packet, mapped, bytes);
        d->rx_observed = true;
        int valid = 1;
        if (request) {
            for (size_t i = 0; i < bytes; ++i)
                if (d->packet[i] != (unsigned char)(d->source[OFFSET + i] ^ 0xffu)) valid = 0;
        } else valid = accept(opaque, d->packet, bytes);
        d->packet_accept = valid;
        if (valid < 0 || valid > 1) return failed(d, EPROTO);
        if (before_deadline(d, start, deadline)) return -1;
        if ((h2c & IDLE) == IDLE && (c2h & IDLE) == IDLE && valid == 1) {
            if (!request) memcpy(dst, d->packet, bytes);
            d->active = false; d->completed = true;
            diagnostic(d, "operation-complete", 0, false);
            d->tag = d->tag == 31u ? 16u : d->tag + 1u;
            return 0;
        }
        /* The joint snapshot follows the doorbell closely. Recheck one
         * fresh status pair after validating this incomplete snapshot before
         * taking the existing slow pause. The descriptor is submitted once. */
        if (hot_pair_retry) {
            hot_pair_retry = false;
            continue;
        }
        if (d->io.pause(d->io.opaque)) return failed(d, errno);
    }
}
int taau_native_dma_echo(struct taau_native_dma *d, const void *request, size_t bytes)
{
    if (!request) { errno = EINVAL; return -1; }
    return transfer(d, request, NULL, bytes, NULL, NULL);
}
int taau_native_dma_receive(struct taau_native_dma *d, void *dst, size_t bytes,
                            taau_native_dma_accept accept, void *opaque)
{ return transfer(d, NULL, dst, bytes, accept, opaque); }
int taau_native_dma_abort(struct taau_native_dma *d, int error)
{
    if (!d) { errno = EINVAL; return -1; }
    return failed(d, error);
}
int taau_native_dma_export_frame(struct taau_native_dma *d, unsigned slot,
    uint32_t surface_height, uint32_t content_y, struct taau_native_frame *out)
{
    if (!d || !out || slot >= GOWIN_FRAME_SLOTS || d->frame_exported[slot] ||
        surface_height < GOWIN_FRAME_HEIGHT || surface_height > GOWIN_FRAME_MAX_SURFACE_HEIGHT ||
        content_y > surface_height - GOWIN_FRAME_HEIGHT) { errno = EINVAL; return -1; }
    if (d->fault) { errno = d->fault; return -1; }
    struct gowin_frame_export p = {.version=GOWIN_FRAME_ABI_VERSION, .slot=slot,
        .surface_height=surface_height, .content_y=content_y, .fd=-1};
    if (call(d, GOWIN_FRAME_EXPORT, &p)) return -1;
    if (p.fd < 0 || p.version != GOWIN_FRAME_ABI_VERSION || p.slot != slot ||
        p.surface_height != surface_height || p.content_y != content_y ||
        p.stride != GOWIN_FRAME_STRIDE || p.size < (uint64_t)surface_height * p.stride ||
        p.size > 4u*1024u*1024u || (p.dma_address & 4095u) ||
        p.dma_address > UINT64_MAX-p.size) {
        if (p.fd >= 0) (void)d->io.close(d->io.opaque, p.fd);
        return failed(d, EPROTO);
    }
    void *map = d->io.mmap(d->io.opaque, (size_t)p.size, p.fd);
    if (map == MAP_FAILED) {
        const int saved=errno;
        (void)d->io.close(d->io.opaque, p.fd);
        errno=saved; return -1;
    }
    d->frames[slot]=(struct taau_native_frame){p.fd,map,(size_t)p.size,
        p.dma_address,surface_height,content_y,p.stride};
    d->frame_exported[slot]=true;
    *out=d->frames[slot];
    return 0;
}
int taau_native_dma_begin_frame(struct taau_native_dma *d, unsigned slot, uint64_t frame_id)
{
    if (!d || slot>=GOWIN_FRAME_SLOTS || !d->frame_exported[slot] ||
        d->frame_active || !frame_id) { errno=EINVAL; return -1; }
    if (d->fault) { errno=d->fault; return -1; }
    struct gowin_frame_begin p={GOWIN_FRAME_ABI_VERSION,slot,frame_id};
    if (call(d,GOWIN_FRAME_BEGIN,&p)) return failed(d,errno);
    d->frame_active=true; d->frame_slot=slot; d->frame_id=frame_id;
    return 0;
}
int taau_native_dma_end_frame(struct taau_native_dma *d, unsigned slot,
                              uint64_t frame_id, int error)
{
    if (!d || !d->frame_active || d->frame_slot!=slot || d->frame_id!=frame_id ||
        error>0) { errno=EINVAL; return -1; }
    struct gowin_frame_end p={GOWIN_FRAME_ABI_VERSION,slot,frame_id,error,0};
    const int rc=call(d,GOWIN_FRAME_END,&p);
    d->frame_active=false;
    if (rc) return failed(d,errno);
    if (error) return failed(d,-error);
    return 0;
}
static int frame_fence(void *expected, const unsigned char *packet, size_t bytes)
{ return bytes==64u && !memcmp(expected,packet,bytes); }

int taau_native_dma_stream_supported(const struct taau_native_dma *d)
{ return d && (d->native_features&GOWIN_NATIVE_DMA_F_STREAM_READ)?1:0; }

int taau_native_dma_receive_stream(struct taau_native_dma *d, unsigned slot,
    uint64_t frame_id, size_t offset, size_t bytes,
    const unsigned char header[64], uint32_t *payload_crc)
{
    if (!d || !header || !payload_crc || slot>=GOWIN_FRAME_SLOTS ||
        !d->frame_active || d->frame_slot!=slot ||
        d->frame_id!=frame_id || offset || bytes!=GOWIN_FRAME_CONTENT_BYTES) {
        errno=EINVAL; return -1;
    }
    if (d->fault) { errno=d->fault; return -1; }
    if (!taau_native_dma_stream_supported(d)) { errno=ENOTSUP; return -1; }
    struct gowin_native_dma_stream_read p={.version=GOWIN_NATIVE_DMA_VERSION,
        .slot=slot,.frame_id=frame_id,.bytes=(uint32_t)bytes,.timeout_ms=d->timeout_ms};
    memcpy(p.expected_header,header,sizeof p.expected_header);
    if (!gowin_stream_request_valid(&p)) { errno=EINVAL; return -1; }
    /* Preserve the previous control-packet guard policy before preparing a
     * fresh128B destination. A preceding stream used only128B of control RAM. */
    const size_t previous=d->operation_bytes>TAAU_NATIVE_DMA_MAX_BYTES?
        GOWIN_STREAM_FENCE_BYTES:d->operation_bytes;
    if (!guards(d,previous)) return failed(d,EILSEQ);
    memset(d->mapping[1],0x96,ALLOCATION);
    ++d->operation;
    d->kind="frame-stream"; d->stage="frame-stream-ioctl";
    d->active=true; d->completed=false; d->rx_observed=false; d->source_observed=false;
    d->status_observed[0]=d->status_observed[1]=false;
    d->doorbell_attempted[0]=d->doorbell_ioctl_completed[0]=false;
    d->doorbell_attempted[1]=true; d->doorbell_ioctl_completed[1]=false;
    d->operation_bytes=bytes; d->frame_offset=(size_t)d->frames[slot].content_y*GOWIN_FRAME_STRIDE;
    d->operation_tag=16; d->packet_accept=-2;
    diagnostic(d,"operation-start",0,false);
    const int64_t start=d->io.now_ns(d->io.opaque);
    const int64_t span=(int64_t)d->timeout_ms*INT64_C(1000000);
    if (start<0 || start>INT64_MAX-span) return failed(d,EIO);
    d->submitted=true;
    if (call(d,GOWIN_NATIVE_DMA_STREAM_READ,&p)) return failed(d,errno);
    d->doorbell_ioctl_completed[1]=true;
    if (before_deadline(d,start,start+span)) return -1;
    __sync_synchronize();
    if (!guards(d,GOWIN_STREAM_FENCE_BYTES)) return failed(d,EILSEQ);
    if (p.version!=GOWIN_NATIVE_DMA_VERSION || p.slot!=slot || p.frame_id!=frame_id ||
        p.offset || p.bytes!=bytes || p.timeout_ms!=d->timeout_ms || p.flags ||
        memcmp(p.expected_header,header,sizeof p.expected_header) || !p.fence_polls ||
        p.elapsed_ns>(uint64_t)d->timeout_ms*UINT64_C(1000000)) return failed(d,EPROTO);
    for (unsigned i=0;i<4u;++i)
        if (p.reserved[i]) return failed(d,EPROTO);
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
    if (d->profiling) {
        bool overflow=d->profile.overflow!=0;
        taau_profile_add(&d->profile.stream_fence_polls,p.fence_polls,&overflow);
        taau_profile_add(&d->profile.stream_wait_ns,p.elapsed_ns,&overflow);
        if (overflow) d->profile.overflow=1;
    }
#endif
    __sync_synchronize();
    *payload_crc=p.payload_crc;
    d->active=false; d->completed=true; d->packet_accept=1;
    d->stage="frame-stream-complete";
    diagnostic(d,"operation-complete",0,false);
    return 0;
}

int taau_native_dma_receive_frame(struct taau_native_dma *d, unsigned slot,
    size_t offset, size_t bytes, const unsigned char header[64])
{
    if (!d || !header || !d->frame_active || d->frame_slot!=slot ||
        !bytes || bytes>GOWIN_FRAME_DMA_MAX_BYTES || (bytes&31u) || (offset&31u)) {
        errno=EINVAL; return -1;
    }
    if (d->fault) { errno=d->fault; return -1; }
    const struct taau_native_frame *frame=&d->frames[slot];
    const size_t first=(size_t)frame->content_y*frame->stride;
    if (offset<first || offset-first>GOWIN_FRAME_CONTENT_BYTES ||
        bytes>GOWIN_FRAME_CONTENT_BYTES-(offset-first) || offset>frame->size ||
        bytes>frame->size-offset) {
        errno=EINVAL; return -1;
    }
    const int64_t start=d->io.now_ns(d->io.opaque);
    const int64_t span=(int64_t)d->timeout_ms*INT64_C(1000000);
    if (start<0 || start>INT64_MAX-span) return failed(d,EIO);
    const int64_t deadline=start+span;
    ++d->operation;
    d->kind="frame-pixels";d->stage="frame-C2H-descriptor";
    d->active=true;d->completed=false;d->rx_observed=false;d->source_observed=false;
    d->status_observed[0]=d->status_observed[1]=false;
    d->doorbell_attempted[0]=d->doorbell_attempted[1]=false;
    d->doorbell_ioctl_completed[0]=d->doorbell_ioctl_completed[1]=false;
    d->operation_bytes=bytes;d->operation_tag=d->tag;d->frame_offset=offset;
    d->packet_accept=-2;
    diagnostic(d,"operation-start",0,false);
    /* No CPU pixel fill or copy. The separate control fence is poisoned by
     * the ordinary receive path and confirms arrival of this ordered DMA. */
    for (size_t pos=0;pos<bytes;) {
        const uint64_t address=frame->dma_address+offset+pos;
        size_t part=4096u-(size_t)(address&4095u);
        if (part>bytes-pos) part=bytes-pos;
        d->frame_offset=offset+pos;d->operation_bytes=part;d->operation_tag=d->tag;
        if (descriptor_at(d,1,address,part,start,deadline,true)) return -1;
        /* Flush each posted descriptor before queuing the next piece. These
         * reads are ordering operations. Final completion is the fresh FENCE.
         * v4 retains up to two pending descriptor observations in native order.
         */
        d->tag=d->tag==31u?16u:d->tag+1u;
        pos+=part;
    }
    unsigned char fence[64];
    if (taau_native_dma_receive(d,fence,sizeof fence,frame_fence,(void *)header)) return -1;
    __sync_synchronize();
    return before_deadline(d,start,deadline);
}
int taau_native_dma_close(struct taau_native_dma *d)
{
    if (!d) return 0;
    int saved = d->fault;
    bool quiesced = false;
    if (d->fd >= 0) {
        if (!d->aborted) {
            if (!call(d, GOWIN_QUIESCE, NULL)) quiesced = true;
            else if (!saved) saved = errno ? errno : EIO;
        }
        for (unsigned i = 0; i < 2; ++i) {
            if (d->mapping[i] && d->io.munmap(d->io.opaque, d->mapping[i], ALLOCATION) && !saved)
                saved = errno ? errno : EIO;
            if (quiesced && d->allocated[i]) {
                struct gowin_iotcl_param p = {0}; p.dma_idx = (int32_t)i;
                if (call(d, GOWIN_RELEASE_DMA_MEM, &p) && !saved) saved = errno ? errno : EIO;
            }
        }
        for (unsigned i=0;i<GOWIN_FRAME_SLOTS;++i) {
            if (!d->frame_exported[i]) continue;
            if (d->io.munmap(d->io.opaque,d->frames[i].map,d->frames[i].size) && !saved)
                saved=errno?errno:EIO;
            if (d->io.close(d->io.opaque,d->frames[i].fd) && !saved)
                saved=errno?errno:EIO;
        }
        if (d->io.close(d->io.opaque, d->fd) && !saved) saved = errno ? errno : EIO;
    }
    free(d);
    if (saved) { errno = saved; return -1; }
    return 0;
}
