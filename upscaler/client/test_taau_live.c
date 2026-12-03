#define _DEFAULT_SOURCE
/* SPDX-License-Identifier: GPL-2.0 */
#include "taau_live_test.h"
#include "../include/taau_geometry.h"
#define IW TAAU_INPUT_WIDTH
#define IH TAAU_INPUT_HEIGHT
#define OW TAAU_OUTPUT_WIDTH
#define OH TAAU_OUTPUT_HEIGHT
#include "../include/taau_frame_transport.h"
#include "../include/taau_transport.h"
#include "../driver/taau_frame_validate.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* A deterministic protocol peer, not a bilinear/temporal FPGA model. Its
 * recognizable output catches clients displaying input, CPU substitutes or
 * wrong output banks. Assertions independently enforce descriptor/ownership,
 * transfer guards, boundaries, row padding and exact uploaded input words.
 */
enum injection { CLEAN, CONFIG_FAIL, BAD_CONFIG, READ_FAIL, WRITE_EINTR,
    XFER_METADATA, XFER_HOST_GUARD, EXEC_EINTR, EXEC_METADATA,
    DDR_GUARD, DOWNLOAD_EINTR, RELEASE_EINTR, WRITE_MID_EINTR, WRITE_MID_TIMEOUT,
    XFER_CREATE_HOST_GUARD };
struct peer {
    unsigned char *memory, *source_allocation;
    size_t memory_size;
    struct taau_frame_config config;
    enum injection injection;
    uint32_t sequence, frame_sequence, bank;
    unsigned opens, closes, calls, transfers, writes, executes, releases;
    bool regular, configured, output_owned;
    bool sparse_source, packet_pages;
    uint32_t source_base;
    uint64_t frame_id;
    const unsigned char *expected;
    size_t expected_stride;
    uint32_t iw, ih, ow, oh, xfer_limit;
    uint32_t upload_base, upload_next, upload_bytes;
    size_t host_guard_byte;
};
static unsigned checks;
#define CHECK(x) do { ++checks; if (!(x)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x); abort(); } } while (0)

static int peer_open(void *opaque, const char *path, int flags)
{
    struct peer *p = opaque;
    ++p->opens;
    CHECK(!strcmp(path, "/dev/taau-test"));
    CHECK(flags == (O_RDWR | O_CLOEXEC));
    return 71;
}
static int peer_close(void *opaque, int fd)
{ struct peer *p = opaque; CHECK(fd == 71); ++p->closes; return 0; }
static int peer_stat(void *opaque, int fd, struct stat *st)
{
    struct peer *p = opaque;
    CHECK(fd == 71); memset(st, 0, sizeof *st);
    st->st_mode = p->regular ? S_IFREG : S_IFCHR;
    return 0;
}
static uint32_t word(const unsigned char *v)
{ return (uint32_t)v[0] | (uint32_t)v[1] << 8 | (uint32_t)v[2] << 16 | (uint32_t)v[3] << 24; }
static void put(unsigned char *v, uint32_t n)
{ for (unsigned i = 0; i < 4; ++i) v[i] = (unsigned char)(n >> (8u * i)); }
static uint32_t output_word(struct peer *p, uint32_t x, uint32_t y)
{
    const uint32_t sx = x * p->iw / p->ow, sy = y * p->ih / p->oh;
    return word(p->expected + (size_t)sy * p->expected_stride + (size_t)sx * 4u) ^
        (UINT32_C(0x13579bdf) + x * 13u + y * 103u + (uint32_t)p->frame_id);
}
static int peer_ioctl(void *opaque, int fd, unsigned long command, void *arg)
{
    struct peer *p = opaque;
    CHECK(fd == 71); ++p->calls;
    if (command == TAAU_FRAME_CONFIG) {
        CHECK(!p->configured);
        if (p->injection == CONFIG_FAIL) { errno = EBUSY; return -1; }
        const struct taau_frame_config *c = arg;
        CHECK(taau_frame_config_valid(c, UINT32_C(0x40000000)));
        p->config = *c; p->configured = true; p->bank = 1;
        for (unsigned i = 0; i < 6; ++i)
            CHECK((uint64_t)c->banks[i].base + c->banks[i].capacity < p->memory_size);
        if (p->injection == BAD_CONFIG) ((struct taau_frame_config *)arg)->reserved = 1;
        return 0;
    }
    CHECK(p->configured);
    if (command == TAAU_TRANSPORT_XFER) {
        struct taau_transport_xfer *x = arg;
        unsigned char *v = (void *)(uintptr_t)x->user_ptr;
        CHECK(!x->sequence && !x->tag && !x->reserved);
        CHECK(x->abi_version == 1 && x->direction <= 1);
        CHECK(x->bytes >= 32 && x->bytes <= p->xfer_limit && !(x->bytes & 31));
        CHECK(!(x->ddr_offset & 31));
        CHECK(p->packet_pages || (x->ddr_offset & 4095u) + x->bytes <= 4096u);
        CHECK((uint64_t)x->ddr_offset + x->bytes <= p->memory_size);
        CHECK(((uintptr_t)v & 31u) == 0);
        if (x->direction == TAAU_TRANSPORT_H2C) {
            CHECK(!p->output_owned);
            CHECK(taau_frame_write_allowed(&p->config, 0, p->bank,
                  x->ddr_offset, x->bytes, UINT32_C(0x40000000)));
            if (!p->upload_bytes) p->upload_base = p->upload_next = x->ddr_offset;
            CHECK(p->sparse_source ? x->ddr_offset >= p->upload_next : x->ddr_offset == p->upload_next);
            p->upload_next = x->ddr_offset + x->bytes; p->upload_bytes += x->bytes;
            ++p->writes;
            memcpy(p->memory + x->ddr_offset, v, x->bytes);
            if (p->injection == WRITE_EINTR) { errno = EINTR; return -1; }
            if (p->writes == 31 && (p->injection == WRITE_MID_EINTR ||
                                   p->injection == WRITE_MID_TIMEOUT)) {
                errno = p->injection == WRITE_MID_EINTR ? EINTR : ETIMEDOUT;
                return -1;
            }
        } else {
            if (p->injection == READ_FAIL ||
                (p->injection == DOWNLOAD_EINTR && p->output_owned)) {
                errno = p->injection == READ_FAIL ? EIO : EINTR; return -1;
            }
            memcpy(v, p->memory + x->ddr_offset, x->bytes);
        }
        ++p->transfers; x->sequence = ++p->sequence; x->tag = (uint16_t)x->sequence;
        if (p->injection == XFER_METADATA && p->writes) x->ddr_offset ^= 32u;
        if (p->injection == XFER_HOST_GUARD && p->writes) v[x->bytes] ^= 1u;
        if (p->injection == XFER_CREATE_HOST_GUARD) {
            const size_t guard_bytes = (p->xfer_limit > TAAU_TRANSPORT_MAX_BYTES ?
                TAAU_LIVE_MAX_XFER_BYTES : TAAU_TRANSPORT_MAX_BYTES) + 64u;
            CHECK(p->host_guard_byte < guard_bytes);
            CHECK(p->host_guard_byte < 32u || p->host_guard_byte >= 32u + x->bytes);
            (v - 32u)[p->host_guard_byte] ^= 1u;
        }
        return 0;
    }
    if (command == TAAU_FRAME_EXEC) {
        struct taau_frame_exec *e = arg;
        const struct taau_frame_descriptor *f = &e->frame;
        CHECK(!p->output_owned);
        CHECK(taau_frame_exec_valid(e, &p->config, UINT32_C(0x40000000),
                                  p->executes != 0, p->frame_id));
        CHECK(f->flags == TAAU_FRAME_FLAG_RESET);
        CHECK(f->previous_frame_id == UINT64_MAX);
        CHECK(!f->jitter_x && !f->jitter_y && !f->previous_jitter_x &&
              !f->previous_jitter_y && !f->history_weight && !f->depth_threshold);
        CHECK(f->input_width == p->iw && f->input_height == p->ih &&
              f->output_width == p->ow && f->output_height == p->oh);
        CHECK(!f->motion_base && !f->motion_stride && !f->reactive_base && !f->reactive_stride);
        CHECK(p->sparse_source ? p->source_base == f->color_base : p->upload_base == f->color_base);
        CHECK(p->sparse_source ? p->upload_bytes <= f->color_stride * p->ih :
              p->upload_bytes == f->color_stride * p->ih);
        for (uint32_t y = 0; y < p->ih; ++y) {
            const unsigned char *v = p->memory + f->color_base + y * f->color_stride;
            CHECK(!memcmp(v, p->expected + (size_t)y * p->expected_stride, (size_t)p->iw * 4));
            for (uint32_t b = p->iw * 4; b < f->color_stride; ++b) CHECK(!v[b]);
        }
        ++p->executes; p->output_owned = true; p->frame_id = f->frame_id;
        if (p->injection == EXEC_EINTR) { errno = EINTR; return -1; }
        const struct taau_frame_bank *b = &p->config.banks[4 + p->bank];
        for (uint32_t y = 0; y < p->oh; ++y)
            for (uint32_t x = 0; x < p->ow; ++x)
                put(p->memory + b->base + y * b->stride + x * 4, output_word(p, x, y));
        e->sequence = ++p->frame_sequence; e->output_base = b->base;
        e->output_stride = b->stride; e->output_bytes = b->stride * p->oh;
        e->pixels = p->ow * p->oh; e->bank_flags = p->bank;
        if (p->injection == EXEC_METADATA) e->bank_flags |= 2;
        if (p->injection == DDR_GUARD) p->memory[b->base + b->capacity] ^= 1;
        return 0;
    }
    CHECK(command == TAAU_FRAME_RELEASE);
    const struct taau_frame_release *r = arg;
    CHECK(p->output_owned && r->abi_version == 1 &&
          r->sequence == p->frame_sequence && r->frame_id == p->frame_id);
    ++p->releases;
    if (p->injection == RELEASE_EINTR) { errno = EINTR; return -1; }
    p->output_owned = false; p->bank ^= 1u;
    p->upload_bytes = 0;
    return 0;
}
static void peer_init(struct peer *p, enum injection injection,
                       uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh)
{
    memset(p, 0, sizeof *p); p->injection = injection;
    p->memory_size = 32u * 1024u * 1024u;
    p->memory = malloc(p->memory_size); CHECK(p->memory);
    memset(p->memory, 0xa5, p->memory_size);
    p->iw = iw; p->ih = ih; p->ow = ow; p->oh = oh;
    p->xfer_limit = TAAU_TRANSPORT_MAX_BYTES;
}
static struct taau_live_io ops(struct peer *p)
{ return (struct taau_live_io){p, peer_open, peer_close, peer_stat, peer_ioctl}; }
static struct taau_live *create(struct peer *p)
{
    struct taau_live *c = NULL; const struct taau_live_io io = ops(p);
    CHECK(!taau_live_create_with_io_limit(&c, "/dev/taau-test", p->iw, p->ih,
                                         p->ow, p->oh, &io, p->xfer_limit));
    CHECK(c && p->opens == 1 && p->transfers == 14);
    return c;
}
static unsigned char *source(struct peer *p, bool tight)
{
    p->expected_stride = (size_t)p->iw * 4 + (tight ? 0u : 17u);
    p->source_allocation = malloc(p->expected_stride * p->ih + 128u);
    CHECK(p->source_allocation);
    memset(p->source_allocation, 0xed, p->expected_stride * p->ih + 128u);
    unsigned char *v = p->source_allocation + 64u;
    memset(v, 0xed, p->expected_stride * p->ih);
    for (uint32_t y = 0; y < p->ih; ++y)
        for (uint32_t x = 0; x < p->iw; ++x)
            put(v + (size_t)y * p->expected_stride + (size_t)x * 4,
                UINT32_C(0x00acb101) + x * 273u + y * 717u);
    p->expected = v; return v;
}
static void happy(uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                   uint32_t limit, bool tight)
{
    struct peer p; peer_init(&p, CLEAN, iw, ih, ow, oh);
    p.xfer_limit = limit;
    struct taau_live *c = create(&p); unsigned char *src = source(&p, tight);
    const size_t source_bytes = p.expected_stride * ih;
    unsigned char *source_copy = malloc(source_bytes); CHECK(source_copy);
    const size_t stride = (size_t)ow * 4 + 23, bytes = stride * oh;
    unsigned char *dst = malloc(bytes); CHECK(dst); memset(dst, 0x39, bytes);
    for (unsigned frame = 0; frame < 3; ++frame) {
        if (frame) {
            p.sparse_source = true;
            p.source_base = p.upload_base;
        }
        const unsigned writes_before = p.writes;
        const uint64_t id = UINT64_C(0x100000000) + frame;
        /* Reuse the client with different visible pixels and caller padding.
         * A stale packed plane or full-stride copy must be detected. */
        for (uint32_t y = 0; y < ih; ++y) {
            put(src + (size_t)y * p.expected_stride,
                UINT32_C(0x00123456) + frame * 37u + y * 13u);
            memset(src + (size_t)y * p.expected_stride + (size_t)iw * 4u,
                   (int)(0xd0u + frame), p.expected_stride - (size_t)iw * 4u);
        }
        memcpy(source_copy, src, source_bytes);
        CHECK(!taau_live_process(c, src, p.expected_stride, dst, stride, id));
        /* Exact public fixed-HD contract, including the existing source-base
         * page offset: whole-plane chunks remove per-row short commands. */
        CHECK(p.writes - writes_before ==
              (frame == 0u ? (limit == 960u ? 1125u : 901u) : IH));
        CHECK(!memcmp(src, source_copy, source_bytes));
        for (size_t i = 0; i < 64u; ++i) {
            CHECK(p.source_allocation[i] == 0xed);
            CHECK(src[source_bytes + i] == 0xed);
        }
        CHECK(!p.output_owned && p.releases == frame + 1);
        for (uint32_t y = 0; y < oh; ++y) {
            for (uint32_t x = 0; x < ow; ++x)
                CHECK(word(dst + (size_t)y * stride + (size_t)x * 4) == output_word(&p, x, y));
            for (size_t i = (size_t)ow * 4; i < stride; ++i) CHECK(dst[(size_t)y * stride + i] == 0x39);
        }
    }
    const unsigned calls = p.calls;
    CHECK(taau_live_process(c, src, p.expected_stride, dst, stride, p.frame_id) == -1 && errno == EINVAL);
    CHECK(taau_live_process(c, src, p.expected_stride, src, stride, p.frame_id + 1) == -1 && errno == EINVAL);
    CHECK(taau_live_process(c, src, 1, dst, stride, p.frame_id + 1) == -1 && errno == EINVAL);
    CHECK(p.calls == calls);
    taau_live_destroy(c); CHECK(p.closes == 1);
    free(p.source_allocation); free(source_copy); free(dst); free(p.memory);
}
static void failing(enum injection injection, int expected_errno)
{
    struct peer p; peer_init(&p, injection, IW, IH, OW, OH);
    struct taau_live *c = create(&p); unsigned char *src = source(&p, false);
    unsigned char dst[OW * OH * 4]; memset(dst, 0x39, sizeof dst);
    CHECK(taau_live_process(c, src, p.expected_stride, dst, OW * 4, 1) == -1);
    CHECK(errno == expected_errno);
    for (size_t i = 0; i < sizeof dst; ++i) CHECK(dst[i] == 0x39);
    const unsigned calls = p.calls;
    CHECK(taau_live_process(c, src, p.expected_stride, dst, OW * 4, 2) == -1 && errno == expected_errno);
    CHECK(p.calls == calls); /* no retry, new epoch, release or reset */
    CHECK(p.releases == (injection == RELEASE_EINTR ? 1u : 0u));
    if (injection == WRITE_MID_EINTR || injection == WRITE_MID_TIMEOUT)
        CHECK(p.writes == 31 && !p.executes);
    taau_live_destroy(c); CHECK(p.calls == calls && p.closes == 1);
    free(p.source_allocation); free(p.memory);
}
static void host_guard_lanes(void)
{
    struct peer p; peer_init(&p, CLEAN, IW, IH, OW, OH);
    const struct peer clean = p;
    const uint32_t limits[] = {32u, 64u, 960u, 1024u,
                              TAAU_LIVE_READ_BATCH_XFER_BYTES, TAAU_LIVE_BULK_XFER_BYTES};
    for (size_t j = 0; j < sizeof limits / sizeof *limits; ++j) {
        const uint32_t limit = limits[j];
        const size_t count = limit < 64u ? limit : 64u;
        const size_t allocation = (limit > TAAU_TRANSPORT_MAX_BYTES ?
            TAAU_LIVE_MAX_XFER_BYTES : TAAU_TRANSPORT_MAX_BYTES) + 64u;
        const size_t suffix = 32u + count;
        const size_t blocks[] = {0u, suffix,
            suffix + ((allocation - suffix) / 64u) * 32u, allocation - 32u};
        for (size_t block = 0; block < sizeof blocks / sizeof *blocks; ++block)
            for (size_t lane = 0; lane < 32u; ++lane) {
                p = clean;
                p.xfer_limit = limit;
                p.injection = XFER_CREATE_HOST_GUARD;
                p.host_guard_byte = blocks[block] + lane;
                const struct taau_live_io io = ops(&p);
                struct taau_live *c = NULL;
                const int result = limit == TAAU_LIVE_READ_BATCH_XFER_BYTES ?
                    taau_live_create_with_packet_io_limit(&c, "/dev/taau-test",
                        IW, IH, OW, OH, &io, limit) :
                    taau_live_create_with_io_limit(&c, "/dev/taau-test",
                        IW, IH, OW, OH, &io, limit);
                CHECK(result == -1 && errno == EOVERFLOW);
                CHECK(!c && p.closes == 1 && p.transfers == 1 &&
                      !p.writes && !p.executes && !p.releases);
            }
    }
    free(p.memory);
}
static void guard_diagnostic(void)
{
    struct peer p; peer_init(&p, DDR_GUARD, IW, IH, OW, OH);
    struct taau_live *c = create(&p);
    unsigned char *src = source(&p, false);
    const size_t bytes = (size_t)OW * OH * 4u;
    unsigned char *dst = malloc(bytes); CHECK(dst);
    memset(dst, 0x39, bytes);
    FILE *log = tmpfile(); CHECK(log);
    CHECK(!fflush(stderr));
    const int stderr_copy = dup(STDERR_FILENO); CHECK(stderr_copy >= 0);
    CHECK(dup2(fileno(log), STDERR_FILENO) >= 0);
    const uint64_t id = UINT64_C(0x123456789abcdef0);
    CHECK(taau_live_process(c, src, p.expected_stride, dst, OW * 4u, id) == -1 && errno == EILSEQ);
    const unsigned calls = p.calls;
    CHECK(taau_live_process(c, src, p.expected_stride, dst, OW * 4u, id + 1u) == -1 && errno == EILSEQ);
    CHECK(p.calls == calls && !p.releases);
    taau_live_destroy(c);
    CHECK(p.calls == calls && p.closes == 1);
    CHECK(dup2(stderr_copy, STDERR_FILENO) >= 0);
    CHECK(!close(stderr_copy));
    for (size_t i = 0; i < bytes; ++i) CHECK(dst[i] == 0x39);
    rewind(log);
    char actual[1024] = {0};
    const size_t count = fread(actual, 1, sizeof actual - 1u, log);
    CHECK(count && count < sizeof actual - 1u && !ferror(log) && feof(log));
    CHECK(!fclose(log));
    char expected_hex[129], actual_hex[129];
    for (unsigned i = 0; i < 64u; ++i)
        (void)snprintf(expected_hex + i * 2u, 3u, "%02x", 0xa5u);
    memcpy(actual_hex, expected_hex, sizeof actual_hex);
    actual_hex[1] = '4';
    char expected[1024];
    const int length = snprintf(expected, sizeof expected,
        "TAAU_GUARD_FAILURE {\"schema\":\"groad-taau-guard-failure-v1\","
        "\"frame_id\":\"0x%016" PRIx64 "\",\"transport_sequence\":%" PRIu32 ","
        "\"completed_frame_sequence\":0,\"pending_frame_sequence\":1,"
        "\"bank\":1,\"region\":5,\"side\":1,\"ddr_address\":\"0x%08" PRIx32 "\","
        "\"bytes\":64,\"first_bad_byte\":0,\"expected_hex\":\"%s\",\"actual_hex\":\"%s\"}\n",
        id, p.sequence, p.config.banks[5].base + p.config.banks[5].capacity,
        expected_hex, actual_hex);
    CHECK(length > 0 && (size_t)length < sizeof expected);
    CHECK(!strcmp(actual, expected));
    free(p.source_allocation); free(dst); free(p.memory);
}
static void create_failures(void)
{
    {
        struct peer p; peer_init(&p,CLEAN,IW,IH,OW,OH);struct taau_live *c=NULL;
        const struct taau_live_io io=ops(&p);CHECK(!setenv("GROAD_TANG_HW_PROFILE","1",1));
        CHECK(taau_live_create_with_io(&c,"/dev/taau-test",IW,IH,OW,OH,&io)==-1&&errno==ENOTSUP);
        CHECK(!c&&!p.opens&&!p.calls);CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));free(p.memory);
    }
    const enum injection failures[] = {CONFIG_FAIL, BAD_CONFIG, READ_FAIL};
    for (size_t i = 0; i < sizeof failures / sizeof *failures; ++i) {
        struct peer p; peer_init(&p, failures[i], IW, IH, OW, OH);
        struct taau_live *c = (void *)1; const struct taau_live_io io = ops(&p);
        CHECK(taau_live_create_with_io(&c, "/dev/taau-test", IW, IH, OW, OH, &io) == -1);
        CHECK(!c && p.closes == 1 && !p.executes && !p.writes && !p.releases);
        free(p.memory);
    }
    struct peer p; peer_init(&p, CLEAN, IW, IH, OW, OH);
    p.regular = true; const struct taau_live_io io = ops(&p); struct taau_live *c;
    CHECK(taau_live_create_with_io(&c, "/dev/taau-test", IW, IH, OW, OH, &io) == -1 && errno == ENODEV);
    CHECK(!p.calls && p.closes == 1);
    p.opens = p.closes = 0;
    CHECK(taau_live_create_with_io(&c, "/dev/taau-test", 0, 5, 17, 13, &io) == -1 && errno == EINVAL);
    CHECK(taau_live_create_with_io(&c, "relative", IW, IH, OW, OH, &io) == -1 && errno == EINVAL);
    CHECK(taau_live_create_with_io(&c, "/dev/taau-test", 8192, 8192, 17, 13, &io) == -1 && errno == EINVAL);
    const uint32_t bad[][4] = {{640,360,1600,900},{640,360,1920,1080},
        {1280,720,1280,720},{640,359,1280,720},{640,360,1280,721},{320,180,640,360}};
    for (size_t i = 0; i < sizeof bad / sizeof bad[0]; ++i) {
        CHECK(taau_live_create_with_io(&c, "/dev/taau-test", bad[i][0], bad[i][1],
              bad[i][2], bad[i][3], &io) == -1 && errno == EINVAL);
        CHECK(!c && !p.opens);
    }
    CHECK(!p.opens);
    /* The new private mailbox capacity must not widen the public kernel
     * transport: its UAPI continues to admit at most1024B at a time. */
    CHECK(taau_live_create_with_io_limit(&c, "/dev/taau-test", IW, IH, OW, OH,
          &io, TAAU_LIVE_READ_BATCH_XFER_BYTES) == -1 && errno == EINVAL);
    CHECK(!c && !p.opens);
    free(p.memory);
}
int main(void)
{
    CHECK(!unsetenv("GROAD_TANG_PROFILE"));CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));
    happy(IW, IH, OW, OH, 1024u, false);
    happy(IW, IH, OW, OH, 960u, false);
    happy(IW, IH, OW, OH, 960u, true);
    create_failures();
    failing(WRITE_EINTR, EINTR); failing(XFER_METADATA, EPROTO);
    failing(XFER_HOST_GUARD, EOVERFLOW); failing(EXEC_EINTR, EINTR);
    failing(EXEC_METADATA, EPROTO); failing(DDR_GUARD, EILSEQ);
    failing(DOWNLOAD_EINTR, EINTR); failing(RELEASE_EINTR, EINTR);
    failing(WRITE_MID_EINTR, EINTR); failing(WRITE_MID_TIMEOUT, ETIMEDOUT);
    host_guard_lanes();
    guard_diagnostic();
    taau_live_destroy(NULL);
    printf("PASS taau_live protocol peer: %u checks; spatial flags, complete real-readback propagation, banking, row padding, 4KiB boundaries, guard corruption, sticky errors and no ioctl retry/reset. No hardware executed.\n", checks);
    return 0;
}
