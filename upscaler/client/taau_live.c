/* SPDX-License-Identifier: GPL-2.0 */
#define _POSIX_C_SOURCE 200809L
#include "taau_live.h"
#include "taau_live_test.h"
#include "taau_profile_support.h"
#include "taau_profile_log.h"
#include "../include/taau_frame_transport.h"
#include "../include/taau_transport.h"
#include "../include/taau_geometry.h"
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define LIVE_DDR_BYTES UINT32_C(0x40000000)
#define LIVE_GUARD_BYTES 64u
#define LIVE_REGION_COUNT 7u

struct region { uint32_t start, base, stride, capacity; };
struct taau_live {
    struct taau_live_io io;
    int fd, fault;
    uint32_t iw, ih, ow, oh, sequence, frame_sequence, next_bank, xfer_limit;
    uint64_t last_frame;
    bool have_frame, split_ddr_pages, source_valid;
    struct taau_frame_config config;
    struct region regions[LIVE_REGION_COUNT];
    unsigned char guards[LIVE_REGION_COUNT][2][LIVE_GUARD_BYTES];
    unsigned char *source, *output;
    bool profile_enabled, hardware_profile_enabled;
    struct taau_live_profile_hooks profile_hooks;
    struct taau_live_present_hooks present;
    bool present_active;
    int (*profile_clock)(void *, uint64_t *);
    void *profile_clock_opaque;
};

enum frame_phase { PROFILE_OVERHEAD, PROFILE_UPLOAD, PROFILE_EXECUTE,
    PROFILE_READBACK, PROFILE_GUARDS, PROFILE_QUERY, PROFILE_RELEASE, PROFILE_COPY,
    PROFILE_PHASE_COUNT };
static const char *const phase_names[PROFILE_PHASE_COUNT] = {
    "overhead", "upload", "execute_call", "readback", "guards", "profile_query", "release", "copy" };
struct frame_measure {
    struct taau_live *client;
    uint64_t frame_id, start, last, elapsed[PROFILE_PHASE_COUNT], total;
    unsigned phase;
    bool valid, overflow, have_hardware;
    uint64_t source_sent_chunks, source_reused_chunks;
    uint64_t source_sent_bytes, source_reused_bytes;
    struct taau_hw_profile hardware;
};
static uint64_t frame_clock(struct frame_measure *m)
{
    uint64_t value = 0;
    const int saved = errno;
    if (m->client->profile_clock(m->client->profile_clock_opaque, &value)) m->valid = false;
    errno = saved;
    return value;
}
static void frame_phase(struct frame_measure *m, unsigned phase)
{
    if (!m) return;
    const uint64_t t = frame_clock(m);
    if (m->valid) {
        if (t < m->last) m->valid = false;
        else taau_profile_add(&m->elapsed[m->phase], t - m->last, &m->overflow);
    }
    m->last = t; m->phase = phase;
}
static void emit_hardware_profile(const struct taau_hw_profile *p)
{
    struct taau_profile_line line;
    taau_profile_line_init(&line);
    taau_profile_line_add(&line, "TAAU_PROFILE {\"schema\":\"groad-taau-hardware-profile-v1\","
        "\"frame_id\":\"0x%016" PRIx64 "\",\"frame_sequence\":%" PRIu32 ","
        "\"flags\":%" PRIu32 ",\"nominal_clock_hz\":%" PRIu32 ",\"counter_count\":%u,"
        "\"ratios_valid\":%s,\"counters\":{", p->frame_id, p->frame_sequence,
        p->flags, p->nominal_clock_hz, TAAU_PROFILE_COUNTER_COUNT,
        p->flags & TAAU_PROFILE_FLAG_OVERFLOW ? "false" : "true");
    static const char *const names[TAAU_PROFILE_COUNTER_COUNT] = {
        "frame_cycles", "engine_cycles", "engine_req_stall_cycles", "engine_rsp_wait_cycles",
        "engine_other_cycles", "backend_req_stall_cycles", "backend_rsp_wait_cycles",
        "engine_reads", "engine_writes", "backend_reads", "backend_writes", "cache_clear_wait_cycles" };
    for (unsigned i = 0; i < TAAU_PROFILE_COUNTER_COUNT; ++i)
        taau_profile_line_add(&line, "%s\"%s\":%" PRIu32, i ? "," : "", names[i], p->counters[i]);
    taau_profile_line_add(&line, "}}\n");
    taau_profile_line_emit(&line);
}
void taau_live_set_profile_hooks(struct taau_live *c, const struct taau_live_profile_hooks *hooks)
{ if (c && hooks) c->profile_hooks = *hooks; }
void taau_live_set_present_hooks(struct taau_live *c,
                                 const struct taau_live_present_hooks *hooks)
{ if (c && hooks) c->present = *hooks; }

int taau_live_present_buffer(struct taau_live *c, unsigned slot,
                             struct taau_present_buffer *out)
{
    if (!c || !out || slot >= 2u) { errno = EINVAL; return -1; }
    if (!c->present.buffer) { errno = ENOTSUP; return -1; }
    return c->present.buffer(c->present.opaque, slot, out);
}
void taau_live_set_profile_clock_for_test(struct taau_live *c,
                                         int (*clock)(void *, uint64_t *), void *opaque)
{ if (c && clock) { c->profile_clock = clock; c->profile_clock_opaque = opaque; } }

static int native_open(void *p, const char *path, int flags)
{ (void)p; return open(path, flags); }
static int native_close(void *p, int fd)
{ (void)p; return close(fd); }
static int native_stat(void *p, int fd, struct stat *st)
{ (void)p; return fstat(fd, st); }
static int native_ioctl(void *p, int fd, unsigned long cmd, void *arg)
{ (void)p; return ioctl(fd, cmd, arg); }

static int fail(struct taau_live *c, int error)
{
    if (!error) error = EIO;
    c->source_valid = false;
    if (!c->fault) c->fault = error;
    errno = c->fault;
    return -1;
}
static uint64_t align32(uint64_t n) { return (n + 31u) & ~UINT64_C(31); }
static int layout(struct taau_live *c)
{
    uint64_t cursor = UINT64_C(0x10000);
    for (unsigned i = 0; i < LIVE_REGION_COUNT; ++i) {
        const uint32_t width = i < 2 || i == 6 ? c->iw : c->ow;
        const uint32_t height = i < 2 || i == 6 ? c->ih : c->oh;
        const uint32_t bpp = i == 2 || i == 3 ? 8u : 4u;
        const uint64_t stride = align32((uint64_t)width * bpp);
        const uint64_t capacity = align32(stride * height);
        const uint64_t end = cursor + 2u * LIVE_GUARD_BYTES + capacity;
        if (end > LIVE_DDR_BYTES || stride > UINT32_MAX ||
            capacity > UINT32_MAX) { errno = EOVERFLOW; return -1; }
        c->regions[i] = (struct region){(uint32_t)cursor,
            (uint32_t)cursor + LIVE_GUARD_BYTES,
            (uint32_t)stride, (uint32_t)capacity};
        if (i < 6) c->config.banks[i] = (struct taau_frame_bank){
            c->regions[i].base, (uint32_t)stride, (uint32_t)capacity};
        cursor = end;
    }
    c->config.abi_version = TAAU_FRAME_TRANSPORT_VERSION;
    return 0;
}

static uint32_t xfer_span(const struct taau_live *c, uint32_t address, uint32_t count)
{
    const uint32_t boundary = 4096u - (address & 4095u);
    uint32_t bytes = count > c->xfer_limit ? c->xfer_limit : count;
    if (c->split_ddr_pages && bytes > boundary) bytes = boundary;
    return bytes;
}

/* Never retry an ioctl, including EINTR: an error can follow a posted submit.
 * The KMD owns DMA quiescence; the client cannot infer retirement from errno.
 */
static int xfer(struct taau_live *c, uint32_t direction, uint32_t address,
                unsigned char *bytes, uint32_t count)
{
    while (count) {
        const uint32_t n = xfer_span(c, address, count);
        /* This is a logical DDR address, not a host DMA/TLP address. The
         * generic kernel UAPI retains its page cuts. The explicit native
         * packet shim owns physical DMA segmentation; its FPGA backend
         * emits aligned8B words; native-v1 and the explicit read-batch
         * backend may span a logical DDR page. Host DMA stays separately
         * bounded by their fixed packet allocations. */
        _Alignas(32) unsigned char guarded[TAAU_LIVE_MAX_XFER_BYTES + 64u];
        const size_t guard_bytes = (c->xfer_limit > TAAU_TRANSPORT_MAX_BYTES ?
            TAAU_LIVE_MAX_XFER_BYTES : TAAU_TRANSPORT_MAX_BYTES) + 64u;
        struct taau_transport_xfer x = {0};
        if (n < 32u || (n & 31u) || (address & 31u) ||
            address >= LIVE_DDR_BYTES || n > LIVE_DDR_BYTES - address ||
            c->sequence == UINT32_MAX) return fail(c, EOVERFLOW);
        memset(guarded, 0x6d, guard_bytes);
        if (direction == TAAU_TRANSPORT_H2C) memcpy(guarded + 32u, bytes, n);
        else memset(guarded + 32u, 0xc7, n);
        x.abi_version = TAAU_TRANSPORT_ABI_VERSION;
        x.direction = direction; x.ddr_offset = address; x.bytes = n;
        x.user_ptr = (uintptr_t)(guarded + 32u);
        const uint64_t pointer = x.user_ptr;
        if (c->io.ioctl(c->io.opaque, c->fd, TAAU_TRANSPORT_XFER, &x) < 0)
            return fail(c, errno);
        if (x.abi_version != TAAU_TRANSPORT_ABI_VERSION ||
            x.direction != direction || x.ddr_offset != address || x.bytes != n ||
            x.user_ptr != pointer || x.reserved ||
            x.sequence != c->sequence + 1u || x.tag != (uint16_t)x.sequence)
            return fail(c, EPROTO);
        static const uint64_t guard_pattern[4] = {
            UINT64_C(0x6d6d6d6d6d6d6d6d), UINT64_C(0x6d6d6d6d6d6d6d6d),
            UINT64_C(0x6d6d6d6d6d6d6d6d), UINT64_C(0x6d6d6d6d6d6d6d6d)
        };
        /* Payload and allocation boundaries are multiples of32 bytes.
         * Compare every protected byte in fixed blocks, skipping the payload. */
        if (memcmp(guarded, guard_pattern, sizeof guard_pattern))
            return fail(c, EOVERFLOW);
        for (size_t i = 32u + n; i < guard_bytes; i += sizeof guard_pattern)
            if (memcmp(guarded + i, guard_pattern, sizeof guard_pattern))
                return fail(c, EOVERFLOW);
        c->sequence = x.sequence;
        if (direction == TAAU_TRANSPORT_C2H) memcpy(bytes, guarded + 32u, n);
        address += n; bytes += n; count -= n;
    }
    return 0;
}

static int upload_source(struct taau_live *c, const void *src, size_t src_stride,
                         struct frame_measure *profile)
{
    const struct region *source = &c->regions[6];
    const size_t visible = (size_t)c->iw * 4u;
    const bool previous_valid = c->source_valid;
    enum { BLOCK_BYTES = 32u,
           SOURCE_BLOCKS = TAAU_INPUT_WIDTH * TAAU_INPUT_HEIGHT * 4u / BLOCK_BYTES };
    unsigned char changed_blocks[(SOURCE_BLOCKS + 7u) / 8u] = {0};
    _Static_assert(TAAU_INPUT_WIDTH * 4u % BLOCK_BYTES == 0,
                   "Packed source rows must contain complete transfer blocks");

    c->source_valid = false;
    /* Compare each block before replacing its previous packed bytes. Finish
     * the entire private snapshot before the first acknowledged transfer. */
    for (uint32_t y = 0; y < c->ih; ++y) {
        unsigned char *packed = c->source + (size_t)y * source->stride;
        const unsigned char *row = (const unsigned char *)src + (size_t)y * src_stride;
        if (previous_valid) {
            for (size_t byte = 0; byte < visible; byte += BLOCK_BYTES) {
                if (memcmp(packed + byte, row + byte, BLOCK_BYTES)) {
                    const size_t block = ((size_t)y * source->stride + byte) / BLOCK_BYTES;
                    changed_blocks[block / 8u] |= (unsigned char)(1u << (block % 8u));
                }
            }
        }
        memset(packed + visible, 0, source->stride - visible);
        memcpy(packed, row, visible);
    }
    const bool greedy = previous_valid && !c->split_ddr_pages &&
                        c->xfer_limit == TAAU_LIVE_READ_BATCH_XFER_BYTES;
    uint32_t saved_commands = (source->capacity + c->xfer_limit - 1u) / c->xfer_limit;
    uint32_t reused_bytes = source->capacity;
    for (uint32_t offset = 0; offset < source->capacity;) {
        if (greedy) {
            /* Start each legal packet at the first still-dirty block. Its
             * full window covers as many subsequent dirty blocks as possible. */
            while (offset < source->capacity) {
                const uint32_t block = offset / BLOCK_BYTES;
                if (changed_blocks[block / 8u] & (1u << (block % 8u))) break;
                offset += BLOCK_BYTES;
            }
            if (offset == source->capacity) break;
        }
        const uint32_t address = source->base + offset;
        const uint32_t bytes = xfer_span(c, address, source->capacity - offset);
        uint32_t first = 0, end = bytes;
        if (previous_valid) {
            while (first < end) {
                const uint32_t block = (offset + first) / BLOCK_BYTES;
                if (changed_blocks[block / 8u] & (1u << (block % 8u))) break;
                first += BLOCK_BYTES;
            }
            while (end > first) {
                const uint32_t block = (offset + end - BLOCK_BYTES) / BLOCK_BYTES;
                if (changed_blocks[block / 8u] & (1u << (block % 8u))) break;
                end -= BLOCK_BYTES;
            }
        }
        /* Keep one bounding subrange inside this packet/page window. Greedy
         * windows can cross old packet boundaries and include unchanged bytes
         * from the complete snapshot. Each WRITE keeps its acknowledgement. */
        const uint32_t written = end - first;
        if (written) {
            if (xfer(c, TAAU_TRANSPORT_H2C, address + first,
                     c->source + offset + first, written)) return -1;
            if (greedy) {
                --saved_commands;
                reused_bytes -= written;
            }
            if (profile) {
                taau_profile_add(&profile->source_sent_chunks, 1u, &profile->overflow);
                taau_profile_add(&profile->source_sent_bytes, written, &profile->overflow);
            }
        } else if (profile && !greedy) {
            taau_profile_add(&profile->source_reused_chunks, 1u, &profile->overflow);
        }
        if (profile && !greedy)
            taau_profile_add(&profile->source_reused_bytes, bytes - written, &profile->overflow);
        offset += bytes;
    }
    if (profile && greedy) {
        /* Chunk reuse counts commands saved against a complete upload's
         * fixed packet budget. Byte reuse counts bytes absent from all WRITEs. */
        taau_profile_add(&profile->source_reused_chunks, saved_commands, &profile->overflow);
        taau_profile_add(&profile->source_reused_bytes, reused_bytes, &profile->overflow);
    }
    /* Every modified span has its validated transfer acknowledgement.
     * A later frame failure invalidates the shadow through fail(). */
    c->source_valid = true;
    return 0;
}

static void log_guard_failure(const struct taau_live *c, uint64_t frame_id,
                               unsigned region, unsigned side, uint32_t address,
                               const unsigned char *actual)
{
    const unsigned char *expected = c->guards[region][side];
    unsigned first_bad = 0;
    while (first_bad < LIVE_GUARD_BYTES && expected[first_bad] == actual[first_bad])
        ++first_bad;
    struct taau_profile_line line;
    taau_profile_line_init(&line);
    taau_profile_line_add(&line, "TAAU_GUARD_FAILURE {\"schema\":\"groad-taau-guard-failure-v1\","
        "\"frame_id\":\"0x%016" PRIx64 "\",\"transport_sequence\":%" PRIu32 ","
        "\"completed_frame_sequence\":%" PRIu32 ",\"pending_frame_sequence\":%" PRIu32 ","
        "\"bank\":%" PRIu32 ",\"region\":%u,\"side\":%u,"
        "\"ddr_address\":\"0x%08" PRIx32 "\",\"bytes\":%u,\"first_bad_byte\":%u,"
        "\"expected_hex\":\"",
        frame_id, c->sequence, c->frame_sequence, c->frame_sequence + 1u,
        c->next_bank, region, side, address, LIVE_GUARD_BYTES, first_bad);
    for (unsigned i = 0; i < LIVE_GUARD_BYTES; ++i)
        taau_profile_line_add(&line, "%02x", (unsigned)expected[i]);
    taau_profile_line_add(&line, "\",\"actual_hex\":\"");
    for (unsigned i = 0; i < LIVE_GUARD_BYTES; ++i)
        taau_profile_line_add(&line, "%02x", (unsigned)actual[i]);
    taau_profile_line_add(&line, "\"}\n");
    taau_profile_line_emit(&line);
}

static int guards(struct taau_live *c, bool snapshot, uint64_t frame_id)
{
    unsigned char data[LIVE_GUARD_BYTES];
    for (unsigned i = 0; i < LIVE_REGION_COUNT; ++i)
        for (unsigned side = 0; side < 2; ++side) {
            const uint32_t address = side ? c->regions[i].base +
                c->regions[i].capacity : c->regions[i].start;
            if (xfer(c, TAAU_TRANSPORT_C2H, address, data, sizeof data)) return -1;
            if (snapshot) memcpy(c->guards[i][side], data, sizeof data);
            else if (memcmp(c->guards[i][side], data, sizeof data)) {
                log_guard_failure(c, frame_id, i, side, address, data);
                return fail(c, EILSEQ);
            }
        }
    return 0;
}

static int create_with_io_policy(struct taau_live **out, const char *device,
                                 uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                                 const struct taau_live_io *io, uint32_t xfer_limit,
                                 bool split_ddr_pages)
{
    struct taau_live *c;
    struct stat st;
    if (out) *out = NULL;
    if (!out || !device || device[0] != '/' || !io || !io->open || !io->close ||
        !io->fstat || !io->ioctl || !taau_geometry_supported(iw, ih, ow, oh) ||
        xfer_limit < 32u || (xfer_limit > TAAU_TRANSPORT_MAX_BYTES &&
                           xfer_limit != TAAU_LIVE_BULK_XFER_BYTES &&
                           (split_ddr_pages || xfer_limit != TAAU_LIVE_READ_BATCH_XFER_BYTES)) ||
        (xfer_limit & 31u)) {
        errno = EINVAL; return -1;
    }
    c = calloc(1, sizeof *c);
    if (!c) return -1;
    c->fd = -1; c->io = *io; c->iw = iw; c->ih = ih; c->ow = ow; c->oh = oh;
    c->xfer_limit = xfer_limit;
    c->split_ddr_pages = split_ddr_pages;
    c->hardware_profile_enabled = taau_profile_env("GROAD_TANG_HW_PROFILE");
    c->profile_enabled = c->hardware_profile_enabled || taau_profile_env("GROAD_TANG_PROFILE");
    c->profile_clock = taau_profile_clock;
    /* The explicit packet backends install the optional hardware query hook.
     * A larger generic kernel transfer is not evidence of that capability. */
    if (c->hardware_profile_enabled && xfer_limit != 960u &&
        (split_ddr_pages || xfer_limit != TAAU_LIVE_READ_BATCH_XFER_BYTES)) {
        free(c); errno = ENOTSUP; return -1;
    }
    c->next_bank = 1u;
    if (layout(c)) goto error;
    c->source = malloc(c->regions[6].capacity);
    if (!c->source) goto error;
    c->output = malloc(c->regions[4].capacity);
    if (!c->output) goto error;
    c->fd = io->open(io->opaque, device, O_RDWR | O_CLOEXEC);
    if (c->fd < 0) goto error;
    if (io->fstat(io->opaque, c->fd, &st) < 0) goto error;
    if (!S_ISCHR(st.st_mode)) { errno = ENODEV; goto error; }
    struct taau_frame_config config = c->config;
    if (io->ioctl(io->opaque, c->fd, TAAU_FRAME_CONFIG, &config) < 0) goto error;
    if (memcmp(&config, &c->config, sizeof config)) { errno = EPROTO; goto error; }
    if (guards(c, true, 0)) goto error;
    *out = c;
    return 0;
error:
    {
        const int saved = errno;
        taau_live_destroy(c);
        errno = saved;
        return -1;
    }
}

int taau_live_create_with_io_limit(struct taau_live **out, const char *device,
                                  uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                                  const struct taau_live_io *io, uint32_t xfer_limit)
{
    if (xfer_limit > TAAU_TRANSPORT_MAX_BYTES &&
        xfer_limit != TAAU_LIVE_BULK_XFER_BYTES) {
        if (out) *out = NULL;
        errno = EINVAL; return -1;
    }
    return create_with_io_policy(out, device, iw, ih, ow, oh, io, xfer_limit,
                                 xfer_limit <= TAAU_TRANSPORT_MAX_BYTES);
}

int taau_live_create_with_packet_io_limit(struct taau_live **out, const char *device,
                                         uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                                         const struct taau_live_io *io, uint32_t xfer_limit)
{
    /* Private packetized userspace backend only; never selected by the
     * public kernel-UAPI constructor or by a runtime resolution option. */
    if (xfer_limit > TAAU_TRANSPORT_MAX_BYTES &&
        xfer_limit != TAAU_LIVE_READ_BATCH_XFER_BYTES) {
        if (out) *out = NULL;
        errno = EINVAL; return -1;
    }
    return create_with_io_policy(out, device, iw, ih, ow, oh, io, xfer_limit, false);
}

int taau_live_create_with_io(struct taau_live **out, const char *device,
                            uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                            const struct taau_live_io *io)
{
    return taau_live_create_with_io_limit(out, device, iw, ih, ow, oh, io,
                                          TAAU_TRANSPORT_MAX_BYTES);
}

int taau_live_create(struct taau_live **out, const char *device,
                     uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh)
{
    const struct taau_live_io io = {NULL, native_open, native_close, native_stat, native_ioctl};
    return taau_live_create_with_io(out, device, iw, ih, ow, oh, &io);
}

static bool surface(const void *p, size_t stride, uint32_t w, uint32_t h,
                     size_t *extent)
{
    if (!p || stride < (uint64_t)w * 4u || stride > SIZE_MAX / h) return false;
    *extent = stride * h;
    return (uintptr_t)p <= UINTPTR_MAX - *extent;
}

static int process_frame(struct taau_live *c, const void *src, size_t src_stride,
                         void *dst, size_t dst_stride, uint64_t frame_id,
                         struct frame_measure *profile, int present_slot)
{
    size_t source_bytes, destination_bytes;
    if (!c) { errno = EINVAL; return -1; }
    if (c->fault) { errno = c->fault; return -1; }
    if (!surface(src, src_stride, c->iw, c->ih, &source_bytes) ||
        !surface(dst, dst_stride, c->ow, c->oh, &destination_bytes) ||
        ((uintptr_t)src < (uintptr_t)dst + destination_bytes &&
         (uintptr_t)dst < (uintptr_t)src + source_bytes) ||
        (c->have_frame && frame_id <= c->last_frame)) {
        errno = EINVAL; return -1;
    }
    if (c->frame_sequence == UINT32_MAX) return fail(c, EOVERFLOW);
    if (c->hardware_profile_enabled && !c->profile_hooks.hardware) {
        errno = ENOTSUP; return -1;
    }
    if (present_slot >= 0) {
        if (!c->present.begin || !c->present.download || !c->present.end) {
            errno = ENOTSUP; return -1;
        }
        if (c->present.begin(c->present.opaque, (unsigned)present_slot, frame_id))
            return fail(c, errno);
        c->present_active = true;
    }
    frame_phase(profile, PROFILE_UPLOAD);
    if (upload_source(c, src, src_stride, profile)) return -1;
    frame_phase(profile, PROFILE_OVERHEAD);
    struct taau_frame_exec e = {0};
    e.abi_version = TAAU_FRAME_TRANSPORT_VERSION;
    e.frame.flags = TAAU_FRAME_FLAG_RESET;
    e.frame.frame_id = frame_id; e.frame.previous_frame_id = UINT64_MAX;
    e.frame.input_width = c->iw; e.frame.input_height = c->ih;
    e.frame.output_width = c->ow; e.frame.output_height = c->oh;
    e.frame.color_base = c->regions[6].base;
    e.frame.color_stride = c->regions[6].stride;
    const struct taau_frame_descriptor submitted = e.frame;
    frame_phase(profile, PROFILE_EXECUTE);
    if (c->io.ioctl(c->io.opaque, c->fd, TAAU_FRAME_EXEC, &e) < 0) return fail(c, errno);
    const struct region *output = &c->regions[4u + c->next_bank];
    if (e.abi_version != TAAU_FRAME_TRANSPORT_VERSION || e.reserved ||
        memcmp(&e.frame, &submitted, sizeof submitted) ||
        e.sequence != c->frame_sequence + 1u ||
        e.output_base != output->base || e.output_stride != output->stride ||
        e.output_bytes != output->capacity || e.pixels != c->ow * c->oh ||
        e.bank_flags != c->next_bank) return fail(c, EPROTO);
    if (c->hardware_profile_enabled) {
        frame_phase(profile, PROFILE_QUERY);
        if (c->profile_hooks.hardware(c->profile_hooks.opaque, frame_id, e.sequence, &profile->hardware))
            return fail(c, errno);
        profile->have_hardware = true;
    }
    frame_phase(profile, PROFILE_READBACK);
    if (present_slot >= 0) {
        if (c->present.download(c->present.opaque, (unsigned)present_slot,
                                output->base, output->capacity)) return fail(c, errno);
    } else if (xfer(c, TAAU_TRANSPORT_C2H, output->base, c->output, output->capacity)) return -1;
    frame_phase(profile, PROFILE_GUARDS);
    if (guards(c, false, frame_id)) return -1;
    frame_phase(profile, PROFILE_RELEASE);
    struct taau_frame_release release = {0};
    release.abi_version = TAAU_FRAME_TRANSPORT_VERSION;
    release.sequence = e.sequence; release.frame_id = frame_id;
    if (c->io.ioctl(c->io.opaque, c->fd, TAAU_FRAME_RELEASE, &release) < 0)
        return fail(c, errno);
    if (present_slot >= 0) {
        if (c->present.end(c->present.opaque, (unsigned)present_slot, frame_id, 0))
            return fail(c, errno);
        c->present_active = false;
    } else {
        frame_phase(profile, PROFILE_COPY);
        for (uint32_t y = 0; y < c->oh; ++y)
            memcpy((unsigned char *)dst + (size_t)y * dst_stride,
                   c->output + (size_t)y * output->stride, (size_t)c->ow * 4u);
    }
    c->frame_sequence = e.sequence; c->next_bank ^= 1u;
    c->last_frame = frame_id; c->have_frame = true;
    frame_phase(profile, PROFILE_OVERHEAD);
    return 0;
}

static int process_measured(struct taau_live *c, const void *src, size_t src_stride,
                             void *dst, size_t dst_stride, uint64_t frame_id,
                             int present_slot)
{
    if (!c || !c->profile_enabled)
        return process_frame(c, src, src_stride, dst, dst_stride, frame_id, NULL, present_slot);
    struct frame_measure p = {.client=c, .frame_id=frame_id, .phase=PROFILE_OVERHEAD, .valid=true};
    p.start = p.last = frame_clock(&p);
    if (c->profile_hooks.begin) c->profile_hooks.begin(c->profile_hooks.opaque, frame_id);
    const int rc = process_frame(c, src, src_stride, dst, dst_stride, frame_id, &p, present_slot);
    const int saved = errno;
    frame_phase(&p, p.phase);
    if (p.valid && p.last >= p.start) p.total = p.last - p.start;
    else p.valid = false;
    if (c->profile_hooks.end) c->profile_hooks.end(c->profile_hooks.opaque, rc, saved);
    if (p.have_hardware) emit_hardware_profile(&p.hardware);
    struct taau_profile_line line;
    taau_profile_line_init(&line);
    taau_profile_line_add(&line, "TAAU_PROFILE {\"schema\":\"groad-taau-software-profile-v1\","
        "\"frame_id\":\"0x%016" PRIx64 "\",\"result\":\"%s\",\"errno\":%d,"
        "\"failed_phase\":\"%s\",\"timing_valid\":%s,\"overflow\":%s,\"total_ns\":%" PRIu64 ",\"phases_ns\":{",
        frame_id, rc ? "error" : "success", rc ? saved : 0,
        rc ? phase_names[p.phase] : "none", p.valid ? "true" : "false",
        p.overflow ? "true" : "false", p.total);
    for (unsigned i = 0; i < PROFILE_PHASE_COUNT; ++i)
        taau_profile_line_add(&line, "%s\"%s\":%" PRIu64, i ? "," : "", phase_names[i], p.elapsed[i]);
    taau_profile_line_add(&line, "},\"source_upload\":{\"sent_chunks\":%" PRIu64
        ",\"reused_chunks\":%" PRIu64 ",\"sent_bytes\":%" PRIu64
        ",\"reused_bytes\":%" PRIu64 "}}\n", p.source_sent_chunks,
        p.source_reused_chunks, p.source_sent_bytes, p.source_reused_bytes);
    taau_profile_line_emit(&line);
    errno = saved;
    return rc;
}

int taau_live_process(struct taau_live *c, const void *src, size_t src_stride,
                      void *dst, size_t dst_stride, uint64_t frame_id)
{ return process_measured(c, src, src_stride, dst, dst_stride, frame_id, -1); }

int taau_live_process_present(struct taau_live *c, const void *src,
                              size_t src_stride, unsigned slot, uint64_t frame_id)
{
    struct taau_present_buffer buffer;
    if (taau_live_present_buffer(c, slot, &buffer)) return -1;
    if (!buffer.map || buffer.width != 1280u || buffer.stride != 5120u ||
        buffer.content_y > buffer.height || buffer.height - buffer.content_y < 720u ||
        buffer.size < (uint64_t)buffer.height * buffer.stride) {
        errno = EPROTO; return -1;
    }
    unsigned char *pixels = (unsigned char *)buffer.map +
        (size_t)buffer.content_y * buffer.stride;
    const int rc = process_measured(c, src, src_stride, pixels, buffer.stride,
                                    frame_id, (int)slot);
    const int saved = errno;
    if (c->present_active) {
        c->present_active = false;
        (void)c->present.end(c->present.opaque, slot, frame_id, -(saved ? saved : EIO));
    }
    errno = saved;
    return rc;
}

void taau_live_destroy(struct taau_live *c)
{
    if (!c) return;
    const int saved = errno;
    if (c->fd >= 0) (void)c->io.close(c->io.opaque, c->fd);
    free(c->source); free(c->output); free(c);
    errno = saved;
}
