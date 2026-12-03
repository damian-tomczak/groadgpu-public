/* SPDX-License-Identifier: GPL-2.0 */
/* Check exact-WAIT counting and the retained control-reply polling policy. */
#define taau_native_dma_echo fixture_echo
#define taau_native_dma_receive fixture_receive
#define taau_native_dma_receive_frame fixture_receive_frame
#define taau_native_dma_abort fixture_abort
#define taau_native_dma_diagnostic_command fixture_diagnostic_command
#define taau_native_dma_diagnostic_reply fixture_diagnostic_reply
#ifndef NATIVE_LIVE_SOURCE
#define NATIVE_LIVE_SOURCE "taau_native_live.c"
#endif
#include NATIVE_LIVE_SOURCE

static unsigned checks;
#define CHECK(condition) do { ++checks; if (!(condition)) { \
    fprintf(stderr,"write-wait line %d: %s\n",__LINE__,#condition); exit(1); \
} } while (0)

enum reply_kind { EXACT_WAIT, MATCHING_BUSY, UNMATCHED, TERMINAL_ERROR, CORRUPT };
enum clock_defect { CLOCK_GOOD, CLOCK_NEGATIVE, CLOCK_DEADLINE };

struct fixture {
    unsigned char request[TAAU_MAILBOX_BYTES];
    unsigned echoes, receives, aborts, pauses, now_calls;
    unsigned first_pause_receive, phase_now_calls[40];
    unsigned waits;
    enum reply_kind first_reply;
    enum clock_defect clock_defect;
    bool fail_pause, error_after_wait;
    int64_t time, step;
};

struct taau_native_dma { struct fixture *fixture; };

static int64_t fixture_now(void *opaque)
{
    struct fixture *fixture=opaque;
    ++fixture->now_calls;
    CHECK(fixture->receives<40u);
    const unsigned phase=++fixture->phase_now_calls[fixture->receives];
    /* The first post-receive sample checks the command deadline. The next
     * sample checks that deadline before another fresh DMA attempt. */
    if (fixture->receives==1u && phase==2u) {
        if (fixture->clock_defect==CLOCK_NEGATIVE) return INT64_MIN;
        if (fixture->clock_defect==CLOCK_DEADLINE) return INT64_C(2000000000);
    }
    const int64_t result=fixture->time;
    CHECK(fixture->step>=0 && fixture->time<=INT64_MAX-fixture->step);
    fixture->time+=fixture->step;
    return result;
}

static int fixture_pause(void *opaque)
{
    struct fixture *fixture=opaque;
    if (!fixture->pauses) fixture->first_pause_receive=fixture->receives;
    ++fixture->pauses;
    if (fixture->fail_pause) { errno=EINTR; return -1; }
    fixture->time+=100000;
    return 0;
}

int fixture_echo(struct taau_native_dma *dma,const void *request,size_t bytes)
{
    struct fixture *fixture=dma->fixture;
    CHECK(bytes==TAAU_MAILBOX_BYTES && fixture->echoes==0u);
    CHECK(taau_mb_get(request,0)==TAAU_MAILBOX_REQUEST);
    CHECK(taau_mb_get(request,14)==taau_mb_crc(request));
    memcpy(fixture->request,request,bytes);
    ++fixture->echoes;
    return 0;
}

int fixture_abort(struct taau_native_dma *dma,int error)
{
    ++dma->fixture->aborts;
    errno=error;
    return -1;
}

int fixture_receive(struct taau_native_dma *dma,void *destination,size_t bytes,
                    taau_native_dma_accept accept,void *opaque)
{
    struct fixture *fixture=dma->fixture;
    CHECK(bytes==TAAU_MAILBOX_BYTES && fixture->echoes==1u);
    unsigned char reply[TAAU_MAILBOX_BYTES]={0};
    ++fixture->receives;
    CHECK(fixture->receives<40u);
    const bool waiting=fixture->receives<=fixture->waits;
    if (waiting && fixture->first_reply==EXACT_WAIT) {
        for (size_t i=0;i<bytes;++i) reply[i]=(unsigned char)~fixture->request[i];
    } else {
        memcpy(reply,fixture->request,TAAU_MAILBOX_HEADER);
        taau_mb_put(reply,0,TAAU_MAILBOX_REPLY);
        taau_mb_put(reply,6,TAAU_MB_DONE);
        taau_mb_put(reply,7,0);
        if (waiting && fixture->first_reply==MATCHING_BUSY)
            taau_mb_put(reply,6,TAAU_MB_BUSY);
        if (waiting && fixture->first_reply==UNMATCHED)
            taau_mb_put(reply,2,taau_mb_get(reply,2)^1u);
        if ((waiting && fixture->first_reply==TERMINAL_ERROR) ||
            (!waiting && fixture->error_after_wait))
            taau_mb_put(reply,6,TAAU_MB_ERROR);
        taau_mb_seal(reply);
        if (waiting && fixture->first_reply==CORRUPT) reply[bytes-1u]^=1u;
    }
    if (accept(opaque,reply,bytes)!=1) return fixture_abort(dma,EILSEQ);
    memcpy(destination,reply,bytes);
    return 0;
}

int fixture_receive_frame(struct taau_native_dma *dma,unsigned slot,size_t offset,
                          size_t bytes,const unsigned char header[64])
{
    (void)dma; (void)slot; (void)offset; (void)bytes; (void)header;
    CHECK(false);
    return -1;
}

/* These public entry points are referenced by the production client's static
 * operation table. The fixture calls command_impl directly and rejects any
 * accidental path to device construction or frame ownership. */
void taau_native_dma_profile_begin(struct taau_native_dma *dma)
{ (void)dma; CHECK(false); }
void taau_native_dma_profile_end(struct taau_native_dma *dma,struct taau_native_dma_profile *profile)
{ (void)dma; (void)profile; CHECK(false); }
int taau_native_dma_open(struct taau_native_dma **out,const char *device,unsigned timeout)
{ (void)out; (void)device; (void)timeout; CHECK(false); return -1; }
int taau_native_dma_open_with_io(struct taau_native_dma **out,const char *device,unsigned timeout,
                                const struct taau_native_dma_io *io)
{ (void)out; (void)device; (void)timeout; (void)io; CHECK(false); return -1; }
int taau_native_dma_export_frame(struct taau_native_dma *dma,unsigned slot,uint32_t height,
                                uint32_t content_y,struct taau_native_frame *frame)
{ (void)dma; (void)slot; (void)height; (void)content_y; (void)frame; CHECK(false); return -1; }
int taau_native_dma_begin_frame(struct taau_native_dma *dma,unsigned slot,uint64_t frame_id)
{ (void)dma; (void)slot; (void)frame_id; CHECK(false); return -1; }
int taau_native_dma_end_frame(struct taau_native_dma *dma,unsigned slot,uint64_t frame_id,int error)
{ (void)dma; (void)slot; (void)frame_id; (void)error; CHECK(false); return -1; }
int taau_native_dma_stream_supported(const struct taau_native_dma *dma)
{ (void)dma; CHECK(false); return -1; }
int taau_native_dma_receive_stream(struct taau_native_dma *dma,unsigned slot,uint64_t frame_id,
                                  size_t offset,size_t bytes,const unsigned char header[64],
                                  uint32_t *crc)
{ (void)dma; (void)slot; (void)frame_id; (void)offset; (void)bytes; (void)header; (void)crc; CHECK(false); return -1; }
int taau_native_dma_close(struct taau_native_dma *dma)
{ (void)dma; CHECK(false); return -1; }

void fixture_diagnostic_command(struct taau_native_dma *dma,uint32_t opcode,
                                uint64_t nonce,uint64_t sequence)
{
    (void)dma; (void)opcode; (void)nonce;
    CHECK(sequence==1u);
}

void fixture_diagnostic_reply(struct taau_native_dma *dma,
                              enum taau_native_reply_observation observation)
{
    CHECK(dma->fixture->receives>0u);
    CHECK(observation!=TAAU_NATIVE_REPLY_UNKNOWN);
}

static struct native_client client(struct fixture *fixture,struct taau_native_dma *dma,
                                    struct taau_native_dma_io *io,bool profile)
{
    dma->fixture=fixture;
    *io=(struct taau_native_dma_io){.opaque=fixture,.now_ns=fixture_now,.pause=fixture_pause};
    struct native_client result={.dma=dma,.test_io=io,.nonce=UINT64_C(0x123456789abcdef0)};
    result.profile.active=profile;
    result.profile.valid=profile;
    return result;
}

static int issue(struct native_client *client,unsigned opcode)
{
    unsigned char payload[32]={0},reply[TAAU_MAILBOX_BYTES];
    return command_impl(client,opcode,0,0,payload,sizeof payload,reply);
}

static void success(unsigned opcode,enum reply_kind reply,unsigned waits,bool profile)
{
    struct fixture fixture={.step=1000,.first_reply=reply,.waits=waits};
    struct taau_native_dma dma;
    struct taau_native_dma_io io;
    struct native_client state=client(&fixture,&dma,&io,profile);
    errno=EDOM;
    CHECK(!issue(&state,opcode));
    CHECK(fixture.echoes==1u && fixture.receives==waits+1u && !fixture.aborts);
    CHECK(!state.fault && state.sequence==1u && errno==EDOM);
    const bool modern=TAAU_MAILBOX_VERSION==6u;
    if (waits) CHECK(fixture.phase_now_calls[1]==2u);
    if (opcode==TAAU_MB_WRITE && modern) {
        const unsigned pacing_samples=(unsigned)((WRITE_FIRST_REPLY_PACING_NS+999)/1000)+1u;
        CHECK(fixture.phase_now_calls[0]==pacing_samples+2u);
    }
    else CHECK(fixture.phase_now_calls[0]==2u);
    CHECK(!fixture.pauses);
    CHECK(state.profile.write_echo_wait_replies==
          (profile && opcode==TAAU_MB_WRITE && reply==EXACT_WAIT?waits:0u));
}

static void clock_and_failure(enum clock_defect defect)
{
    struct fixture fixture={.step=1000,.first_reply=EXACT_WAIT,.waits=1,
                            .clock_defect=defect};
    struct taau_native_dma dma;
    struct taau_native_dma_io io;
    struct native_client state=client(&fixture,&dma,&io,true);
    const int error=defect==CLOCK_DEADLINE?ETIMEDOUT:EIO;
    CHECK(issue(&state,TAAU_MB_WRITE)==-1 && errno==error);
    CHECK(fixture.echoes==1u && fixture.receives==1u && fixture.aborts==1u);
    CHECK(state.fault && state.profile.write_echo_wait_replies==1u);
    CHECK(issue(&state,TAAU_MB_WRITE)==-1 && errno==EIO);
    CHECK(fixture.echoes==1u && fixture.receives==1u && fixture.aborts==1u);
}

static void terminal_failure(enum reply_kind kind,bool after_wait)
{
    struct fixture fixture={.step=1000,.first_reply=kind,.waits=1,
                            .error_after_wait=after_wait};
    struct taau_native_dma dma;
    struct taau_native_dma_io io;
    struct native_client state=client(&fixture,&dma,&io,true);
    const int error=kind==CORRUPT?EILSEQ:EIO;
    CHECK(issue(&state,TAAU_MB_WRITE)==-1 && errno==error);
    CHECK(fixture.echoes==1u && fixture.receives==(after_wait?2u:1u));
    CHECK(state.fault && fixture.aborts==1u);
    CHECK(state.profile.write_echo_wait_replies==(after_wait?1u:0u));
    CHECK(issue(&state,TAAU_MB_WRITE)==-1 && errno==EIO);
    CHECK(fixture.echoes==1u && fixture.aborts==1u);
}

static void frozen_clock(int64_t step)
{
    struct fixture fixture={.step=step,.first_reply=EXACT_WAIT,.waits=1};
    struct taau_native_dma dma;
    struct taau_native_dma_io io;
    struct native_client state=client(&fixture,&dma,&io,false);
    CHECK(!issue(&state,TAAU_MB_WRITE));
    const bool modern=TAAU_MAILBOX_VERSION==6u;
    CHECK(fixture.now_calls==(modern?4101u:5u));
    CHECK(fixture.echoes==1u && fixture.receives==2u && !fixture.aborts);
}

static void slow_backoff(bool interrupted)
{
    struct fixture fixture={.step=1000,.first_reply=EXACT_WAIT,.waits=33,
                            .fail_pause=interrupted};
    struct taau_native_dma dma;
    struct taau_native_dma_io io;
    struct native_client state=client(&fixture,&dma,&io,true);
    const int result=issue(&state,TAAU_MB_WRITE);
    CHECK(result==(interrupted?-1:0));
    CHECK(fixture.pauses==1u && fixture.first_pause_receive==33u && fixture.echoes==1u);
    CHECK(fixture.receives==(interrupted?33u:34u));
    CHECK(fixture.aborts==(interrupted?1u:0u));
    CHECK(state.profile.write_echo_wait_replies==33u);
    if (interrupted) CHECK(errno==EINTR && state.fault);
}

static void counter_overflow(void)
{
    struct fixture fixture={.step=1000,.first_reply=EXACT_WAIT,.waits=1};
    struct taau_native_dma dma;
    struct taau_native_dma_io io;
    struct native_client state=client(&fixture,&dma,&io,true);
    state.profile.write_echo_wait_replies=UINT64_MAX;
    CHECK(!issue(&state,TAAU_MB_WRITE));
    CHECK(state.profile.write_echo_wait_replies==UINT64_MAX && state.profile.overflow);
}

struct pacing_test_clock {
    int64_t time,step,injected;
    unsigned calls,inject_at;
};

static int64_t pacing_test_now(void *opaque)
{
    struct pacing_test_clock *clock=opaque;
    ++clock->calls;
    if (clock->calls==clock->inject_at) return clock->injected;
    const int64_t result=clock->time;
    if (clock->time<=INT64_MAX-clock->step) clock->time+=clock->step;
    return result;
}

static void first_reply_pacing(void)
{
    const int64_t pacing=WRITE_FIRST_REPLY_PACING_NS;
    const int64_t deadline=100+pacing+10000;
    struct pacing_test_clock clock={.time=100,.step=1000};
    const struct taau_native_dma_io io={.opaque=&clock,.now_ns=pacing_test_now};
    struct native_client state={.test_io=&io};
    const unsigned other_ops[]={TAAU_MB_OPEN,TAAU_MB_CONFIG,TAAU_MB_READ,
        TAAU_MB_EXEC,TAAU_MB_RELEASE,TAAU_MB_CLOSE,TAAU_MB_PROFILE,
        TAAU_MB_RAW_READ,TAAU_MB_READ_RANGE,TAAU_MB_READ_STREAM};
    for (size_t i=0;i<sizeof other_ops/sizeof other_ops[0];++i) {
        errno=EDOM;
        CHECK(!pace_first_write_reply(&state,other_ops[i],100,deadline));
        CHECK(!clock.calls && errno==EDOM);
    }
    errno=EDOM;
    CHECK(!pace_first_write_reply(&state,TAAU_MB_WRITE,100,deadline));
    CHECK(errno==EDOM);
    if (TAAU_MAILBOX_VERSION!=6u) {
        CHECK(!clock.calls);
        return;
    }
    const unsigned expected=(unsigned)((pacing+999)/1000)+1u;
    CHECK(clock.calls==expected && clock.time==100+(int64_t)expected*1000);
    clock=(struct pacing_test_clock){.time=100};
    CHECK(!pace_first_write_reply(&state,TAAU_MB_WRITE,100,deadline));
    CHECK(clock.calls==WRITE_FIRST_REPLY_MAX_CLOCK_READS && clock.time==100);
    clock=(struct pacing_test_clock){.time=100,.step=1};
    CHECK(!pace_first_write_reply(&state,TAAU_MB_WRITE,100,deadline));
    const unsigned fine_samples=pacing<(int64_t)WRITE_FIRST_REPLY_MAX_CLOCK_READS ?
        (unsigned)pacing+1u : WRITE_FIRST_REPLY_MAX_CLOCK_READS;
    CHECK(clock.calls==fine_samples && clock.time==100+(int64_t)fine_samples);

    clock=(struct pacing_test_clock){.time=99};
    CHECK(pace_first_write_reply(&state,TAAU_MB_WRITE,100,deadline)==-1);
    CHECK(errno==EIO && clock.calls==1u);
    const int64_t defects[]={1099,-1};
    for (size_t i=0;i<sizeof defects/sizeof defects[0];++i) {
        clock=(struct pacing_test_clock){.time=100,.step=1000,.inject_at=3,.injected=defects[i]};
        CHECK(pace_first_write_reply(&state,TAAU_MB_WRITE,100,deadline)==-1);
        CHECK(errno==EIO && clock.calls==3u);
    }
    clock=(struct pacing_test_clock){.time=deadline};
    CHECK(pace_first_write_reply(&state,TAAU_MB_WRITE,100,deadline)==-1);
    CHECK(errno==ETIMEDOUT && clock.calls==1u);
    clock=(struct pacing_test_clock){.time=100,.step=1000};
    CHECK(pace_first_write_reply(&state,TAAU_MB_WRITE,100,4100)==-1);
    CHECK(errno==ETIMEDOUT && clock.calls==5u);

    clock=(struct pacing_test_clock){.time=INT64_MAX-pacing-1000,.step=1000};
    CHECK(!pace_first_write_reply(&state,TAAU_MB_WRITE,clock.time-1000,INT64_MAX));
    CHECK(clock.calls==expected);
    clock=(struct pacing_test_clock){.time=INT64_MAX-3000,.step=1000};
    CHECK(pace_first_write_reply(&state,TAAU_MB_WRITE,clock.time-1000,INT64_MAX)==-1);
    CHECK(errno==ETIMEDOUT && clock.calls==4u);
}

int main(void)
{
    first_reply_pacing();
    success(TAAU_MB_WRITE,EXACT_WAIT,0,true);
    success(TAAU_MB_WRITE,EXACT_WAIT,1,true);
    success(TAAU_MB_WRITE,EXACT_WAIT,2,true);
    success(TAAU_MB_WRITE,EXACT_WAIT,1,false);
    success(TAAU_MB_WRITE,MATCHING_BUSY,1,true);
    success(TAAU_MB_WRITE,UNMATCHED,1,true);
    success(TAAU_MB_READ,EXACT_WAIT,1,true);
    success(TAAU_MB_CONFIG,EXACT_WAIT,1,true);
    frozen_clock(0); frozen_clock(1);
    clock_and_failure(CLOCK_NEGATIVE);
    clock_and_failure(CLOCK_DEADLINE);
    terminal_failure(TERMINAL_ERROR,false);
    terminal_failure(CORRUPT,false);
    terminal_failure(EXACT_WAIT,true);
    slow_backoff(false); slow_backoff(true);
    counter_overflow();
    printf("{\"result\":\"pass\",\"checks\":%u,\"wire_version\":%u,\"hardware_executed\":false}\n",
           checks,TAAU_MAILBOX_VERSION);
    return 0;
}
