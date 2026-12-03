/* SPDX-License-Identifier: GPL-2.0 */
/* Software-only scheduling model. It deliberately keeps card RAM, incoming
 * H2C completion, and outgoing C2H snapshot independent. Timing constants are
 * injected test schedules, not measurements or guarantees of a real image.
 * The qualified schedule explicitly assumes an ordered BAR read flushes
 * earlier doorbell acceptance. Its default 40ns header-to-RAM tail is based
 * on the separately preserved 3420 mapped simulation, not a universal bound.
 * --unsupported-contract deliberately removes that acceptance premise. */
#define _DEFAULT_SOURCE
#include "taau_native_dma_test.h"
#include "../vendor/gowin_pcie_demo/include/gowin_pcie_bar_drv_uapi.h"
#include "../vendor/gowin_pcie_demo/include/gowin_native_dma_uapi.h"
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#define ALLOCATION 16384u
#define OFFSET 1024u
#define IDLE UINT32_C(0xc0000000)
#define TICK_NS INT64_C(10000)
static unsigned checks;
static bool use_h2c_bundle;
#define CHECK(x) do { ++checks; if (!(x)) { \
    fprintf(stderr, "line %d: %s\n", __LINE__, #x); exit(1); } } while (0)

enum injection { NORMAL, POSTED_ACCEPTANCE, STALLED_H2C, PAUSE_EINTR,
    READ_ERROR, CONFIRM_READ_ERROR, READ_ALL_ONES, SUBMIT_RETURN_ERROR,
    SUBMIT_RETURN_CHANGED, SUBMIT_FLAGS_CHANGED, SUBMIT_FLUSH_DEADLINE,
    SUBMIT_FLUSH_CLOCK_BACKWARD, BUNDLE_CHANGED, BUNDLE_COPY_ERROR, BUNDLE_DEADLINE };
struct model {
    _Alignas(16384) unsigned char host[2][ALLOCATION];
    unsigned char card[ALLOCATION];
    uint32_t descriptor[2][4];
    uint64_t dma[2];
    unsigned selected, doorbells[2], maps, unmaps, releases, aborts, quiesces;
    unsigned closes, reads, post_abort_reads, stale_idle_reads, early_c2h;
    unsigned header_idle_before_ram_reads, ordered_acceptance_flushes;
    unsigned ioctl_calls, batch_submits, batch_flushes;
    unsigned h2c_bundles, h2c_bundle_samples;
    bool h2c_bundle;
    unsigned native_max_bytes, pre_c2h_status_reads, pre_c2h_idle_reads;
    bool immediate, without_submit, in_submit_flush;
    unsigned char first_snapshot;
    enum injection inject;
    int64_t now, accept_at, header_at, write_at, c2h_at, tail_ns;
    int64_t c2h_posted_at, c2h_completed_at, h2c_written_at;
    bool h2c_posted, h2c_accepted, header_complete, ram_written;
    bool c2h_posted, c2h_complete, interrupted, ordered_flush, batch;
    uint32_t last_status[2];
};

static void advance(struct model *m, int64_t delta)
{
    m->now += delta;
    if (m->h2c_posted && !m->h2c_accepted && m->now >= m->accept_at)
        m->h2c_accepted = true;
    if (m->h2c_accepted && m->inject != STALLED_H2C) {
        if (m->now >= m->header_at) m->header_complete = true;
        if (!m->ram_written && m->now >= m->write_at) {
            const size_t bytes = (size_t)m->descriptor[0][2] * 4u;
            memcpy(m->card + OFFSET, m->host[0] + OFFSET, bytes);
            m->ram_written = true;
            m->h2c_written_at = m->now;
        }
    }
    if (m->c2h_posted && !m->c2h_complete && m->now >= m->c2h_at) {
        /* This snapshot cannot be repaired by a later H2C completion. */
        const size_t bytes = (size_t)m->descriptor[1][2] * 4u;
        for (size_t i = 0; i < bytes; ++i)
            m->host[1][OFFSET + i] = (unsigned char)(m->card[OFFSET + i] ^ 255u);
        m->first_snapshot = m->host[1][OFFSET];
        m->c2h_complete = true;
        m->c2h_completed_at = m->now;
    }
}
static uint32_t status(struct model *m, unsigned channel)
{
    if (channel)
        return m->c2h_posted && !m->c2h_complete ? UINT32_C(0x40000000) : IDLE;
    /* Pool tracks accepted outstanding CPLDs, not whether C2H drained RAM.
     * Optional delayed posted acceptance makes initial IDLE stale. Optional
     * tail_ns lets header completion precede final RAM writes. */
    if (m->h2c_posted && !m->h2c_accepted) ++m->stale_idle_reads;
    if (m->header_complete && !m->ram_written) ++m->header_idle_before_ram_reads;
    return m->h2c_accepted && !m->header_complete ? UINT32_C(0x40000000) : IDLE;
}
static int model_open(void *v, const char *path, int flags)
{
    (void)v; CHECK(!strcmp(path, "/dev/model-independent-native"));
    CHECK(flags == (O_RDWR | O_CLOEXEC)); return 91;
}
static int model_close(void *v, int fd)
{ struct model *m = v; CHECK(fd == 91); ++m->closes; return 0; }
static int model_stat(void *v, int fd, struct stat *s)
{ (void)v; CHECK(fd == 91); memset(s, 0, sizeof *s); s->st_mode = S_IFCHR; return 0; }
static int model_register_ioctl(void *v, int fd, unsigned long command, void *arg)
{
    struct model *m = v;
    struct gowin_iotcl_param *p = arg;
    CHECK(fd == 91); advance(m, TICK_NS);
    if (command == GOWIN_NATIVE_DMA_CAPS) { errno = ENOTTY; return -1; }
    if (command == GOWIN_ABORT) {
        ++m->aborts;
        return 0;
    }
    if (command == GOWIN_QUIESCE) { ++m->quiesces; return 0; }
    CHECK(p != NULL);
    if (command == GOWIN_CONFIG_READ_DWORD) {
        p->cfg_dword = p->cfg_where == 0 ? UINT32_C(0x110022c2) :
            p->cfg_where == 0x80 ? 0x10u : 0x2910u;
        return 0;
    }
    if (command == GOWIN_REQUEST_DMA_MEM) {
        CHECK(p->dma_idx >= 0 && p->dma_idx < 2);
        CHECK(p->dma_size == ALLOCATION);
        p->dma_handle = m->dma[(unsigned)p->dma_idx]; p->dma_addr = NULL;
        return 0;
    }
    if (command == GOWIN_SWITCH_BAR_OR_MEM) {
        CHECK(p->dma_select == 1 && p->index >= 0 && p->index < 2);
        m->selected = (unsigned)p->index; return 0;
    }
    if (command == GOWIN_RELEASE_DMA_MEM) { ++m->releases; return 0; }
    CHECK(command == GOWIN_BAR_READ_DWORD || command == GOWIN_BAR_WRITE_DWORD);
    CHECK(p->bar_idx == 0 && p->bar_type == 2);
    const uint32_t off = p->bar_offset;
    if (command == GOWIN_BAR_READ_DWORD) {
        ++m->reads; if (m->aborts) ++m->post_abort_reads;
        if (off == 0) { p->bar_dword = 3; return 0; }
        CHECK(off == 0x114 || off == 0x214);
        if (m->h2c_posted && m->inject == READ_ERROR) { errno = ENODEV; return -1; }
        if (m->h2c_posted && m->inject == READ_ALL_ONES) {
            p->bar_dword = UINT32_MAX; return 0;
        }
        if (m->h2c_posted && !m->h2c_accepted && m->ordered_flush) {
            /* This is an explicit ordering contract in this schedule. It
             * accepts the command, never completes H2C or populates card RAM. */
            ++m->ordered_acceptance_flushes;
            m->accept_at = m->now;
            m->header_at = m->now + 80 * TICK_NS;
            m->write_at = m->header_at + m->tail_ns;
            advance(m, 0);
        }
        if (m->h2c_posted && m->header_complete &&
            m->inject == CONFIRM_READ_ERROR) { errno = ENODEV; return -1; }
        const unsigned channel = off == 0x214;
        p->bar_dword = status(m, channel); m->last_status[channel] = p->bar_dword;
        if(!channel && m->h2c_posted && !m->c2h_posted && !m->in_submit_flush){
            ++m->pre_c2h_status_reads;
            if((p->bar_dword&IDLE)==IDLE)++m->pre_c2h_idle_reads;
        }
        return 0;
    }
    if (off < 0x100) { CHECK(off == 0 || off == 8 || off == 0x20); return 0; }
    const unsigned channel = off >= 0x200;
    const unsigned index = (off - (channel ? 0x200u : 0x100u)) / 4u;
    CHECK(index < 4); m->descriptor[channel][index] = p->bar_dword;
    if (index != 3) return 0;
    ++m->doorbells[channel];
    const uint64_t address = (uint64_t)m->descriptor[channel][0] |
        ((uint64_t)m->descriptor[channel][1] << 32);
    CHECK(address == m->dma[channel] + OFFSET);
    CHECK(m->descriptor[channel][2]>=8u && m->descriptor[channel][2]<=TAAU_NATIVE_DMA_MAX_BYTES/4u &&
          !(m->descriptor[channel][2]&7u));
    CHECK(p->bar_dword >= 16 && p->bar_dword <= 31);
    if (!channel) {
        m->h2c_posted = true;
        m->accept_at = m->now + (m->inject == POSTED_ACCEPTANCE ? 20 * TICK_NS : 0);
        m->header_at = m->accept_at + 80 * TICK_NS;
        m->write_at = m->header_at + m->tail_ns;
        if(m->immediate)m->accept_at=m->header_at=m->write_at=m->now;
        advance(m, 0);
    } else {
        m->c2h_posted = true; m->c2h_posted_at = m->now;
        if (m->h2c_posted && !m->ram_written) ++m->early_c2h;
        m->c2h_at = m->now + 2 * TICK_NS;
    }
    return 0;
}
static int model_ioctl(void *v, int fd, unsigned long command, void *arg)
{
    struct model *m = v;
    ++m->ioctl_calls;
    if (command == GOWIN_NATIVE_DMA_STREAM_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)arg)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if (command == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)arg)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if (command == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)arg)[i] == 0);
        if (!m->h2c_bundle) { errno = ENOTTY; return -1; }
        struct gowin_native_dma_h2c_status_caps *p = arg;
        *p = (struct gowin_native_dma_h2c_status_caps){1, GOWIN_NATIVE_DMA_F_H2C_STATUS_BUNDLE, 2, 0};
        return 0;
    }
    if (command == GOWIN_NATIVE_DMA_H2C_STATUS_READ) {
        struct gowin_native_dma_h2c_status_read *p = arg;
        CHECK(m->h2c_bundle && p->version == 1 && p->read_count >= 1 && p->read_count <= 2);
        CHECK(!p->status[0] && !p->status[1] && !p->reserved[0] && !p->reserved[1]);
        CHECK(p->remaining_ns && p->remaining_ns <= GOWIN_NATIVE_DMA_H2C_STATUS_MAX_NS);
        ++m->h2c_bundles;
        const int64_t deadline = m->now + (int64_t)p->remaining_ns;
        for (unsigned i = 0; i < p->read_count; ++i) {
            if (m->now >= deadline) { errno = ETIMEDOUT; return -1; }
            struct gowin_iotcl_param word = {.bar_idx=0, .bar_type=2, .bar_offset=0x114};
            if (model_register_ioctl(m, fd, GOWIN_BAR_READ_DWORD, &word)) return -1;
            ++m->h2c_bundle_samples;
            if (word.bar_dword == UINT32_MAX) { errno = EIO; return -1; }
            p->status[i] = word.bar_dword;
            if (m->now >= deadline) { errno = ETIMEDOUT; return -1; }
        }
        if (m->inject == BUNDLE_CHANGED) p->read_count ^= 3u;
        if (m->inject == BUNDLE_COPY_ERROR) { errno = EFAULT; return -1; }
        if (m->inject == BUNDLE_DEADLINE) { m->now = deadline; errno = ETIMEDOUT; return -1; }
        return 0;
    }
    if (command == GOWIN_NATIVE_DMA_CAPS && m->batch) {
        struct gowin_native_dma_caps *p = arg;
        CHECK(p && !p->version && !p->features && !p->max_bytes && !p->reserved);
        p->version = GOWIN_NATIVE_DMA_VERSION;
        p->features = m->without_submit?0u:GOWIN_NATIVE_DMA_F_SUBMIT;
        p->max_bytes = m->native_max_bytes;
        return 0;
    }
    if (command == GOWIN_NATIVE_DMA_SUBMIT) {
        struct gowin_native_dma_submit *p = arg;
        CHECK(m->batch && !m->without_submit && p && p->version == GOWIN_NATIVE_DMA_VERSION);
        CHECK(p->channel <= 1u && p->bytes >= 32u && !(p->bytes & 31u));
        CHECK(p->bytes <= m->native_max_bytes);
        CHECK(!p->status && !(p->flags & ~GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH));
        ++m->batch_submits;
        const uint32_t base = p->channel ? 0x200u : 0x100u;
        const uint32_t values[] = {(uint32_t)p->address, (uint32_t)(p->address >> 32),
                                  p->bytes / 4u, p->tag};
        for (unsigned i = 0; i < 4; ++i) {
            struct gowin_iotcl_param word = {0};
            word.bar_idx = 0; word.bar_type = 2;
            word.bar_offset = base + i * 4u; word.bar_dword = values[i];
            if (model_register_ioctl(m, fd, GOWIN_BAR_WRITE_DWORD, &word)) return -1;
        }
        if (p->flags & GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH) {
            struct gowin_iotcl_param status = {0};
            ++m->batch_flushes;
            status.bar_idx = 0; status.bar_type = 2; status.bar_offset = base + 0x14u;
            m->in_submit_flush=true;
            const int result=model_register_ioctl(m, fd, GOWIN_BAR_READ_DWORD, &status);
            m->in_submit_flush=false;
            if(result)return -1;
            p->status = status.bar_dword;
            if(m->inject==SUBMIT_FLUSH_DEADLINE)m->now+=INT64_C(10000000);
            if(m->inject==SUBMIT_FLUSH_CLOCK_BACKWARD)m->now=-TICK_NS;
        }
        /* These failures follow the descriptor doorbell for either batch
         * flag setting, including a submission with a separate posting flush. */
        if (m->inject == SUBMIT_RETURN_ERROR) { errno = EFAULT; return -1; }
        if (m->inject == SUBMIT_RETURN_CHANGED) p->address ^= 32u;
        if (m->inject == SUBMIT_FLAGS_CHANGED) p->flags ^= GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH;
        return 0;
    }
    return model_register_ioctl(m, fd, command, arg);
}
static void *model_map(void *v, size_t bytes, int fd)
{ struct model *m = v; CHECK(fd == 91 && bytes == ALLOCATION); ++m->maps; return m->host[m->selected]; }
static int model_unmap(void *v, void *p, size_t bytes)
{ struct model *m = v; CHECK(bytes == ALLOCATION && (p == m->host[0] || p == m->host[1])); ++m->unmaps; return 0; }
static int64_t model_now(void *v)
{ struct model *m = v; advance(m, TICK_NS); return m->now; }
static int model_pause(void *v)
{
    struct model *m = v; advance(m, 10 * TICK_NS);
    if (m->inject == PAUSE_EINTR && !m->interrupted) {
        m->interrupted = true; errno = EINTR; return -1;
    }
    return 0;
}
static struct taau_native_dma *create(struct model *m)
{
    if(!m->native_max_bytes)m->native_max_bytes=GOWIN_NATIVE_DMA_MAX_BYTES;
    m->h2c_bundle = use_h2c_bundle;
    m->dma[0] = UINT64_C(0x100000000); m->dma[1] = UINT64_C(0x100004000);
    const struct taau_native_dma_io io = {m, model_open, model_close, model_stat,
        model_ioctl, model_map, model_unmap, model_now, model_pause};
    struct taau_native_dma *d = NULL;
    const int result=taau_native_dma_open_with_io(&d, "/dev/model-independent-native", 10, &io);
    if(m->batch && m->native_max_bytes>GOWIN_NATIVE_DMA_MAX_BYTES){
        CHECK(result==-1 && !d && errno==EPROTO);
        return NULL;
    }
    CHECK(!result);
    return d;
}
static void run(size_t bytes, enum injection inject, int64_t tail_ns,
                bool baseline, bool unsupported, bool counterexample, bool batch)
{
    struct model m = {.inject = inject, .tail_ns = tail_ns,
                      .ordered_flush = !unsupported, .batch = batch};
    struct taau_native_dma *d = create(&m);
    unsigned char request[TAAU_NATIVE_DMA_MAX_BYTES];
    for (size_t i = 0; i < bytes; ++i)
        request[i] = (unsigned char)(i * 37u + 5u);
    const int result = taau_native_dma_echo(d, request, bytes);
    const int error = result ? errno : 0;
    const bool ordinary = inject == NORMAL || inject == POSTED_ACCEPTANCE;
    const int expected_error = ordinary ? ETIMEDOUT : inject == PAUSE_EINTR ? EINTR :
        inject == READ_ERROR || inject == CONFIRM_READ_ERROR ? ENODEV :
        inject == READ_ALL_ONES || inject == SUBMIT_FLUSH_CLOCK_BACKWARD ? EIO :
        inject == SUBMIT_RETURN_ERROR || inject == BUNDLE_COPY_ERROR ? EFAULT :
        inject == SUBMIT_RETURN_CHANGED || inject == SUBMIT_FLAGS_CHANGED || inject == BUNDLE_CHANGED ? EPROTO : ETIMEDOUT;
    printf("ORDERING {\"bytes\":%zu,\"schedule\":%u,\"baseline_expectation\":%s,"
        "\"contract\":\"%s\",\"ordered_acceptance_flush_enabled\":%s,\"unsupported_counterexample\":%s,"
        "\"tail_ns\":%" PRId64 ",\"result\":%d,\"errno\":%d,"
        "\"h2c_doorbells\":%u,\"c2h_doorbells\":%u,\"early_c2h\":%u,"
        "\"stale_initial_idle_reads\":%u,\"header_idle_before_ram_reads\":%u,"
        "\"ordered_acceptance_flushes\":%u,\"rx_first\":%u,"
        "\"c2h_posted_ns\":%" PRId64 ",\"c2h_completed_ns\":%" PRId64 ","
        "\"h2c_written_ns\":%" PRId64 ",\"last_h2c_status\":%u,"
        "\"last_c2h_status\":%u,\"batch\":%s,\"ioctls\":%u,"
        "\"batch_submits\":%u,\"batch_flushes\":%u}\n", bytes, (unsigned)inject,
        baseline ? "true" : "false", unsupported || tail_ns != 40 ?
        "unsupported-acceptance-or-tail" : "ordered-BAR-flushes-acceptance-and-bounded-RAM-tail",
        unsupported ? "false" : "true", counterexample ? "true" : "false", tail_ns, result, error,
        m.doorbells[0], m.doorbells[1], m.early_c2h, m.stale_idle_reads,
        m.header_idle_before_ram_reads, m.ordered_acceptance_flushes,
        m.first_snapshot, m.c2h_posted_at, m.c2h_completed_at, m.h2c_written_at,
        m.last_status[0], m.last_status[1], batch ? "true" : "false", m.ioctl_calls,
        m.batch_submits, m.batch_flushes);
    CHECK(m.doorbells[0] == 1);
    if (ordinary && !baseline && !counterexample) {
        CHECK(!result); CHECK(m.doorbells[1] == 1 && !m.early_c2h);
        CHECK(m.ram_written && m.c2h_posted_at >= m.h2c_written_at);
        for (size_t i = 0; i < bytes; ++i)
            CHECK(m.host[1][OFFSET + i] == (unsigned char)(request[i] ^ 255u));
        CHECK(!taau_native_dma_close(d));
        CHECK(!m.aborts && m.quiesces == 1 && m.releases == 2);
    } else {
        CHECK(result == -1 && error == expected_error && m.aborts == 1);
        if (ordinary) {
            CHECK(m.doorbells[1] == 1 && m.early_c2h == 1);
            CHECK(m.ram_written && m.c2h_completed_at < m.h2c_written_at);
            CHECK(m.last_status[0] == IDLE && m.last_status[1] == IDLE);
            for (size_t i = 0; i < bytes; ++i) CHECK(m.host[1][OFFSET + i] == 255u);
        } else if (!baseline) CHECK(m.doorbells[1] == 0);
        const unsigned before = m.reads;
        CHECK(taau_native_dma_echo(d, request, bytes) == -1 && errno == error);
        CHECK(m.reads == before && m.aborts == 1);
        CHECK(taau_native_dma_close(d) == -1 && errno == error);
        CHECK(!m.quiesces && !m.releases && !m.post_abort_reads);
    }
    CHECK(m.maps == 2 && m.unmaps == 2 && m.closes == 1);
}
static int accept_receive(void *opaque, const unsigned char *packet, size_t bytes)
{ return !memcmp(opaque, packet, bytes); }
static void receive_only(size_t bytes)
{
    struct model m = {.ordered_flush = true};
    struct taau_native_dma *d = create(&m);
    unsigned char expected[TAAU_NATIVE_DMA_MAX_BYTES], output[TAAU_NATIVE_DMA_MAX_BYTES];
    for (size_t i = 0; i < bytes; ++i) {
        expected[i] = (unsigned char)(i * 11u + 9u);
        m.card[OFFSET + i] = (unsigned char)(expected[i] ^ 255u);
    }
    CHECK(!taau_native_dma_receive(d, output, bytes, accept_receive, expected));
    CHECK(!memcmp(output, expected, bytes));
    CHECK(m.doorbells[0] == 0 && m.doorbells[1] == 1 && !m.early_c2h);
    CHECK(!taau_native_dma_close(d));
    CHECK(!m.aborts && m.quiesces == 1 && m.releases == 2);
}
static void submit_flush_witness(bool require_flush)
{
    const unsigned limits[]={32,64,128,1024,3072,TAAU_NATIVE_DMA_MAX_BYTES};
    const unsigned sizes[]={32,64,96,128,1024,3072,TAAU_NATIVE_DMA_MAX_BYTES};
    for(unsigned capability=0;capability<3u;++capability){
        for(size_t limit=0;limit<sizeof limits/sizeof limits[0];++limit){
            for(size_t size=0;size<sizeof sizes/sizeof sizes[0];++size){
                struct model m={.batch=capability!=0u,.without_submit=capability==1u,
                    .native_max_bytes=limits[limit],.ordered_flush=true,.immediate=true};
                struct taau_native_dma *d=create(&m);
                if(!d){
                    CHECK(!m.doorbells[0] && !m.doorbells[1] && !m.aborts && m.closes==1u);
                    printf("SUBMIT_CAPS_INVALID {\"capability\":%u,\"native_max_bytes\":%u,"
                           "\"bytes\":%u,\"errno\":%d}\n",capability,limits[limit],sizes[size],EPROTO);
                    continue;
                }
                unsigned char request[TAAU_NATIVE_DMA_MAX_BYTES];
                const unsigned bytes=sizes[size];
                for(unsigned i=0;i<bytes;++i)request[i]=(unsigned char)(i*37u+5u);
                CHECK(!taau_native_dma_echo(d,request,bytes));
                CHECK(m.doorbells[0]==1u && m.doorbells[1]==1u && !m.early_c2h);
                for(unsigned i=0;i<bytes;++i)
                    CHECK(m.host[1][OFFSET+i]==(unsigned char)(request[i]^0xffu));
                const bool native=capability==2u && bytes<=limits[limit];
                printf("SUBMIT_FLUSH {\"capability\":%u,\"native_max_bytes\":%u,"
                    "\"bytes\":%u,\"native_eligible\":%s,\"ioctls\":%u,\"bar_reads\":%u,"
                    "\"batch_submits\":%u,\"batch_flushes\":%u,"
                    "\"pre_c2h_status_reads\":%u,\"pre_c2h_idle_reads\":%u}\n",
                    capability,limits[limit],bytes,native?"true":"false",m.ioctl_calls,m.reads,
                    m.batch_submits,m.batch_flushes,m.pre_c2h_status_reads,m.pre_c2h_idle_reads);
                if(!native || require_flush){
                    CHECK(m.batch_submits==(native?2u:0u));
                    CHECK(m.batch_flushes==(native?1u:0u));
                    CHECK(m.pre_c2h_status_reads==(native?2u:3u));
                    CHECK(m.pre_c2h_idle_reads==(native?2u:3u));
                }
                CHECK(!taau_native_dma_close(d));
                CHECK(!m.aborts && m.quiesces==1u && m.releases==2u);
            }
        }
    }
}
int main(int argc, char **argv)
{
    bool baseline = false, unsupported = false, counterexample = false;
    bool batch = false;
    bool witness=false,require_flush=false;
    int64_t tail_ns = 40;
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--expect-baseline-failure")) baseline = true;
        else if (!strcmp(argv[i], "--unsupported-contract")) unsupported = true;
        else if (!strcmp(argv[i], "--expect-unsupported-counterexample")) counterexample = true;
        else if (!strcmp(argv[i], "--batch")) batch = true;
        else if (!strcmp(argv[i], "--h2c-bundle")) use_h2c_bundle = true;
        else if (!strcmp(argv[i], "--submit-flush-witness")) witness=true;
        else if (!strcmp(argv[i], "--require-submit-flush")) require_flush=true;
        else if (!strncmp(argv[i], "--tail-ns=", 10)) {
            char *end = NULL; tail_ns = strtoll(argv[i] + 10, &end, 10);
            CHECK(end && !*end && tail_ns >= 0 && tail_ns < INT64_C(1000000));
        } else { fprintf(stderr, "Unexpected argument: %s\n", argv[i]); return 2; }
    }
    CHECK(!counterexample || (!baseline && (unsupported || tail_ns > 40)));
    CHECK(!require_flush || witness);
    if(witness){
        submit_flush_witness(require_flush);
        printf("Submit flush witness: %u checks passed.\n",checks);
        return 0;
    }
    /* 1024/3072 preserve the actual raw echo controls. 32/8192 are low-level
     * transport boundary fixtures, not additional application geometries. */
    const size_t sizes[] = {1024, 3072, 32, TAAU_NATIVE_DMA_MAX_BYTES};
    for (size_t index = 0; index < sizeof sizes / sizeof sizes[0]; ++index) {
        const size_t bytes = sizes[index];
        /* Counterexamples keep acceptance and tail premises distinguishable;
         * they never weaken the qualified schedule's success assertions. */
        if (counterexample) run(bytes, unsupported ? POSTED_ACCEPTANCE : NORMAL,
                               tail_ns, false, unsupported, true, batch);
        else {
            run(bytes, NORMAL, tail_ns, baseline, unsupported, false,
                batch);
            run(bytes, POSTED_ACCEPTANCE, tail_ns, baseline, unsupported, false,
                batch);
        }
        if (!counterexample) {
            run(bytes, STALLED_H2C, tail_ns, baseline, unsupported, false,
                batch);
            run(bytes, PAUSE_EINTR, tail_ns, baseline, unsupported, false,
                batch);
            run(bytes, READ_ERROR, tail_ns, baseline, unsupported, false,
                batch);
            run(bytes, CONFIRM_READ_ERROR, tail_ns, baseline, unsupported, false,
                batch);
            run(bytes, READ_ALL_ONES, tail_ns, baseline, unsupported, false,
                batch);
            if (batch && bytes <= GOWIN_NATIVE_DMA_MAX_BYTES) {
                run(bytes, SUBMIT_RETURN_ERROR, tail_ns, baseline, unsupported, false,
                batch);
                run(bytes, SUBMIT_RETURN_CHANGED, tail_ns, baseline, unsupported, false,
                batch);
                run(bytes, SUBMIT_FLAGS_CHANGED, tail_ns, baseline, unsupported, false,
                batch);
                run(bytes, SUBMIT_FLUSH_DEADLINE, tail_ns, baseline, unsupported, false,
                batch);
                run(bytes, SUBMIT_FLUSH_CLOCK_BACKWARD, tail_ns, baseline, unsupported, false,
                batch);
            }
            if (use_h2c_bundle) {
                run(bytes, BUNDLE_CHANGED, tail_ns, false, unsupported, false, batch);
                run(bytes, BUNDLE_COPY_ERROR, tail_ns, false, unsupported, false, batch);
                run(bytes, BUNDLE_DEADLINE, tail_ns, false, unsupported, false, batch);
            }
            receive_only(bytes);
        }
    }
    printf("Independent native DMA ordering model: %u checks passed (%s).\n",
        checks, baseline ? "preserved baseline failure reproduced" : counterexample ?
        "unsupported-contract counterexample reproduced" : "echo and fail-closed guards");
    return 0;
}
