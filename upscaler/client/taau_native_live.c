/* SPDX-License-Identifier: GPL-2.0 */
#define _DEFAULT_SOURCE
#define _POSIX_C_SOURCE 200809L
#include "taau_native_live_test.h"
#include "taau_native_mailbox.h"
#if TAAU_MAILBOX_VERSION == 6u
#include "taau_payload_crc.h"
#endif
#include "taau_live_test.h"
#include "taau_profile_support.h"
#include "taau_profile_log.h"
#include "../include/taau_profile.h"
#include "../driver/taau_frame_validate.h"
#include "../include/taau_transport.h"
#include "../include/taau_geometry.h"
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <inttypes.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>
#if defined(TAAU_NATIVE_MEMORY_PROBE) && TAAU_NATIVE_MEMORY_PROBE
#include "taau_native_memory_probe.h"
#include <linux/dma-buf.h>
#include <sys/ioctl.h>
#if TAAU_MAILBOX_VERSION != 5u && TAAU_MAILBOX_VERSION != 6u
#error Memory probe requires the explicit v5 or v6 diagnostic DMA-BUF protocol
#endif
#define MEMORY_PROBE_LEASE_OPCODE 11u
#endif

#define MEMORY_BYTES UINT32_C(0x40000000)
#define PACKET_TIMEOUT_MS 2000u
#define COMMAND_TIMEOUT_NS INT64_C(30000000000)
#define MAX_POLLS 30000u
#define WRITE_FIRST_REPLY_PACING_NS INT64_C(5000)
#define WRITE_FIRST_REPLY_MAX_CLOCK_READS 4096u
#define NATIVE_XFER_MAX_BYTES (TAAU_MAILBOX_PAYLOAD > TAAU_TRANSPORT_MAX_BYTES ? \
                              TAAU_MAILBOX_PAYLOAD : TAAU_TRANSPORT_MAX_BYTES)
#if TAAU_MAILBOX_VERSION == 6u
#define NATIVE_LAST_OPCODE TAAU_MB_READ_STREAM
#elif defined(TAAU_NATIVE_MEMORY_PROBE) && TAAU_NATIVE_MEMORY_PROBE
#define NATIVE_LAST_OPCODE MEMORY_PROBE_LEASE_OPCODE
#elif TAAU_MAILBOX_VERSION == 5u
#define NATIVE_LAST_OPCODE TAAU_MB_READ_RANGE
#elif TAAU_MAILBOX_VERSION == 4u
#define NATIVE_LAST_OPCODE TAAU_MB_RAW_READ
#else
#define NATIVE_LAST_OPCODE TAAU_MB_PROFILE
#endif
struct native_measure {
    bool active, valid, overflow;
    uint64_t frame_id, first_sequence;
    uint64_t calls[NATIVE_LAST_OPCODE+1], failed[NATIVE_LAST_OPCODE+1], ns[NATIVE_LAST_OPCODE+1], commands_ns;
    uint64_t prep_crc_ns, h2c_echo_ns, c2h_receive_ns, pause_ns, polls;
    uint64_t write_prep_crc_ns, write_h2c_echo_ns;
    uint64_t write_echo_wait_replies;
    uint64_t payload_crc_ns;
    uint64_t opcode_polls[NATIVE_LAST_OPCODE+1], opcode_receive_ns[NATIVE_LAST_OPCODE+1], opcode_pause_ns[NATIVE_LAST_OPCODE+1];
};
struct native_client {
    struct taau_native_dma *dma;
    const struct taau_native_dma_io *test_io;
    unsigned refs;
    bool opened, session, configured, owned, fault, have_frame;
    uint64_t nonce, sequence, last_frame, owned_frame;
    uint32_t xfer_sequence, frame_sequence, next_bank;
    struct taau_frame_config config;
    struct native_measure profile;
    bool direct;
    uint32_t surface_height, content_y;
    unsigned present_slot;
    size_t present_offset;
    struct taau_native_frame frames[2];
#if defined(TAAU_NATIVE_MEMORY_PROBE) && TAAU_NATIVE_MEMORY_PROBE
    bool memory_probe;
    uint64_t probe_chunks, probe_bytes;
#endif
};
static uint64_t profile_tick(struct native_client *c)
{
    uint64_t t = 0;
    if (c->profile.active && taau_profile_clock(NULL, &t)) c->profile.valid = false;
    return t;
}
static void profile_elapsed(struct native_client *c, uint64_t *total, uint64_t start)
{
    if (!c->profile.active) return;
    const uint64_t stop = profile_tick(c);
    if (c->profile.valid) {
        if (stop < start) c->profile.valid = false;
        else taau_profile_add(total, stop - start, &c->profile.overflow);
    }
}
static void profile_begin(void *v, uint64_t frame_id)
{
    struct native_client *c = v;
    memset(&c->profile, 0, sizeof c->profile);
    c->profile.active = c->profile.valid = true;
    c->profile.frame_id = frame_id; c->profile.first_sequence = c->sequence + 1u;
    taau_native_dma_profile_begin(c->dma);
}
static void profile_end(void *v, int result, int error)
{
    struct native_client *c = v;
    struct native_measure *p = &c->profile;
    struct taau_native_dma_profile dma_profile;
    taau_native_dma_profile_end(c->dma, &dma_profile);
    if (dma_profile.overflow) p->overflow = true;
    p->active = false;
    uint64_t components = 0;
    taau_profile_add(&components, p->prep_crc_ns, &p->overflow);
    taau_profile_add(&components, p->h2c_echo_ns, &p->overflow);
    taau_profile_add(&components, p->c2h_receive_ns, &p->overflow);
    taau_profile_add(&components, p->pause_ns, &p->overflow);
    if (components > p->commands_ns) p->valid = false;
    struct taau_profile_line line; taau_profile_line_init(&line);
    taau_profile_line_add(&line, "TAAU_PROFILE {\"schema\":\"groad-taau-native-commands-profile-v1\","
        "\"frame_id\":\"0x%016" PRIx64 "\",\"nonce\":\"0x%016" PRIx64 "\","
        "\"first_sequence\":\"0x%016" PRIx64 "\",\"last_sequence\":\"0x%016" PRIx64 "\","
        "\"wire_version\":%u,"
        "\"result\":\"%s\",\"errno\":%d,\"timing_valid\":%s,\"overflow\":%s,"
        "\"commands_total_ns\":%" PRIu64 ",\"prep_crc_ns\":%" PRIu64 ","
        "\"h2c_echo_ns\":%" PRIu64 ",\"c2h_receive_ns\":%" PRIu64 ",\"pause_call_ns\":%" PRIu64 ","
        "\"write_prep_crc_ns\":%" PRIu64 ",\"write_h2c_echo_ns\":%" PRIu64 ","
        "\"write_echo_wait_replies\":%" PRIu64 ","
        "\"payload_crc_ns\":%" PRIu64 ","
        "\"validation_and_other_ns\":%" PRIu64 ",\"polls\":%" PRIu64 ",\"commands\":[",
        p->frame_id, c->nonce, p->first_sequence, c->sequence, TAAU_MAILBOX_VERSION, result ? "error" : "success",
        result ? error : 0, p->valid ? "true" : "false", p->overflow ? "true" : "false",
        p->commands_ns, p->prep_crc_ns, p->h2c_echo_ns, p->c2h_receive_ns, p->pause_ns,
        p->write_prep_crc_ns, p->write_h2c_echo_ns, p->write_echo_wait_replies, p->payload_crc_ns,
        components <= p->commands_ns ? p->commands_ns - components : 0, p->polls);
    for (unsigned i = 1; i <= NATIVE_LAST_OPCODE; ++i)
        taau_profile_line_add(&line, "%s{\"opcode\":%u,\"count\":%" PRIu64 ",\"failed\":%" PRIu64 ",\"total_ns\":%" PRIu64
            ",\"polls\":%" PRIu64 ",\"c2h_receive_ns\":%" PRIu64 ",\"pause_call_ns\":%" PRIu64 "}",
            i == 1 ? "" : ",", i, p->calls[i], p->failed[i], p->ns[i],
            p->opcode_polls[i], p->opcode_receive_ns[i], p->opcode_pause_ns[i]);
    taau_profile_line_add(&line, "],\"dma_io\":{\"ioctls\":%" PRIu64
        ",\"descriptor_submits\":%" PRIu64 ",\"status_pairs\":%" PRIu64
        ",\"legacy_bar_reads\":%" PRIu64 ",\"legacy_bar_writes\":%" PRIu64,
        dma_profile.ioctls, dma_profile.descriptor_submits, dma_profile.status_pairs,
        dma_profile.bar_reads, dma_profile.bar_writes);
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
    taau_profile_line_add(&line, ",\"stream_wait_ns\":%" PRIu64
        ",\"stream_fence_polls\":%" PRIu64,
        dma_profile.stream_wait_ns, dma_profile.stream_fence_polls);
#endif
    taau_profile_line_add(&line, "}}\n");
    taau_profile_line_emit(&line);
}
static int64_t now(struct native_client *c)
{
    if(c->test_io)return c->test_io->now_ns(c->test_io->opaque);
    struct timespec t;
    if(clock_gettime(CLOCK_MONOTONIC,&t))return -1;
    return (int64_t)t.tv_sec*INT64_C(1000000000)+t.tv_nsec;
}
static int pace_first_write_reply(struct native_client *c,unsigned op,
                            int64_t start,int64_t deadline)
{
    if((TAAU_MAILBOX_VERSION!=6u) || op!=TAAU_MB_WRITE)return 0;
    int64_t previous=start,target=0;
    /* The echo is already validated. Give WRITE a short head start before its
     * first reply DMA, within the original command deadline. Coarse clocks
     * bound only this optional pacing; fresh reply validation still follows. */
    for(unsigned sample=0;sample<WRITE_FIRST_REPLY_MAX_CLOCK_READS;++sample){
        const int64_t current=now(c);
        if(current<previous){errno=EIO;return -1;}
        if(current>=deadline){errno=ETIMEDOUT;return -1;}
        if(!sample){
            const int64_t remaining=deadline-current;
            target=current+(remaining<WRITE_FIRST_REPLY_PACING_NS?
                            remaining:WRITE_FIRST_REPLY_PACING_NS);
        }else if(current>=target)return 0;
        previous=current;
    }
    return 0;
}
#ifdef TAAU_NATIVE_ECHO_COMPARE_TEST
int taau_native_write_pacing_for_test(const struct taau_native_dma_io *io,
                                     unsigned op,int64_t start,int64_t deadline)
{
    struct native_client c={.test_io=io};
    return pace_first_write_reply(&c,op,start,deadline);
}
#endif
static int pause_poll(struct native_client *c, unsigned op, unsigned poll)
{
    /* A completed, fully checked C2H WAIT is not an acknowledgement. RAW_READ
     * paces every WAIT so a fresh header DMA does not immediately fetch the
     * same unfinished reply. Ordinary READ retains one immediate retry.
     * WRITE keeps32 hot WAITs; other short commands keep8 and EXEC keeps its
     * 1ms pause. Every attempt validates the packet/guards/deadline, never H2C. */
    const bool direct_read = op == TAAU_MB_RAW_READ || op == TAAU_MB_READ_RANGE;
    const bool read = op == TAAU_MB_READ || direct_read;
    const unsigned hot_polls = direct_read ? 0u : read ? 1u :
                               op == TAAU_MB_WRITE ? 32u : 8u;
    if(op!=TAAU_MB_EXEC&&poll<hot_polls)return 0;
    if(c->test_io)return c->test_io->pause(c->test_io->opaque);
    const long read_pause_ns = TAAU_MAILBOX_VERSION == 5u && op == TAAU_MB_READ_RANGE ?
                               10000L : 20000L;
    struct timespec t={0,op==TAAU_MB_EXEC?1000000:read?read_pause_ns:100000};return nanosleep(&t,NULL);
}
static int failure(struct native_client *c,int error)
{
    c->fault=true;
    return taau_native_dma_abort(c->dma,error?error:EIO);
}
static void unref(struct native_client *c) { if(!--c->refs)free(c); }
static bool echo_wait(const unsigned char *request,const unsigned char *bytes,size_t n)
{
    if(n!=TAAU_MAILBOX_BYTES)return false;
    /* Mailbox packets are multiples of eight. Both inputs are private CPU
     * snapshots; memcpy supports their full range of byte alignments. */
    _Static_assert(TAAU_MAILBOX_BYTES % sizeof(uint64_t) == 0,
                   "Echo packets must contain complete comparison words");
    for (size_t i = 0; i < n; i += sizeof(uint64_t)) {
        uint64_t sent, received;
        memcpy(&sent, request + i, sizeof sent);
        memcpy(&received, bytes + i, sizeof received);
        if (received != ~sent) return false;
    }
    return true;
}
#ifdef TAAU_NATIVE_ECHO_COMPARE_TEST
bool taau_native_echo_compare_for_test(const unsigned char *request,
                                      const unsigned char *bytes, size_t n)
{ return echo_wait(request, bytes, n); }
#endif
static int complete_packet(void *p,const unsigned char *bytes,size_t n)
{ return taau_mb_valid_reply(bytes,n)||echo_wait(p,bytes,n); }
static int complete_raw_header(void *request,const unsigned char *bytes,size_t n)
{
    if (n!=TAAU_MAILBOX_HEADER) return -1;
    const unsigned char *sent=request;
    bool wait=true;
    for (size_t i=0;i<n;++i)
        if (bytes[i]!=(unsigned char)(sent[i]^0xffu)) wait=false;
    return wait || (taau_mb_get(bytes,0)==TAAU_MAILBOX_REPLY &&
        (taau_mb_get(bytes,1)>>16)==TAAU_MAILBOX_VERSION);
}
static bool same_command(struct native_client *c,const unsigned char *p,unsigned opcode)
{
    return taau_mb_get(p,1)==(TAAU_MAILBOX_VERSION<<16|opcode) &&
        taau_mb_get(p,2)==(uint32_t)c->nonce && taau_mb_get(p,3)==(uint32_t)(c->nonce>>32) &&
        taau_mb_get(p,4)==(uint32_t)c->sequence && taau_mb_get(p,5)==(uint32_t)(c->sequence>>32);
}
static int command_impl(struct native_client *c,unsigned op,uint32_t offset,
                   uint32_t arg0,const void *payload,uint32_t count,
                   unsigned char *response)
{
    if(c->fault){errno=EIO;return -1;}
    if(c->sequence==UINT64_MAX || count>TAAU_MAILBOX_PAYLOAD || (count&&!payload))
        return failure(c,EOVERFLOW);
    if (op == TAAU_MB_READ_RANGE &&
        ((TAAU_MAILBOX_VERSION != 5u && TAAU_MAILBOX_VERSION != 6u) || !c->direct || !c->owned || count ||
         arg0 < 32u || arg0 > TAAU_MAILBOX_RANGE_BYTES || ((offset | arg0) & 31u) ||
         offset > MEMORY_BYTES - arg0)) return failure(c,EINVAL);
    if (op == TAAU_MB_READ_STREAM &&
        ((TAAU_MAILBOX_VERSION != 6u) || !c->direct || !c->owned || count ||
         arg0 != TAAU_OUTPUT_WIDTH*TAAU_OUTPUT_HEIGHT*4u || (offset & 31u) ||
         offset > MEMORY_BYTES - arg0)) return failure(c,EINVAL);
    const uint64_t prep_start = profile_tick(c);
    unsigned char request[TAAU_MAILBOX_BYTES]={0};
    ++c->sequence;
    taau_mb_put(request,0,TAAU_MAILBOX_REQUEST);
    taau_mb_put(request,1,TAAU_MAILBOX_VERSION<<16|op);
    taau_mb_put(request,2,(uint32_t)c->nonce);taau_mb_put(request,3,(uint32_t)(c->nonce>>32));
    taau_mb_put(request,4,(uint32_t)c->sequence);taau_mb_put(request,5,(uint32_t)(c->sequence>>32));
    taau_mb_put(request,7,count);taau_mb_put(request,8,offset);taau_mb_put(request,10,arg0);
    if(count)memcpy(request+TAAU_MAILBOX_HEADER,payload,count);
    taau_mb_seal(request);
    profile_elapsed(c, &c->profile.prep_crc_ns, prep_start);
    taau_native_dma_diagnostic_command(c->dma, op, c->nonce, c->sequence);
    const int64_t start=now(c);
    const int64_t budget=op==TAAU_MB_EXEC?COMMAND_TIMEOUT_NS:INT64_C(2000000000);
    if(start<0||start>INT64_MAX-budget)return failure(c,EIO);
    const uint64_t echo_start = profile_tick(c);
    const int echo_rc = taau_native_dma_echo(c->dma, request, sizeof request);
    profile_elapsed(c, &c->profile.h2c_echo_ns, echo_start);
    if(echo_rc){c->fault=true;return -1;}
    if((TAAU_MAILBOX_VERSION==6u) && op==TAAU_MB_WRITE){
        const uint64_t pacing_start=profile_tick(c);
        const int pacing_rc=pace_first_write_reply(c,op,start,start+budget);
        const int pacing_error=errno;
        profile_elapsed(c,&c->profile.pause_ns,pacing_start);
        if(pacing_rc)return failure(c,pacing_error);
    }
    const bool range = op == TAAU_MB_READ_RANGE;
    uint32_t received = 0;
    const uint32_t chunk_count = range ? (arg0 + TAAU_MAILBOX_PAYLOAD - 1u) /
                                         TAAU_MAILBOX_PAYLOAD : 1u;
    for(unsigned poll=0;poll<MAX_POLLS;++poll){
        const int64_t before=now(c);
        if(before<start)return failure(c,EIO);
        if(before>=start+budget)return failure(c,ETIMEDOUT);
        /* The exact current-request complement is an explicit WAIT packet;
         * it is never a mailbox completion. A coherent BUSY/previous-sequence
         * packet likewise completes THIS C2H without accepting the command.
         * Explicitly issue another poll; never wait for an immutable DMA
         * buffer to turn into a different reply, and never resend H2C. */
        const uint64_t receive_start = profile_tick(c);
        if (c->profile.active) taau_profile_add(&c->profile.polls, 1u, &c->profile.overflow);
        const bool raw = op==TAAU_MB_RAW_READ || range;
        const int receive_rc = taau_native_dma_receive(c->dma,response,
            raw?TAAU_MAILBOX_HEADER:TAAU_MAILBOX_BYTES,
            raw?complete_raw_header:complete_packet,request);
        profile_elapsed(c, &c->profile.c2h_receive_ns, receive_start);
        if(receive_rc){ c->fault=true;return -1; }
        /* Label the already-returned CPU packet before any command deadline
         * failure. This observes existing bytes and changes no admission. */
        bool waited;
        if (raw) {
            waited=true;
            for (unsigned i=0;i<TAAU_MAILBOX_HEADER;++i)
                if (response[i]!=(unsigned char)(request[i]^0xffu)) waited=false;
        } else waited=echo_wait(request,response,TAAU_MAILBOX_BYTES);
        if (c->profile.active && op==TAAU_MB_WRITE && waited)
            taau_profile_add(&c->profile.write_echo_wait_replies,1u,&c->profile.overflow);
        const bool matching=same_command(c,response,op);
        const uint32_t observed_status=taau_mb_get(response,6);
        taau_native_dma_diagnostic_reply(c->dma,waited?TAAU_NATIVE_REPLY_ECHO_WAIT:
            !matching?TAAU_NATIVE_REPLY_UNMATCHED:
            observed_status==TAAU_MB_BUSY?TAAU_NATIVE_REPLY_BUSY:
            observed_status==TAAU_MB_DONE?TAAU_NATIVE_REPLY_DONE:
            observed_status==TAAU_MB_ERROR?TAAU_NATIVE_REPLY_ERROR:TAAU_NATIVE_REPLY_UNKNOWN);
        const int64_t after=now(c);
        if(after<start)return failure(c,EIO);
        if(after>=start+budget)return failure(c,ETIMEDOUT);
        /* A v4 published raw header advances the immutable bank to DATA.
         * An unmatched header cannot be polled again as another header. */
        if(raw&&!waited&&!matching)return failure(c,EPROTO);
        if(!waited&&matching){
            const uint32_t status=taau_mb_get(response,6);
            if(taau_mb_get(response,8)!=offset+received||taau_mb_get(response,9)||
               (!range&&op!=TAAU_MB_READ_STREAM&&
                (taau_mb_get(response,11)||taau_mb_get(response,12)||taau_mb_get(response,13))))
                return failure(c,EPROTO);
            if (raw) {
                if (!c->direct || !c->owned || taau_mb_get(response,15))
                    return failure(c,EPROTO);
                if (status==TAAU_MB_ERROR) {
                    if (taau_mb_get(response,7) ||
                        taau_mb_get(response,11) || taau_mb_get(response,12) ||
                        taau_mb_get(response,13) ||
                        taau_mb_get(response,14)!=taau_mb_crc_direct(response,NULL,0))
                        return failure(c,EPROTO);
                    return failure(c,EIO);
                }
                if (status==TAAU_MB_DONE) {
                    uint32_t bytes = arg0 - received;
                    if (range && bytes > TAAU_MAILBOX_PAYLOAD) bytes = TAAU_MAILBOX_PAYLOAD;
                    if (taau_mb_get(response,7)!=bytes ||
                        (range ? (taau_mb_get(response,10)!=received/TAAU_MAILBOX_PAYLOAD ||
                                  taau_mb_get(response,11)!=arg0 || taau_mb_get(response,12)!=offset ||
                                  taau_mb_get(response,13)!=chunk_count) : taau_mb_get(response,10)!=0))
                        return failure(c,EPROTO);
                    const uint64_t data_start=profile_tick(c);
                    const int data_rc=taau_native_dma_receive_frame(c->dma,c->present_slot,
                        c->present_offset+received,bytes,response);
                    profile_elapsed(c,&c->profile.c2h_receive_ns,data_start);
                    if (data_rc) return failure(c,errno);
                    volatile const unsigned char *pixels=(unsigned char *)
                        c->frames[c->present_slot].map+c->present_offset+received;
                    if (taau_mb_get(response,14)!=taau_mb_crc_direct(response,pixels,bytes))
                        return failure(c,EILSEQ);
                    const int64_t complete=now(c);
                    if (complete<start || complete>=start+budget)
                        return failure(c,complete<start?EIO:ETIMEDOUT);
#if defined(TAAU_NATIVE_MEMORY_PROBE) && TAAU_NATIVE_MEMORY_PROBE
                    if (range && c->memory_probe) {
                        ++c->probe_chunks;
                        c->probe_bytes += bytes;
                    }
#endif
                    received += bytes;
                    if (received == arg0) return 0;
                    continue;
                }
                return failure(c,EPROTO);
            } else if(status==TAAU_MB_DONE)return 0;
            if(status==TAAU_MB_ERROR)return failure(c,EIO);
            if(status!=TAAU_MB_BUSY||taau_mb_get(response,7))return failure(c,EPROTO);
        }
        const uint64_t pause_start = profile_tick(c);
        const int pause_rc = pause_poll(c,op,poll);
        const int pause_error = errno;
        profile_elapsed(c, &c->profile.pause_ns, pause_start);
        if(pause_rc)return failure(c,pause_error);
    }
    return failure(c,ETIMEDOUT);
}
struct native_timer_slack {
    unsigned long saved;
    bool changed;
};

static struct native_timer_slack timer_slack_enter(struct native_client *c, unsigned op)
{
    struct native_timer_slack scope={0};
    if (TAAU_MAILBOX_VERSION!=5u || op!=TAAU_MB_READ_RANGE || c->test_io)
        return scope;
    const int saved_errno=errno;
    const long previous=syscall(SYS_prctl,PR_GET_TIMERSLACK,0UL,0UL,0UL,0UL);
    if (previous>1 && !syscall(SYS_prctl,PR_SET_TIMERSLACK,1UL,0UL,0UL,0UL)) {
        scope.saved=(unsigned long)previous;
        scope.changed=true;
    }
    errno=saved_errno;
    return scope;
}

static int timer_slack_restore(const struct native_timer_slack *scope)
{
    if (!scope->changed) return 0;
    return syscall(SYS_prctl,PR_SET_TIMERSLACK,scope->saved,0UL,0UL,0UL)?-1:0;
}

static int command(struct native_client *c, unsigned op, uint32_t offset,
                   uint32_t arg0, const void *payload, uint32_t count, unsigned char *response)
{
    const uint64_t start = profile_tick(c);
    const uint64_t polls_before = c->profile.polls;
    const uint64_t receive_before = c->profile.c2h_receive_ns;
    const uint64_t pause_before = c->profile.pause_ns;
    const uint64_t prep_before = c->profile.prep_crc_ns;
    const uint64_t echo_before = c->profile.h2c_echo_ns;
    /* Reduce this thread's timer coalescing only during a v5 READ_RANGE.
     * pause_poll selects pacing independently of this temporary hint. */
    const struct native_timer_slack slack=timer_slack_enter(c,op);
    int rc = command_impl(c, op, offset, arg0, payload, count, response);
    int saved = errno;
    if (timer_slack_restore(&slack) && !rc) {
        rc=failure(c,errno?errno:EIO);
        saved=errno;
    }
    if (c->profile.active && op > 0 && op <= NATIVE_LAST_OPCODE) {
        uint64_t elapsed = 0;
        profile_elapsed(c, &elapsed, start);
        taau_profile_add(&c->profile.calls[op], 1u, &c->profile.overflow);
        if (rc) taau_profile_add(&c->profile.failed[op], 1u, &c->profile.overflow);
        taau_profile_add(&c->profile.ns[op], elapsed, &c->profile.overflow);
        taau_profile_add(&c->profile.commands_ns, elapsed, &c->profile.overflow);
        if (op == TAAU_MB_WRITE) {
            if (c->profile.prep_crc_ns < prep_before || c->profile.h2c_echo_ns < echo_before)
                c->profile.valid = false;
            else {
                taau_profile_add(&c->profile.write_prep_crc_ns, c->profile.prep_crc_ns - prep_before,
                                 &c->profile.overflow);
                taau_profile_add(&c->profile.write_h2c_echo_ns, c->profile.h2c_echo_ns - echo_before,
                                 &c->profile.overflow);
            }
        }
        /* Reuse existing observations: no additional protocol-clock reads
         * or device operations. Saturated profiles remain unrankable. */
        taau_profile_add(&c->profile.opcode_polls[op], c->profile.polls - polls_before,
                         &c->profile.overflow);
        taau_profile_add(&c->profile.opcode_receive_ns[op], c->profile.c2h_receive_ns - receive_before,
                         &c->profile.overflow);
        taau_profile_add(&c->profile.opcode_pause_ns[op], c->profile.pause_ns - pause_before,
                         &c->profile.overflow);
    }
    errno = saved; return rc;
}
static int profile_reject(struct native_client *c, const unsigned char *reply,
                          uint64_t frame_id, uint32_t sequence, const char *reason)
{
    /* Preserve the already received record before ABORT quarantines the DMA
     * buffers. This bounded error-only log adds no device transaction. */
    struct taau_profile_line line; taau_profile_line_init(&line);
    taau_profile_line_add(&line, "TAAU_PROFILE_REJECT {\"schema\":\"groad-taau-profile-rejection-v1\","
        "\"reason\":\"%s\",\"expected_frame_id\":\"0x%016" PRIx64 "\","
        "\"expected_frame_sequence\":%" PRIu32 ",\"mailbox_payload_bytes\":%" PRIu32 ","
        "\"mailbox_arg0\":%" PRIu32 ",\"raw_payload_hex\":\"",
        reason, frame_id, sequence, taau_mb_get(reply,7), taau_mb_get(reply,10));
    for (unsigned i = 0; i < TAAU_PROFILE_BYTES; ++i)
        taau_profile_line_add(&line, "%02x", (unsigned)reply[TAAU_MAILBOX_HEADER+i]);
    taau_profile_line_add(&line, "\"}\n"); taau_profile_line_emit(&line);
    return failure(c, EPROTO);
}
static int profile_hardware(void *v, uint64_t frame_id, uint32_t sequence, struct taau_hw_profile *out)
{
    struct native_client *c = v;
    unsigned char reply[TAAU_MAILBOX_BYTES];
    if (!out || !c->owned || c->owned_frame != frame_id || c->frame_sequence != sequence)
        return failure(c, EPROTO);
    if (command(c, TAAU_MB_PROFILE, 0, 0, NULL, 0, reply)) return -1;
    const unsigned char *r = reply + TAAU_MAILBOX_HEADER;
    if (taau_mb_get(reply,7) != TAAU_PROFILE_BYTES || taau_mb_get(reply,10) ||
        taau_mb_get(r,0) != TAAU_PROFILE_MAGIC || taau_mb_get(r,1) != TAAU_PROFILE_VERSION ||
        taau_mb_get(r,3) != TAAU_PROFILE_CLOCK_HZ || taau_mb_get(r,7) != TAAU_PROFILE_COUNTER_COUNT)
        return profile_reject(c, reply, frame_id, sequence, "metadata");
    struct taau_hw_profile p = {.flags=taau_mb_get(r,2), .nominal_clock_hz=taau_mb_get(r,3),
        .frame_id=(uint64_t)taau_mb_get(r,4) | (uint64_t)taau_mb_get(r,5)<<32,
        .frame_sequence=taau_mb_get(r,6)};
    if ((p.flags & ~TAAU_PROFILE_KNOWN_FLAGS) ||
        (p.flags & (TAAU_PROFILE_FLAG_VALID | TAAU_PROFILE_FLAG_COMPLETE)) !=
            (TAAU_PROFILE_FLAG_VALID | TAAU_PROFILE_FLAG_COMPLETE) ||
        (p.flags & (TAAU_PROFILE_FLAG_ERROR | TAAU_PROFILE_FLAG_CANCELED)) ||
        p.frame_id != frame_id || p.frame_sequence != sequence)
        return profile_reject(c, reply, frame_id, sequence, "identity");
    for (unsigned i=0; i<TAAU_PROFILE_COUNTER_COUNT; ++i) p.counters[i] = taau_mb_get(r,8+i);
    if (!(p.flags & TAAU_PROFILE_FLAG_OVERFLOW)) {
        const bool row_stream = (p.flags & TAAU_PROFILE_FLAG_ROW_STREAM) != 0u;
        const uint32_t expected_writes = row_stream ?
            TAAU_OUTPUT_WIDTH*TAAU_OUTPUT_HEIGHT*3u/2u :
            2u*TAAU_OUTPUT_WIDTH*TAAU_OUTPUT_HEIGHT;
        const uint64_t partition = (uint64_t)p.counters[TAAU_PROFILE_ENGINE_REQ_STALL_CYCLES] +
            p.counters[TAAU_PROFILE_ENGINE_RSP_WAIT_CYCLES] + p.counters[TAAU_PROFILE_ENGINE_OTHER_CYCLES];
        /* Version 1 ROW_STREAM includes serialized word adapters and packed
         * 256-bit streams. A single descriptor serializes the read/write
         * directions, accepting at most four logical 64-bit words per cycle.
         * Profiles without ROW_STREAM retain the scalar one-word bound. */
        const uint64_t max_words_per_cycle = row_stream ? 4u : 1u;
        if (partition != p.counters[TAAU_PROFILE_ENGINE_CYCLES])
            return profile_reject(c, reply, frame_id, sequence, "cycle_partition");
        if (p.counters[TAAU_PROFILE_ENGINE_CYCLES] > p.counters[TAAU_PROFILE_FRAME_CYCLES])
            return profile_reject(c, reply, frame_id, sequence, "engine_cycle_bounds");
        if ((uint64_t)p.counters[TAAU_PROFILE_ENGINE_READS] + p.counters[TAAU_PROFILE_ENGINE_WRITES] >
            max_words_per_cycle * p.counters[TAAU_PROFILE_ENGINE_CYCLES])
            return profile_reject(c, reply, frame_id, sequence, "engine_word_rate");
        if ((uint64_t)p.counters[TAAU_PROFILE_BACKEND_READS] + p.counters[TAAU_PROFILE_BACKEND_WRITES] >
            max_words_per_cycle * p.counters[TAAU_PROFILE_FRAME_CYCLES])
            return profile_reject(c, reply, frame_id, sequence, "backend_word_rate");
        if (p.counters[TAAU_PROFILE_BACKEND_REQ_STALL_CYCLES] > p.counters[TAAU_PROFILE_FRAME_CYCLES] ||
            p.counters[TAAU_PROFILE_BACKEND_RSP_WAIT_CYCLES] > p.counters[TAAU_PROFILE_FRAME_CYCLES] ||
            p.counters[TAAU_PROFILE_CACHE_CLEAR_WAIT_CYCLES] > p.counters[TAAU_PROFILE_FRAME_CYCLES])
            return profile_reject(c, reply, frame_id, sequence, "wait_cycle_bounds");
        if (p.counters[TAAU_PROFILE_BACKEND_READS] > p.counters[TAAU_PROFILE_ENGINE_READS] ||
            p.counters[TAAU_PROFILE_BACKEND_WRITES] != p.counters[TAAU_PROFILE_ENGINE_WRITES] ||
            p.counters[TAAU_PROFILE_ENGINE_WRITES] != expected_writes ||
            (row_stream && p.counters[TAAU_PROFILE_ENGINE_READS] !=
                TAAU_INPUT_WIDTH*TAAU_INPUT_HEIGHT/2u))
            return profile_reject(c, reply, frame_id, sequence, "memory_totals");
    }
    *out = p; return 0;
}
static int empty_reply(struct native_client *c,const unsigned char *p,uint32_t arg0)
{
    if(taau_mb_get(p,7)||taau_mb_get(p,10)!=arg0)return failure(c,EPROTO);
    return 0;
}
static int client_open(void *v,const char *path,int flags)
{
    struct native_client *c=v;
    if(flags!=(O_RDWR|O_CLOEXEC)||c->opened){errno=EINVAL;return -1;}
    int rc=c->test_io?taau_native_dma_open_with_io(&c->dma,path,PACKET_TIMEOUT_MS,c->test_io):
                        taau_native_dma_open(&c->dma,path,PACKET_TIMEOUT_MS);
    if(rc)return -1;
#if TAAU_MAILBOX_VERSION == 6u
    if (!taau_native_dma_stream_supported(c->dma)) {
        (void)taau_native_dma_close(c->dma);c->dma=NULL;errno=ENOTSUP;return -1;
    }
#endif
    if (c->direct) {
        for (unsigned slot=0;slot<2u;++slot) {
            if (taau_native_dma_export_frame(c->dma,slot,c->surface_height,
                                             c->content_y,&c->frames[slot])) {
                const int saved=errno;
                (void)taau_native_dma_close(c->dma);c->dma=NULL;errno=saved;return -1;
            }
        }
    }
    unsigned char reply[TAAU_MAILBOX_BYTES];
    uint32_t capability=TAAU_MAILBOX_VERSION==6u?11u:
        TAAU_MAILBOX_VERSION==5u?3u:TAAU_MAILBOX_VERSION==4u?1u:0u;
#if defined(TAAU_NATIVE_MEMORY_PROBE) && TAAU_NATIVE_MEMORY_PROBE
    if (c->memory_probe) capability=TAAU_MEMORY_PROBE_OPEN_CAPABILITY;
#endif
    int open_rc=command(c,TAAU_MB_OPEN,0,0,NULL,0,reply);
#if defined(TAAU_NATIVE_MEMORY_PROBE) && TAAU_NATIVE_MEMORY_PROBE
    if (!open_rc && c->memory_probe && !taau_mb_get(reply,7) &&
        taau_mb_get(reply,10)!=capability) open_rc=failure(c,ENOTSUP);
#endif
    if(open_rc||empty_reply(c,reply,capability)){
        const int saved=errno;(void)taau_native_dma_close(c->dma);c->dma=NULL;errno=saved;return -1;
    }
    c->session=c->opened=true;++c->refs;
    return 1; /* private handle; no native fd or DMA address escapes the shim */
}
static int client_stat(void *v,int fd,struct stat *st)
{
    struct native_client *c=v;
    if(fd!=1||!c->opened){errno=EBADF;return -1;}
    memset(st,0,sizeof *st);st->st_mode=S_IFCHR;return 0;
}
static int client_close(void *v,int fd)
{
    struct native_client *c=v;int saved=0;
    if(fd!=1||!c->opened){errno=EBADF;return -1;}
    if(!c->fault&&c->session){
        unsigned char reply[TAAU_MAILBOX_BYTES];
        if(c->owned||command(c,TAAU_MB_CLOSE,0,0,NULL,0,reply)||empty_reply(c,reply,0)){
            saved=c->owned?EBUSY:errno;
            if(c->owned)(void)failure(c,saved);
        }
    }
    if(taau_native_dma_close(c->dma)&&!saved)saved=errno;
    c->opened=false;c->dma=NULL;unref(c);
    if(saved){errno=saved;return -1;}return 0;
}
static int client_ioctl(void *v,int fd,unsigned long opcode,void *argument)
{
    struct native_client *c=v;unsigned char reply[TAAU_MAILBOX_BYTES],payload[112]={0};
    if(fd!=1||!c->opened||!argument){errno=EBADF;return -1;}
    if(c->fault){errno=EIO;return -1;}
    if(opcode==TAAU_FRAME_CONFIG){
        const struct taau_frame_config *p=argument;
        if(c->configured||!taau_frame_config_valid(p,MEMORY_BYTES)){errno=EINVAL;return -1;}
        taau_mb_put(payload,0,p->abi_version);
        for(unsigned i=0;i<6;++i){taau_mb_put(payload,2+i*3,p->banks[i].base);taau_mb_put(payload,3+i*3,p->banks[i].stride);taau_mb_put(payload,4+i*3,p->banks[i].capacity);}
        if(command(c,TAAU_MB_CONFIG,0,0,payload,80,reply)||empty_reply(c,reply,0))return -1;
        c->config=*p;c->configured=true;return 0;
    }
    if(!c->configured){errno=EINVAL;return -1;}
    if(opcode==TAAU_TRANSPORT_XFER){
        struct taau_transport_xfer *p=argument;
        if(p->abi_version!=TAAU_TRANSPORT_ABI_VERSION||p->direction>1||p->sequence||p->tag||p->reserved||
           !p->user_ptr||p->bytes<32||p->bytes>NATIVE_XFER_MAX_BYTES||(p->bytes&31u)||(p->ddr_offset&31u)||
           p->ddr_offset>=MEMORY_BYTES||p->bytes>MEMORY_BYTES-p->ddr_offset||c->xfer_sequence==UINT32_MAX||
           (p->direction==TAAU_TRANSPORT_H2C&&!taau_frame_write_allowed(&c->config,c->owned,c->next_bank,p->ddr_offset,p->bytes,MEMORY_BYTES))){errno=EINVAL;return -1;}
        unsigned char downloaded[NATIVE_XFER_MAX_BYTES];
        unsigned char *user=(unsigned char *)(uintptr_t)p->user_ptr;
        for(uint32_t pos=0;pos<p->bytes;){
            const bool write=p->direction==TAAU_TRANSPORT_H2C;
            const uint32_t limit=TAAU_MAILBOX_PAYLOAD;
            const uint32_t n=p->bytes-pos>limit?limit:p->bytes-pos;
            if(command(c,write?TAAU_MB_WRITE:TAAU_MB_READ,p->ddr_offset+pos,write?0:n,
                write?user+pos:NULL,write?n:0,reply))return -1;
            if(write){if(empty_reply(c,reply,n))return -1;}
            else {
                if(taau_mb_get(reply,7)!=n||taau_mb_get(reply,10))return failure(c,EPROTO);
                memcpy(downloaded+pos,reply+TAAU_MAILBOX_HEADER,n);
            }
            pos+=n;
        }
        if(p->direction==TAAU_TRANSPORT_C2H)memcpy(user,downloaded,p->bytes);
        p->sequence=++c->xfer_sequence;p->tag=(uint16_t)p->sequence;return 0;
    }
    if(opcode==TAAU_FRAME_EXEC){
        struct taau_frame_exec *p=argument;
        if(c->owned||!taau_frame_exec_valid(p,&c->config,MEMORY_BYTES,c->have_frame,c->last_frame)){errno=EINVAL;return -1;}
        uint32_t words[21];taau_frame_pack(words,&p->frame);
        for(unsigned i=0;i<21;++i)taau_mb_put(payload,i,words[i]);
        if(command(c,TAAU_MB_EXEC,0,0,payload,112,reply))return -1;
        const struct taau_frame_bank *bank=&c->config.banks[4+c->next_bank];
        const unsigned char *r=reply+TAAU_MAILBOX_HEADER;
        if(taau_mb_get(reply,7)!=24||taau_mb_get(reply,10)||
           taau_mb_get(r,0)!=c->frame_sequence+1u||taau_mb_get(r,1)!=bank->base||
           taau_mb_get(r,2)!=bank->stride||taau_mb_get(r,3)!=bank->capacity||
           taau_mb_get(r,4)!=p->frame.output_width*p->frame.output_height||taau_mb_get(r,5)!=c->next_bank)
            return failure(c,EPROTO);
        p->sequence=++c->frame_sequence;p->output_base=bank->base;p->output_stride=bank->stride;
        p->output_bytes=bank->capacity;p->pixels=taau_mb_get(r,4);p->bank_flags=c->next_bank;
        c->owned=true;c->owned_frame=p->frame.frame_id;return 0;
    }
    if(opcode==TAAU_FRAME_RELEASE){
        const struct taau_frame_release *p=argument;
        if(!c->owned||p->abi_version!=TAAU_FRAME_TRANSPORT_VERSION||p->sequence!=c->frame_sequence||p->frame_id!=c->owned_frame){errno=EINVAL;return -1;}
        taau_mb_put(payload,0,p->abi_version);taau_mb_put(payload,1,p->sequence);
        taau_mb_put(payload,2,(uint32_t)p->frame_id);taau_mb_put(payload,3,(uint32_t)(p->frame_id>>32));
        if(command(c,TAAU_MB_RELEASE,0,0,payload,16,reply)||empty_reply(c,reply,0))return -1;
        c->owned=false;c->last_frame=c->owned_frame;c->have_frame=true;c->next_bank^=1u;return 0;
    }
    errno=ENOTTY;return -1;
}
static int present_buffer(void *v,unsigned slot,struct taau_present_buffer *out)
{
    struct native_client *c=v;
    if (!c->direct || slot>=2u || !out) { errno=EINVAL; return -1; }
    const struct taau_native_frame *frame=&c->frames[slot];
    *out=(struct taau_present_buffer){.fd=frame->fd,.map=frame->map,.size=frame->size,
        .width=TAAU_OUTPUT_WIDTH,.height=frame->surface_height,.stride=frame->stride,
        .content_y=frame->content_y,.slot=slot};
    return 0;
}
static int present_begin(void *v,unsigned slot,uint64_t frame_id)
{
    struct native_client *c=v;
    if (!c->direct || slot>=2u || c->fault) { errno=EINVAL; return -1; }
    if (taau_native_dma_begin_frame(c->dma,slot,frame_id)) return failure(c,errno);
    c->present_slot=slot;
    return 0;
}
#if TAAU_MAILBOX_VERSION == 6u
static int stream_download(struct native_client *c,unsigned slot,uint32_t address,uint32_t bytes)
{
    unsigned char header[TAAU_MAILBOX_BYTES];
    if (command(c,TAAU_MB_READ_STREAM,address,bytes,NULL,0,header)) return -1;
    if (taau_mb_get(header,7) || taau_mb_get(header,10)!=bytes ||
        taau_mb_get(header,11)!=address ||
        taau_mb_get(header,12)!=(uint32_t)c->owned_frame ||
        taau_mb_get(header,13)!=(uint32_t)(c->owned_frame>>32)) return failure(c,EPROTO);

    const uint64_t start=profile_tick(c);
    const uint64_t receive_start=profile_tick(c);
    uint32_t expected_crc=0;
    int rc=taau_native_dma_receive_stream(c->dma,slot,c->owned_frame,0,bytes,header,&expected_crc);
    int error=rc?errno:0;
    uint64_t receive_elapsed=0;
    profile_elapsed(c,&receive_elapsed,receive_start);
    if (c->profile.active) {
        taau_profile_add(&c->profile.c2h_receive_ns,receive_elapsed,&c->profile.overflow);
        taau_profile_add(&c->profile.opcode_receive_ns[TAAU_MB_READ_STREAM],receive_elapsed,
                         &c->profile.overflow);
    }
    if (!rc) {
        const struct taau_native_frame *frame=&c->frames[slot];
        volatile const unsigned char *pixels=(const unsigned char *)frame->map+
            (size_t)frame->content_y*frame->stride;
        const uint64_t crc_start=profile_tick(c);
        const uint32_t crc=taau_payload_crc_update_fenced_ram(UINT32_MAX,pixels,bytes);
        profile_elapsed(c,&c->profile.payload_crc_ns,crc_start);
        if ((crc^UINT32_MAX)!=expected_crc) { error=EILSEQ;rc=-1; }
    }
    uint64_t elapsed=0;
    profile_elapsed(c,&elapsed,start);
    if (c->profile.active) {
        taau_profile_add(&c->profile.commands_ns,elapsed,&c->profile.overflow);
        taau_profile_add(&c->profile.ns[TAAU_MB_READ_STREAM],elapsed,&c->profile.overflow);
    }
    if (rc) return failure(c,error);
#if defined(TAAU_NATIVE_MEMORY_PROBE) && TAAU_NATIVE_MEMORY_PROBE
    if (c->memory_probe) { ++c->probe_chunks;c->probe_bytes+=bytes; }
#endif
    return 0;
}
#endif
static int present_download(void *v,unsigned slot,uint32_t address,uint32_t bytes)
{
    struct native_client *c=v;
    const struct taau_frame_bank *bank=&c->config.banks[4u+c->next_bank];
    if (!c->direct || slot>=2u || slot!=c->present_slot || !c->owned ||
        address!=bank->base || bytes!=TAAU_OUTPUT_WIDTH*TAAU_OUTPUT_HEIGHT*4u ||
        bytes!=bank->capacity || bank->stride!=TAAU_OUTPUT_WIDTH*4u)
        return failure(c,EPROTO);
#if TAAU_MAILBOX_VERSION == 6u
    return stream_download(c,slot,address,bytes);
#else
    const struct taau_native_frame *frame=&c->frames[slot];
    const size_t first=(size_t)frame->content_y*frame->stride;
    for (uint32_t pos=0;pos<bytes;) {
        uint32_t n=bytes-pos;
#if TAAU_MAILBOX_VERSION == 5u
        if (n>TAAU_MAILBOX_RANGE_BYTES) n=TAAU_MAILBOX_RANGE_BYTES;
        const unsigned opcode=TAAU_MB_READ_RANGE;
#else
        if (n>TAAU_MAILBOX_PAYLOAD) n=TAAU_MAILBOX_PAYLOAD;
        const unsigned opcode=TAAU_MB_RAW_READ;
#endif
        c->present_offset=first+pos;
        unsigned char header[TAAU_MAILBOX_BYTES];
        if (command(c,opcode,address+pos,n,NULL,0,header)) return -1;
        pos+=n;
    }
    return 0;
#endif
}
static int present_end(void *v,unsigned slot,uint64_t frame_id,int error)
{
    struct native_client *c=v;
    if (taau_native_dma_end_frame(c->dma,slot,frame_id,error)) return failure(c,errno);
    return 0;
}
static int create_client(struct taau_live **out,const char *path,
    uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh,
    const struct taau_native_dma_io *io,uint64_t nonce,
    bool direct,uint32_t surface_height,uint32_t content_y)
{
    if(out)*out=NULL;
    if(!out||!nonce||!taau_geometry_supported(iw,ih,ow,oh) ||
       (direct && ((TAAU_MAILBOX_VERSION!=4u && TAAU_MAILBOX_VERSION!=5u && TAAU_MAILBOX_VERSION!=6u) || surface_height<720u ||
                   surface_height>768u || content_y>surface_height-720u))) {
        errno=EINVAL;return -1;
    }
    struct native_client *c=calloc(1,sizeof *c);if(!c)return -1;
    c->refs=1;c->nonce=nonce;c->test_io=io;c->next_bank=1;
    c->direct=direct;c->surface_height=surface_height;c->content_y=content_y;
    const struct taau_live_io backend={c,client_open,client_close,client_stat,client_ioctl};
    const int rc=taau_live_create_with_packet_io_limit(out,path,iw,ih,ow,oh,&backend,
                                                     TAAU_MAILBOX_PAYLOAD);
    const int saved=errno;
    if (!rc) {
        const struct taau_live_profile_hooks hooks = {c, profile_begin, profile_end, profile_hardware};
        taau_live_set_profile_hooks(*out, &hooks);
        if (direct) {
            const struct taau_live_present_hooks present={c,present_buffer,present_begin,
                                                          present_download,present_end};
            taau_live_set_present_hooks(*out,&present);
        }
    }
    unref(c);errno=saved;return rc;
}
int taau_native_live_create_with_io(struct taau_live **out,const char *path,
    uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh,const struct taau_native_dma_io *io,uint64_t nonce)
{
    return create_client(out,path,iw,ih,ow,oh,io,nonce,false,0,0);
}
int taau_native_live_create_present_with_io(struct taau_live **out,const char *path,
    uint32_t surface_height,uint32_t content_y,const struct taau_native_dma_io *io,uint64_t nonce)
{ return create_client(out,path,640u,360u,1280u,720u,io,nonce,true,surface_height,content_y); }

int taau_native_live_create_present(struct taau_live **out,const char *path,
                                    uint32_t surface_height,uint32_t content_y)
{
    if (out) *out=NULL;
    if (!out || surface_height<720u || surface_height>768u ||
        content_y>surface_height-720u) { errno=EINVAL;return -1; }
    if (TAAU_MAILBOX_VERSION!=4u && TAAU_MAILBOX_VERSION!=5u && TAAU_MAILBOX_VERSION!=6u) { errno=ENOTSUP;return -1; }
    uint64_t nonce;
    const ssize_t n=getrandom(&nonce,sizeof nonce,0);
    if(n!=(ssize_t)sizeof nonce||!nonce){if(n>=0)errno=EIO;return -1;}
    return taau_native_live_create_present_with_io(out,path,surface_height,content_y,NULL,nonce);
}
int taau_native_live_create(struct taau_live **out,const char *path,uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh)
{
    uint64_t nonce;
    if(out)*out=NULL;
    if(!out||!taau_geometry_supported(iw,ih,ow,oh)){errno=EINVAL;return -1;}
    const ssize_t n=getrandom(&nonce,sizeof nonce,0);
    if(n!=(ssize_t)sizeof nonce||!nonce){if(n>=0)errno=EIO;return -1;}
    return taau_native_live_create_with_io(out,path,iw,ih,ow,oh,NULL,nonce);
}

#if defined(TAAU_NATIVE_MEMORY_PROBE) && TAAU_NATIVE_MEMORY_PROBE
struct taau_native_memory_probe {
    struct native_client *client;
    int error;
    bool read_complete, cpu_read;
};

static int probe_ready(struct taau_native_memory_probe *probe)
{
    if (!probe) { errno=EINVAL; return -1; }
    if (probe->error) { errno=probe->error; return -1; }
    return 0;
}

static int probe_failure(struct taau_native_memory_probe *probe, int error)
{
    if (!probe->error) probe->error=error?error:EIO;
    return failure(probe->client,probe->error);
}

static bool probe_span(uint32_t offset, size_t count)
{
    return count>=32u && !(offset&31u) && !(count&31u) &&
        offset<TAAU_MEMORY_PROBE_WINDOW_BYTES &&
        count<=TAAU_MEMORY_PROBE_WINDOW_BYTES-offset;
}

int taau_native_memory_probe_create_with_io(struct taau_native_memory_probe **out,
    const char *path, const struct taau_native_dma_io *io, uint64_t nonce)
{
    if (out) *out=NULL;
    if (!out || !path || !*path || !nonce) { errno=EINVAL; return -1; }
    struct taau_native_memory_probe *probe=calloc(1,sizeof *probe);
    if (!probe) return -1;
    struct native_client *c=calloc(1,sizeof *c);
    if (!c) { free(probe); return -1; }
    probe->client=c;
    c->refs=1; c->nonce=nonce; c->test_io=io; c->next_bank=1;
    c->direct=true; c->memory_probe=true; c->surface_height=720u;
    if (client_open(c,path,O_RDWR|O_CLOEXEC)<0) goto fail;
    /* CONFIG establishes the normal validated session, but these tiny banks
     * are never executed. The diagnostic lease owns a separate fixed window. */
    struct taau_frame_config config={.abi_version=TAAU_FRAME_TRANSPORT_VERSION};
    for (unsigned i=0;i<6u;++i)
        config.banks[i]=(struct taau_frame_bank){UINT32_C(0x01000000)+i*32u,32u,32u};
    if (client_ioctl(c,1,TAAU_FRAME_CONFIG,&config)) goto fail;
    *out=probe;
    return 0;
fail: {
    const int saved=errno?errno:EIO;
    if (c->opened) (void)client_close(c,1);
    unref(c);
    free(probe);
    errno=saved;
    return -1;
}
}

int taau_native_memory_probe_create(struct taau_native_memory_probe **out, const char *path)
{
    if (out) *out=NULL;
    if (!out || !path || !*path) { errno=EINVAL; return -1; }
    uint64_t nonce;
    const ssize_t bytes=getrandom(&nonce,sizeof nonce,0);
    if (bytes!=(ssize_t)sizeof nonce || !nonce) {
        if (bytes>=0) errno=EIO;
        return -1;
    }
    return taau_native_memory_probe_create_with_io(out,path,NULL,nonce);
}

int taau_native_memory_probe_write(struct taau_native_memory_probe *probe,
    uint32_t offset, const void *bytes, size_t count)
{
    if (probe_ready(probe)) return -1;
    struct native_client *c=probe->client;
    if (!bytes || !probe_span(offset,count)) { errno=EINVAL; return -1; }
    if (c->owned) { errno=EBUSY; return -1; }
    const unsigned char *source=bytes;
    for (size_t position=0;position<count;) {
        const uint32_t address=TAAU_MEMORY_PROBE_WINDOW_BASE+offset+(uint32_t)position;
        size_t part=count-position;
        if (part>TAAU_MAILBOX_PAYLOAD) part=TAAU_MAILBOX_PAYLOAD;
        const uint32_t page_left=4096u-(address&4095u);
        if (part>page_left) part=page_left;
        unsigned char reply[TAAU_MAILBOX_BYTES];
        if (command(c,TAAU_MB_WRITE,address,0,source+position,(uint32_t)part,reply) ||
            empty_reply(c,reply,(uint32_t)part)) return probe_failure(probe,errno);
        position+=part;
    }
    return 0;
}

int taau_native_memory_probe_read_small(struct taau_native_memory_probe *probe,
    uint32_t offset, void *bytes, size_t count)
{
    if (probe_ready(probe)) return -1;
    if (!bytes || !probe_span(offset,count) || count>TAAU_MAILBOX_PAYLOAD ||
        count>4096u-((TAAU_MEMORY_PROBE_WINDOW_BASE+offset)&4095u)) {
        errno=EINVAL; return -1;
    }
    struct native_client *c=probe->client;
    unsigned char reply[TAAU_MAILBOX_BYTES];
    if (command(c,TAAU_MB_READ,TAAU_MEMORY_PROBE_WINDOW_BASE+offset,(uint32_t)count,
                NULL,0,reply)) return probe_failure(probe,errno);
    if (taau_mb_get(reply,7)!=count || taau_mb_get(reply,10))
        return probe_failure(probe,EPROTO);
    memcpy(bytes,reply+TAAU_MAILBOX_HEADER,count);
    return 0;
}

int taau_native_memory_probe_lease(struct taau_native_memory_probe *probe, uint64_t frame_id)
{
    if (probe_ready(probe)) return -1;
    struct native_client *c=probe->client;
    if (!frame_id || (c->have_frame && frame_id<=c->last_frame) ||
        c->frame_sequence==UINT32_MAX) { errno=EINVAL; return -1; }
    if (c->owned || probe->cpu_read) { errno=EBUSY; return -1; }
    unsigned char payload[16]={0}, reply[TAAU_MAILBOX_BYTES];
    taau_mb_put(payload,0,1u);
    taau_mb_put(payload,1,(uint32_t)frame_id);
    taau_mb_put(payload,2,(uint32_t)(frame_id>>32));
    if (command(c,MEMORY_PROBE_LEASE_OPCODE,0,0,payload,sizeof payload,reply) ||
        empty_reply(c,reply,c->frame_sequence+1u)) return probe_failure(probe,errno);
    ++c->frame_sequence;
    c->owned=true; c->owned_frame=frame_id;
    probe->read_complete=false;
    return 0;
}

static void probe_profile_finish(struct native_client *c,
    struct taau_native_memory_probe_stats *stats)
{
    struct native_measure *p=&c->profile;
    bool overflow=p->overflow || stats->dma.overflow;
    uint64_t components=0;
    taau_profile_add(&components,p->prep_crc_ns,&overflow);
    taau_profile_add(&components,p->h2c_echo_ns,&overflow);
    taau_profile_add(&components,p->c2h_receive_ns,&overflow);
    taau_profile_add(&components,p->pause_ns,&overflow);
    stats->timing=(struct taau_native_memory_probe_timing){
        .commands_ns=p->commands_ns,
        .prep_crc_ns=p->prep_crc_ns,
        .h2c_echo_ns=p->h2c_echo_ns,
        .c2h_receive_ns=p->c2h_receive_ns,
        .pause_ns=p->pause_ns,
        .validation_and_other_ns=components<=p->commands_ns?p->commands_ns-components:0,
        .payload_crc_ns=p->payload_crc_ns,
        .valid=p->valid && !overflow && components<=p->commands_ns,
        .overflow=overflow,
    };
    p->active=false;
}

int taau_native_memory_probe_read_all(struct taau_native_memory_probe *probe,
    struct taau_native_memory_probe_stats *stats)
{
    if (stats) memset(stats,0,sizeof *stats);
    if (probe_ready(probe)) return -1;
    if (!stats) { errno=EINVAL; return -1; }
    struct native_client *c=probe->client;
    if (!c->owned || probe->read_complete || probe->cpu_read) { errno=EBUSY; return -1; }
    profile_begin(c,c->owned_frame);
    c->probe_chunks=0; c->probe_bytes=0;
    int rc=present_begin(c,0,c->owned_frame);
#if TAAU_MAILBOX_VERSION == 6u
    if (!rc) rc=stream_download(c,0,TAAU_MEMORY_PROBE_DATA_BASE,TAAU_MEMORY_PROBE_DATA_BYTES);
#else
    for (uint32_t position=0;!rc && position<TAAU_MEMORY_PROBE_DATA_BYTES;) {
        uint32_t bytes=TAAU_MEMORY_PROBE_DATA_BYTES-position;
        if (bytes>TAAU_MAILBOX_RANGE_BYTES) bytes=TAAU_MAILBOX_RANGE_BYTES;
        c->present_offset=position;
        unsigned char reply[TAAU_MAILBOX_BYTES];
        rc=command(c,TAAU_MB_READ_RANGE,TAAU_MEMORY_PROBE_DATA_BASE+position,bytes,NULL,0,reply);
        if (!rc) position+=bytes;
    }
#endif
    if (!rc) rc=present_end(c,0,c->owned_frame,0);
    const int saved=errno;
    taau_native_dma_profile_end(c->dma,&stats->dma);
    probe_profile_finish(c,stats);
    stats->range_commands=c->profile.calls[TAAU_MB_READ_RANGE];
#if TAAU_MAILBOX_VERSION == 6u
    stats->stream_commands=c->profile.calls[TAAU_MB_READ_STREAM];
#endif
    stats->raw_read_commands=c->profile.calls[TAAU_MB_RAW_READ];
    stats->exec_commands=c->profile.calls[TAAU_MB_EXEC];
    stats->reply_chunks=c->probe_chunks; stats->output_bytes=c->probe_bytes;
    stats->mailbox_polls=c->profile.polls;
    if (rc) return probe_failure(probe,saved);
    if (stats->raw_read_commands || stats->exec_commands ||
#if TAAU_MAILBOX_VERSION == 6u
        stats->stream_commands!=1u || stats->range_commands || stats->reply_chunks!=1u ||
#else
        stats->range_commands!=59u || stats->reply_chunks!=1226u ||
#endif
        stats->output_bytes!=TAAU_MEMORY_PROBE_DATA_BYTES)
        return probe_failure(probe,EPROTO);
    probe->read_complete=true;
    return 0;
}

static int probe_cpu_sync(struct taau_native_memory_probe *probe, uint64_t flags)
{
    struct native_client *c=probe->client;
    struct dma_buf_sync sync={.flags=flags};
    return c->test_io?c->test_io->ioctl(c->test_io->opaque,c->frames[0].fd,DMA_BUF_IOCTL_SYNC,&sync):
                      ioctl(c->frames[0].fd,DMA_BUF_IOCTL_SYNC,&sync);
}

int taau_native_memory_probe_mapping(struct taau_native_memory_probe *probe,
    struct taau_native_memory_probe_view *out)
{
    if (out) memset(out,0,sizeof *out);
    if (probe_ready(probe)) return -1;
    if (!out) { errno=EINVAL; return -1; }
    if (!probe->read_complete || !probe->client->owned) { errno=EBUSY; return -1; }
    if (!probe->cpu_read) {
        if (probe_cpu_sync(probe,DMA_BUF_SYNC_START|DMA_BUF_SYNC_READ))
            return probe_failure(probe,errno);
        probe->cpu_read=true;
    }
    out->pixels=probe->client->frames[0].map;
    out->bytes=TAAU_MEMORY_PROBE_DATA_BYTES;
    return 0;
}

static int probe_end_cpu_read(struct taau_native_memory_probe *probe)
{
    if (!probe->cpu_read) return 0;
    probe->cpu_read=false;
    if (probe_cpu_sync(probe,DMA_BUF_SYNC_END|DMA_BUF_SYNC_READ))
        return probe_failure(probe,errno);
    return 0;
}

int taau_native_memory_probe_release(struct taau_native_memory_probe *probe)
{
    if (probe_ready(probe)) return -1;
    struct native_client *c=probe->client;
    if (!c->owned) { errno=EINVAL; return -1; }
    if (probe_end_cpu_read(probe)) return -1;
    struct taau_frame_release release={.abi_version=TAAU_FRAME_TRANSPORT_VERSION,
                                      .sequence=c->frame_sequence,.frame_id=c->owned_frame};
    if (client_ioctl(c,1,TAAU_FRAME_RELEASE,&release)) return probe_failure(probe,errno);
    probe->read_complete=false;
    return 0;
}

int taau_native_memory_probe_abort(struct taau_native_memory_probe *probe, int error)
{
    if (probe_ready(probe)) return -1;
    if (error<0 || error>4095) { errno=EINVAL; return -1; }
    return probe_failure(probe,error);
}

int taau_native_memory_probe_close(struct taau_native_memory_probe *probe)
{
    if (!probe) { errno=EINVAL; return -1; }
    struct native_client *c=probe->client;
    int saved=probe->error;
    if (probe_end_cpu_read(probe) && !saved) saved=errno?errno:EIO;
    if (!probe->error && c->owned && taau_native_memory_probe_release(probe) && !saved)
        saved=errno?errno:EIO;
    if (client_close(c,1) && !saved) saved=errno?errno:EIO;
    unref(c);
    free(probe);
    if (saved) { errno=saved; return -1; }
    return 0;
}
#endif
