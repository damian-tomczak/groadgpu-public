/* SPDX-License-Identifier: GPL-2.0 */
#define _DEFAULT_SOURCE
#include "taau_native_live_test.h"
#include "taau_native_mailbox.h"
#include "taau_live_test.h"
#include "../include/taau_geometry.h"
#define IW TAAU_INPUT_WIDTH
#define IH TAAU_INPUT_HEIGHT
#define OW TAAU_OUTPUT_WIDTH
#define OH TAAU_OUTPUT_HEIGHT
#include "../vendor/gowin_pcie_demo/include/gowin_pcie_bar_drv_uapi.h"
#include "../vendor/gowin_pcie_demo/include/gowin_native_dma_uapi.h"
#include "../include/taau_frame_transport.h"
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include "../include/taau_profile.h"
#include "taau_profile_log.h"
#include "taau_profile_support.h"

static unsigned checks;
#define CHECK(x) do{++checks;if(!(x)){fprintf(stderr,"line %d: %s\n",__LINE__,#x);exit(1);}}while(0)
#ifdef TAAU_NATIVE_ECHO_COMPARE_TEST
extern bool taau_native_echo_compare_for_test(const unsigned char *,
                                              const unsigned char *, size_t);
extern int taau_native_write_pacing_for_test(const struct taau_native_dma_io *,
                                             unsigned,int64_t,int64_t);

struct pacing_clock {
    int64_t time,step,injected;
    unsigned calls,inject_at;
};

static int64_t pacing_now(void *opaque)
{
    struct pacing_clock *clock=opaque;
    ++clock->calls;
    if(clock->calls==clock->inject_at)return clock->injected;
    const int64_t result=clock->time;
    if(clock->time<=INT64_MAX-clock->step)clock->time+=clock->step;
    return result;
}

static void first_write_pacing_regressions(void)
{
    struct pacing_clock clock={.time=100,.step=1000};
    const struct taau_native_dma_io io={.opaque=&clock,.now_ns=pacing_now};
    const unsigned other_ops[]={TAAU_MB_OPEN,TAAU_MB_CONFIG,TAAU_MB_READ,
        TAAU_MB_EXEC,TAAU_MB_RELEASE,TAAU_MB_CLOSE,TAAU_MB_PROFILE,
        TAAU_MB_RAW_READ,TAAU_MB_READ_RANGE,TAAU_MB_READ_STREAM};
    for(size_t i=0;i<sizeof other_ops/sizeof other_ops[0];++i){
        errno=EDOM;
        CHECK(!taau_native_write_pacing_for_test(&io,other_ops[i],100,10000));
        CHECK(!clock.calls && errno==EDOM);
    }
    errno=EDOM;
    CHECK(!taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,100,10000));
    CHECK(errno==EDOM);
    if(TAAU_MAILBOX_VERSION!=6u){CHECK(!clock.calls);return;}
    CHECK(clock.calls==6 && clock.time==6100);

    /* Optional pacing ends after a finite number of samples even when the
     * clock resolution supplies no progress. It never substitutes for ACK. */
    clock=(struct pacing_clock){.time=100};
    CHECK(!taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,100,10000));
    CHECK(clock.calls==4096 && clock.time==100);
    clock=(struct pacing_clock){.time=100,.step=1};
    CHECK(!taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,100,10000));
    CHECK(clock.calls==4096 && clock.time==4196);

    clock=(struct pacing_clock){.time=99};
    errno=0;
    CHECK(taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,100,10000)==-1);
    CHECK(errno==EIO && clock.calls==1);
    clock=(struct pacing_clock){.time=100,.step=1000,.inject_at=3,.injected=1099};
    errno=0;
    CHECK(taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,100,10000)==-1);
    CHECK(errno==EIO && clock.calls==3);
    clock=(struct pacing_clock){.time=100,.step=1000,.inject_at=3,.injected=-1};
    errno=0;
    CHECK(taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,100,10000)==-1);
    CHECK(errno==EIO && clock.calls==3);
    clock=(struct pacing_clock){.time=10000};
    errno=0;
    CHECK(taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,100,10000)==-1);
    CHECK(errno==ETIMEDOUT && clock.calls==1);
    clock=(struct pacing_clock){.time=100,.step=1000};
    errno=0;
    CHECK(taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,100,4100)==-1);
    CHECK(errno==ETIMEDOUT && clock.calls==5);

    /* Targets close to INT64_MAX are clipped to the original deadline. */
    clock=(struct pacing_clock){.time=INT64_MAX-6000,.step=1000};
    CHECK(!taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,
                                          INT64_MAX-7000,INT64_MAX));
    CHECK(clock.calls==6);
    clock=(struct pacing_clock){.time=INT64_MAX-3000,.step=1000};
    errno=0;
    CHECK(taau_native_write_pacing_for_test(&io,TAAU_MB_WRITE,
                                          INT64_MAX-7000,INT64_MAX)==-1);
    CHECK(errno==ETIMEDOUT && clock.calls==4);
}

static bool scalar_echo_compare(const unsigned char *request,
                                 const unsigned char *reply, size_t bytes)
{
    if (bytes != TAAU_MAILBOX_BYTES) return false;
    for (size_t i = 0; i < bytes; ++i)
        if (reply[i] != (unsigned char)(request[i] ^ 0xffu)) return false;
    return true;
}

static void echo_compare_regressions(void)
{
    const size_t bytes = TAAU_MAILBOX_BYTES;
    const unsigned alignments[] = {0, 1, 2, 3, 4, 5, 6, 7, 15, 31, 63};
    unsigned char *request_store = malloc(bytes + 64u);
    unsigned char *reply_store = malloc(bytes + 64u);
    CHECK(request_store && reply_store);
    CHECK(!taau_native_echo_compare_for_test(NULL, NULL, 0));
    for (size_t a = 0; a < sizeof alignments / sizeof alignments[0]; ++a) {
        for (size_t b = 0; b < sizeof alignments / sizeof alignments[0]; ++b) {
            unsigned char *request = request_store + alignments[a];
            unsigned char *reply = reply_store + alignments[b];
            for (size_t i = 0; i < bytes; ++i) {
                request[i] = (unsigned char)(i * 37u + a * 11u + b);
                reply[i] = (unsigned char)(request[i] ^ 0xffu);
            }
            CHECK(taau_native_echo_compare_for_test(request, reply, bytes));
            CHECK(scalar_echo_compare(request, reply, bytes));
            CHECK(!taau_native_echo_compare_for_test(request, reply, bytes - 1u));
            CHECK(!taau_native_echo_compare_for_test(request, reply, bytes + 1u));
            CHECK(!taau_native_echo_compare_for_test(request, reply, SIZE_MAX));
            /* Every byte is rejected at every independent input alignment. */
            for (size_t i = 0; i < bytes; ++i) {
                reply[i] ^= 1u;
                CHECK(!taau_native_echo_compare_for_test(request, reply, bytes));
                CHECK(!scalar_echo_compare(request, reply, bytes));
                reply[i] ^= 1u;
            }
            /* Exercise every bit of each byte for one complete packet. */
            if (a == 0 && b == 0) {
                for (size_t i = 0; i < bytes; ++i) {
                    for (unsigned bit = 0; bit < 8u; ++bit) {
                        reply[i] ^= (unsigned char)(1u << bit);
                        CHECK(!taau_native_echo_compare_for_test(request, reply, bytes));
                        CHECK(!scalar_echo_compare(request, reply, bytes));
                        reply[i] ^= (unsigned char)(1u << bit);
                    }
                }
            }
            CHECK(taau_native_echo_compare_for_test(request, reply, bytes));
            /* Stale or same-direction bytes cannot become an echo WAIT. */
            memcpy(reply, request, bytes);
            CHECK(!taau_native_echo_compare_for_test(request, reply, bytes));
            CHECK(!scalar_echo_compare(request, reply, bytes));
        }
    }
    free(reply_store);
    free(request_store);
}
#endif

enum defect { NONE, OLD_IMAGE, BAD_CRC, WRONG_NONCE, ERROR_REPLY, BAD_EXEC,
    BAD_RELEASE, BAD_READ_DATA, NO_ECHO, REPLY_POISON, OPEN_BUSY, OPEN_ERROR,
    STALE_READ_SEQUENCE, STALE_READ_NONCE, BAD_READ_CRC,
    PROFILE_ROW_STREAM, PROFILE_ROW_STREAM_OVERFLOW,
    PROFILE_ROW_STREAM_PACKED, PROFILE_ROW_STREAM_PACKED_OVERFLOW, PROFILE_SCALAR_RATE_BOUNDARY,
    PROFILE_ROW_STREAM_HIGH_CYCLES,
    PROFILE_OLD, PROFILE_BAD_MAGIC, PROFILE_BAD_VERSION, PROFILE_BAD_FLAGS,
    PROFILE_BAD_CLOCK, PROFILE_BAD_ID, PROFILE_BAD_SEQUENCE, PROFILE_BAD_COUNT,
    PROFILE_BAD_LENGTH, PROFILE_BAD_PARTITION, PROFILE_BAD_READ_COUNTS,
    PROFILE_BAD_WRITES, PROFILE_OVERFLOW, PROFILE_BAD_CRC, PROFILE_WRONG_NONCE,
    PROFILE_BAD_CYCLES, PROFILE_BAD_OPERATIONS, PROFILE_BAD_WAIT, PROFILE_BAD_CACHE,
    PROFILE_UNKNOWN_FLAGS, PROFILE_ROW_STREAM_BAD_READS, PROFILE_ROW_STREAM_BAD_WRITES,
    PROFILE_ROW_STREAM_BAD_BACKEND_READS, PROFILE_ROW_STREAM_BAD_BACKEND_WRITES,
    PROFILE_ROW_STREAM_LEGACY_COUNTS, PROFILE_SCALAR_ROW_COUNTS,
    PROFILE_ROW_STREAM_RATE_EXCEEDED, PROFILE_SCALAR_RATE_EXCEEDED,
    PROFILE_ROW_STREAM_BACKEND_RATE_EXCEEDED, PROFILE_BAD_ARG0, PROFILE_ZERO_CYCLES,
    PROFILE_SCALAR_SUM_OVERFLOW };
struct model {
    enum defect defect;
    unsigned char dma[2][16384], request[TAAU_MAILBOX_BYTES], reply[TAAU_MAILBOX_BYTES], memory[32u*1024u*1024u];
    uint32_t desc[2][4], banks[6][3];
    uint64_t nonce,sequence,frame_id;
    uint32_t frame_sequence,next_bank,source_base,source_stride;
    unsigned selected,submits,reads,writes,executes,releases,opens,closes,quiesce,abort,wait_polls,wait_left;
    unsigned max_write,max_read,saw_960,saw_64,last_write_bytes,last_output_read_bytes,echo_submissions,reply_submissions,io_opens;
    unsigned spans_4k[2],spans_64k[2],memory_words[2];
    bool pending_h2c,session,configured,owned,audit_pause,pause_eintr;
    unsigned request_polls,op_pauses[9],first_pause[9],op_commands[9],op_reply_polls[9],profile_queries,now_calls;
    unsigned wait_opcode,hot_poll_clock_opcode;
    uint64_t request_hash;
    bool capture_trace;
    unsigned char *request_trace;
    size_t request_trace_bytes,request_trace_capacity;
    int64_t now,hot_poll_clock_step,read_ready_delay_ns,read_transfer_ns,read_ready_at,pause_step_ns;
};
static int nopen(void *v,const char *s,int f)
{struct model *m=v;++m->io_opens;CHECK(!strcmp(s,"/dev/mailbox-model"));CHECK(f==(O_RDWR|O_CLOEXEC));return 7;}
static int nclose(void *v,int fd){(void)v;CHECK(fd==7);return 0;}
static int nstat(void *v,int fd,struct stat *s){(void)v;CHECK(fd==7);memset(s,0,sizeof *s);s->st_mode=S_IFCHR;return 0;}
static uint64_t wide(const unsigned char *p,unsigned i)
{return (uint64_t)taau_mb_get(p,i)|(uint64_t)taau_mb_get(p,i+1)<<32;}
static void memory_span(struct model *m,uint32_t address,unsigned bytes,bool write)
{
    /* Logical DDR spans may cross pages. The physical backend operations
     * remain individual aligned64-bit words, each inside one4KiB page.
     * This is an injected semantic peer, not physicalPCIe validation. */
    CHECK(bytes>=32u&&bytes<=TAAU_MAILBOX_PAYLOAD&&!(bytes&31u)&&!(address&31u));
    CHECK(address<sizeof m->memory&&bytes<=sizeof m->memory-address);
    const unsigned direction=write?0u:1u;
    if((address&4095u)+bytes>4096u)++m->spans_4k[direction];
    if((address&65535u)+bytes>65536u)++m->spans_64k[direction];
    for(unsigned offset=0;offset<bytes;offset+=8u){
        const uint64_t word=(uint64_t)address+offset;
        CHECK(!(word&7u)&&word+8u<=sizeof m->memory);
        CHECK(word/4096u==(word+7u)/4096u);
        ++m->memory_words[direction];
    }
}
static void make_reply(struct model *m)
{
    const unsigned char *q=m->request;
    CHECK(taau_mb_get(q,0)==TAAU_MAILBOX_REQUEST);CHECK(taau_mb_get(q,14)==taau_mb_crc(q));CHECK(taau_mb_get(q,15)==0);
    CHECK(taau_mb_get(q,6)==0&&taau_mb_get(q,9)==0&&taau_mb_get(q,11)==0&&taau_mb_get(q,12)==0&&taau_mb_get(q,13)==0);
    const unsigned op=taau_mb_get(q,1)&0xffffu;const unsigned n=taau_mb_get(q,7);CHECK(n<=TAAU_MAILBOX_PAYLOAD);
    CHECK(op>0&&op<=TAAU_MB_PROFILE);++m->op_commands[op];
    for(unsigned i=0;i<TAAU_MAILBOX_BYTES;++i)m->request_hash=(m->request_hash^q[i])*UINT64_C(1099511628211);
    if(m->capture_trace){
        if(m->request_trace_capacity-m->request_trace_bytes<TAAU_MAILBOX_BYTES){
            const size_t capacity=m->request_trace_capacity?m->request_trace_capacity*2u:TAAU_MAILBOX_BYTES;
            unsigned char *trace=realloc(m->request_trace,capacity);CHECK(trace);
            m->request_trace=trace;m->request_trace_capacity=capacity;
        }
        memcpy(m->request_trace+m->request_trace_bytes,q,TAAU_MAILBOX_BYTES);m->request_trace_bytes+=TAAU_MAILBOX_BYTES;
    }
    for(unsigned i=64+n;i<TAAU_MAILBOX_BYTES;++i)CHECK(q[i]==0);
    const uint64_t nonce=wide(q,2),seq=wide(q,4);
    if(op==TAAU_MB_OPEN){CHECK(!m->session&&nonce&&seq==1);m->session=true;m->nonce=nonce;m->sequence=0;m->next_bank=1;++m->opens;}
    CHECK(m->session&&nonce==m->nonce&&seq==m->sequence+1);m->sequence=seq;
    memcpy(m->reply,q,64);memset(m->reply+64,0,TAAU_MAILBOX_PAYLOAD);taau_mb_put(m->reply,0,TAAU_MAILBOX_REPLY);taau_mb_put(m->reply,6,TAAU_MB_DONE);taau_mb_put(m->reply,7,0);taau_mb_put(m->reply,10,0);
    if(TAAU_MAILBOX_VERSION==6u && op==TAAU_MB_OPEN)taau_mb_put(m->reply,10,11u);
    const unsigned char *data=q+64;unsigned char *result=m->reply+64;
    const uint32_t address=taau_mb_get(q,8);
    if(op==TAAU_MB_CONFIG){
        CHECK(n==80&&!m->configured);CHECK(taau_mb_get(data,0)==1&&!taau_mb_get(data,1));
        for(unsigned i=0;i<6;++i)for(unsigned j=0;j<3;++j)m->banks[i][j]=taau_mb_get(data,2+i*3+j);
        m->configured=true;
    }else if(op==TAAU_MB_WRITE){
        CHECK(m->configured&&n&&!(n&31)&&n<=TAAU_MAILBOX_PAYLOAD);CHECK(address+n<=sizeof m->memory);CHECK(!taau_mb_get(q,10));
        memory_span(m,address,n,true);
        memcpy(m->memory+address,data,n);taau_mb_put(m->reply,10,n);++m->writes;if(n>m->max_write)m->max_write=n;
        m->last_write_bytes=n;
        m->saw_960+=n==TAAU_MAILBOX_PAYLOAD;m->saw_64+=n==64;
    }else if(op==TAAU_MB_READ){
        const unsigned count=taau_mb_get(q,10);CHECK(!n&&count&&!(count&31)&&count<=TAAU_MAILBOX_PAYLOAD);CHECK(address+count<=sizeof m->memory);
        memory_span(m,address,count,false);
        memcpy(result,m->memory+address,count);taau_mb_put(m->reply,7,count);++m->reads;if(count>m->max_read)m->max_read=count;
        if(m->owned&&address>=m->banks[4u+m->next_bank][0]&&
           address-m->banks[4u+m->next_bank][0]<m->banks[4u+m->next_bank][2])m->last_output_read_bytes=count;
        if(m->defect==BAD_READ_DATA&&m->owned)result[0]^=1;
    }else if(op==TAAU_MB_EXEC){
        CHECK(n==112&&m->configured&&!m->owned);for(unsigned i=84;i<112;++i)CHECK(data[i]==0);
        CHECK(taau_mb_get(data,0)==TAAU_FRAME_FLAG_RESET);m->frame_id=wide(data,1);
        CHECK(wide(data,3)==UINT64_MAX);const unsigned w=taau_mb_get(data,7),h=taau_mb_get(data,8);
        m->source_base=taau_mb_get(data,15);m->source_stride=taau_mb_get(data,16);
        const uint32_t *bank=m->banks[4+m->next_bank];CHECK(bank[0]+bank[2]<=sizeof m->memory);
        /* A transport peer fixture, deliberately not a software upscaler. */
        for(unsigned y=0;y<h;++y)for(unsigned x=0;x<w;++x){
            uint32_t value=UINT32_C(0x001247ac)+x*13u+y*103u+(uint32_t)m->frame_id;
            unsigned char *p=m->memory+bank[0]+y*bank[1]+x*4u;taau_mb_put(p,0,value);
        }
        taau_mb_put(m->reply,7,24);taau_mb_put(result,0,++m->frame_sequence);
        taau_mb_put(result,1,bank[0]);taau_mb_put(result,2,bank[1]);taau_mb_put(result,3,bank[2]);
        taau_mb_put(result,4,w*h);taau_mb_put(result,5,m->next_bank);++m->executes;m->owned=true;
        if(m->defect==BAD_EXEC)taau_mb_put(result,3,bank[2]+32u);
    }else if(op==TAAU_MB_PROFILE){
        CHECK(!n&&!address&&!taau_mb_get(q,10)&&m->owned);
        ++m->profile_queries;
        taau_mb_put(m->reply,7,TAAU_PROFILE_BYTES);
        taau_mb_put(result,0,TAAU_PROFILE_MAGIC);taau_mb_put(result,1,TAAU_PROFILE_VERSION);
        taau_mb_put(result,2,TAAU_PROFILE_FLAG_VALID|TAAU_PROFILE_FLAG_COMPLETE);
        taau_mb_put(result,3,TAAU_PROFILE_CLOCK_HZ);taau_mb_put(result,4,(uint32_t)m->frame_id);
        taau_mb_put(result,5,(uint32_t)(m->frame_id>>32));taau_mb_put(result,6,m->frame_sequence);
        taau_mb_put(result,7,TAAU_PROFILE_COUNTER_COUNT);
        uint32_t counters[12]={10001024,10000000,1000000,6000000,3000000,
            500000,5000000,3686400,1843200,115200,1843200,1024};
        const bool packed=m->defect==PROFILE_ROW_STREAM_PACKED||m->defect==PROFILE_ROW_STREAM_PACKED_OVERFLOW||
            m->defect==PROFILE_ROW_STREAM_RATE_EXCEEDED||m->defect==PROFILE_ROW_STREAM_BACKEND_RATE_EXCEEDED;
        const bool row_stream=packed||m->defect==PROFILE_ROW_STREAM||m->defect==PROFILE_ROW_STREAM_OVERFLOW||
            m->defect==PROFILE_ROW_STREAM_HIGH_CYCLES||
            (m->defect>=PROFILE_ROW_STREAM_BAD_READS&&m->defect<=PROFILE_ROW_STREAM_LEGACY_COUNTS);
        if(row_stream){
            taau_mb_put(result,2,taau_mb_get(result,2)|TAAU_PROFILE_FLAG_ROW_STREAM);
        }
        if((row_stream&&m->defect!=PROFILE_ROW_STREAM_LEGACY_COUNTS)||m->defect==PROFILE_SCALAR_ROW_COUNTS){
            counters[7]=115200;counters[8]=1382400;counters[9]=115200;counters[10]=1382400;counters[11]=0;
        }
        if(packed||m->defect==PROFILE_SCALAR_RATE_BOUNDARY||m->defect==PROFILE_SCALAR_RATE_EXCEEDED){
            const uint32_t operations=counters[7]+counters[8];
            counters[0]=counters[1]=packed?operations/4u:operations;
            if(m->defect==PROFILE_ROW_STREAM_RATE_EXCEEDED||m->defect==PROFILE_SCALAR_RATE_EXCEEDED){
                --counters[0];
                --counters[1];
            }
            counters[2]=counters[3]=counters[5]=counters[6]=counters[11]=0;
            counters[4]=counters[1];
        }
        if(m->defect==PROFILE_ROW_STREAM_BACKEND_RATE_EXCEEDED)++counters[9];
        if(m->defect==PROFILE_ZERO_CYCLES){
            counters[0]=counters[1]=counters[2]=counters[3]=counters[4]=0;
        }
        if(m->defect==PROFILE_ROW_STREAM_HIGH_CYCLES||m->defect==PROFILE_SCALAR_SUM_OVERFLOW){
            counters[0]=counters[1]=m->defect==PROFILE_ROW_STREAM_HIGH_CYCLES?UINT32_C(0x40000000):UINT32_MAX;
            counters[2]=counters[3]=counters[5]=counters[6]=counters[11]=0;
            counters[4]=counters[1];
            if(m->defect==PROFILE_SCALAR_SUM_OVERFLOW)counters[7]=UINT32_MAX;
        }
        for(unsigned i=0;i<12;++i)taau_mb_put(result,8+i,counters[i]);
        if(m->defect==PROFILE_OLD){memset(result,0,80);taau_mb_put(m->reply,7,0);taau_mb_put(m->reply,6,TAAU_MB_ERROR);}
        if(m->defect==PROFILE_BAD_MAGIC)taau_mb_put(result,0,0);
        if(m->defect==PROFILE_BAD_VERSION)taau_mb_put(result,1,2);
        if(m->defect==PROFILE_BAD_FLAGS)taau_mb_put(result,2,TAAU_PROFILE_FLAG_VALID|TAAU_PROFILE_FLAG_ERROR);
        if(m->defect==PROFILE_BAD_CLOCK)taau_mb_put(result,3,100000000);
        if(m->defect==PROFILE_BAD_ID)taau_mb_put(result,5,taau_mb_get(result,5)^1u);
        if(m->defect==PROFILE_BAD_SEQUENCE)taau_mb_put(result,6,m->frame_sequence+1u);
        if(m->defect==PROFILE_BAD_COUNT)taau_mb_put(result,7,11);
        if(m->defect==PROFILE_BAD_LENGTH){taau_mb_put(m->reply,7,76);memset(result+76,0,4);}
        if(m->defect==PROFILE_BAD_ARG0)taau_mb_put(m->reply,10,1);
        if(m->defect==PROFILE_BAD_PARTITION)taau_mb_put(result,12,0);
        if(m->defect==PROFILE_BAD_READ_COUNTS)taau_mb_put(result,17,4000000);
        if(m->defect==PROFILE_BAD_WRITES)taau_mb_put(result,18,0);
        if(m->defect==PROFILE_BAD_CYCLES)taau_mb_put(result,8,100);
        if(m->defect==PROFILE_BAD_OPERATIONS)taau_mb_put(result,15,10000000);
        if(m->defect==PROFILE_BAD_WAIT)taau_mb_put(result,14,10001025);
        if(m->defect==PROFILE_BAD_CACHE)taau_mb_put(result,19,10001025);
        if(m->defect==PROFILE_UNKNOWN_FLAGS)taau_mb_put(result,2,3u|64u);
        if(m->defect==PROFILE_ROW_STREAM_BAD_READS)taau_mb_put(result,15,115199);
        if(m->defect==PROFILE_ROW_STREAM_BAD_WRITES){taau_mb_put(result,16,1843200);taau_mb_put(result,18,1843200);}
        if(m->defect==PROFILE_ROW_STREAM_BAD_BACKEND_READS)taau_mb_put(result,17,115201);
        if(m->defect==PROFILE_ROW_STREAM_BAD_BACKEND_WRITES)taau_mb_put(result,18,1382399);
        if(m->defect==PROFILE_OVERFLOW||m->defect==PROFILE_ROW_STREAM_OVERFLOW||m->defect==PROFILE_ROW_STREAM_PACKED_OVERFLOW){
            taau_mb_put(result,2,taau_mb_get(result,2)|TAAU_PROFILE_FLAG_OVERFLOW);
            for(unsigned i=0;i<12;++i)taau_mb_put(result,8+i,UINT32_MAX);
        }
        if(m->defect==PROFILE_WRONG_NONCE)taau_mb_put(m->reply,2,taau_mb_get(m->reply,2)^1u);
    }else if(op==TAAU_MB_RELEASE){
        CHECK(n==16&&m->owned);CHECK(taau_mb_get(data,0)==1&&taau_mb_get(data,1)==m->frame_sequence&&wide(data,2)==m->frame_id);
        ++m->releases;m->owned=false;m->next_bank^=1u;
        if(m->defect==BAD_RELEASE)taau_mb_put(m->reply,10,1);
    }else if(op==TAAU_MB_CLOSE){CHECK(!n&&!m->owned);++m->closes;m->session=m->configured=false;}
    else CHECK(op==TAAU_MB_OPEN);
    if(m->defect==ERROR_REPLY&&op==TAAU_MB_EXEC)taau_mb_put(m->reply,6,TAAU_MB_ERROR);
    if(m->defect==OPEN_BUSY&&op==TAAU_MB_OPEN)taau_mb_put(m->reply,6,TAAU_MB_BUSY);
    if(m->defect==OPEN_ERROR&&op==TAAU_MB_OPEN){
        taau_mb_put(m->reply,6,TAAU_MB_ERROR);taau_mb_put(m->reply,10,5);
    }
    if(m->defect==WRONG_NONCE || (m->defect==STALE_READ_NONCE&&op==TAAU_MB_READ))
        taau_mb_put(m->reply,2,taau_mb_get(m->reply,2)^1u);
    if(m->defect==STALE_READ_SEQUENCE&&op==TAAU_MB_READ)
        taau_mb_put(m->reply,4,taau_mb_get(m->reply,4)-1u);
    taau_mb_seal(m->reply);
    if(m->defect==BAD_CRC||(m->defect==PROFILE_BAD_CRC&&op==TAAU_MB_PROFILE)||
       (m->defect==BAD_READ_CRC&&op==TAAU_MB_READ))m->reply[500]^=1;
    m->wait_left=!m->wait_opcode||op==m->wait_opcode?m->wait_polls:0;
    m->request_polls=0;
    m->read_ready_at=m->now+(op==TAAU_MB_READ?m->read_ready_delay_ns:0);
}
static int nioctl(void *v,int fd,unsigned long op,void *a)
{
    struct model *m=v;struct gowin_iotcl_param *p=a;CHECK(fd==7);
    if (op == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS ||
        op == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)a)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if(op==GOWIN_NATIVE_DMA_CAPS){errno=ENOTTY;return -1;}
    if(op==GOWIN_NATIVE_DMA_STREAM_CAPS){
        struct gowin_native_dma_caps *caps=a;
        *caps=(struct gowin_native_dma_caps){GOWIN_NATIVE_DMA_VERSION,
            GOWIN_NATIVE_DMA_F_STREAM_READ,OW*OH*4u,0};
        return 0;
    }
    if(op==GOWIN_QUIESCE){++m->quiesce;return 0;}if(op==GOWIN_ABORT){++m->abort;errno=EIO;return -1;}CHECK(p!=NULL);
    if(op==GOWIN_CONFIG_READ_DWORD){p->cfg_dword=p->cfg_where==0?0x110022c2u:p->cfg_where==0x80?0x10u:0;return 0;}
    if(op==GOWIN_REQUEST_DMA_MEM){CHECK(p->dma_idx==0||p->dma_idx==1);p->dma_handle=UINT64_C(0x100000000)+(uint64_t)(unsigned)p->dma_idx*16384u;p->dma_addr=NULL;return 0;}
    if(op==GOWIN_SWITCH_BAR_OR_MEM){m->selected=(unsigned)p->index;return 0;}if(op==GOWIN_RELEASE_DMA_MEM)return 0;
    if(op==GOWIN_BAR_READ_DWORD){p->bar_dword=p->bar_offset==0?3u:0xc0000000u;return 0;}
    CHECK(op==GOWIN_BAR_WRITE_DWORD);
    if(p->bar_offset<0x100)return 0;
    const unsigned ch=p->bar_offset>=0x200,idx=(p->bar_offset-(ch?0x200u:0x100u))/4u;CHECK(idx<4);m->desc[ch][idx]=p->bar_dword;
    if(idx==3){
        CHECK(m->desc[ch][0]==1024u+ch*16384u&&m->desc[ch][1]==1&&m->desc[ch][2]==TAAU_MAILBOX_BYTES/4u);
        /* The actual coherent host descriptor stays within one4KiB page at0x400.
         * Its page boundary is independent of logical DDR command offsets. */
        CHECK((m->desc[ch][0]&4095u)+m->desc[ch][2]*4u<=4096u);
        if(ch&&!m->pending_h2c){
            ++m->request_polls;
            const unsigned opcode=taau_mb_get(m->request,1)&0xffffu;
            ++m->op_reply_polls[opcode];
            if(opcode==TAAU_MB_READ)m->now+=m->read_transfer_ns;
            if(!m->hot_poll_clock_opcode||opcode==m->hot_poll_clock_opcode)
                m->now+=m->hot_poll_clock_step;
        }
        if(!ch){m->pending_h2c=true;++m->submits;}
        else if(m->pending_h2c){
            ++m->echo_submissions;
            if(m->defect==NO_ECHO)return 0;
            memcpy(m->request,m->dma[0]+1024,TAAU_MAILBOX_BYTES);for(unsigned i=0;i<TAAU_MAILBOX_BYTES;++i)m->dma[1][1024+i]=(unsigned char)(m->request[i]^0xffu);
            m->pending_h2c=false;if(m->defect!=OLD_IMAGE)make_reply(m);
        }else if(m->defect==REPLY_POISON){
            ++m->reply_submissions; /* Existing destination poison is immutable. */
        }else if(m->defect==OLD_IMAGE||m->wait_left||
                 ((taau_mb_get(m->request,1)&0xffffu)==TAAU_MB_READ&&m->now<m->read_ready_at)){
            ++m->reply_submissions;
            for(unsigned i=0;i<TAAU_MAILBOX_BYTES;++i)m->dma[1][1024+i]=(unsigned char)(m->request[i]^0xffu);
            if(m->wait_left)--m->wait_left;
        }else {++m->reply_submissions;memcpy(m->dma[1]+1024,m->reply,TAAU_MAILBOX_BYTES);}
    }
    return 0;
}
static void *nmap(void *v,size_t n,int fd){struct model *m=v;CHECK(n==16384&&fd==7);return m->dma[m->selected];}
static int nunmap(void *v,void *p,size_t n){(void)v;(void)p;CHECK(n==16384);return 0;}
static int64_t nnow(void *v){struct model *m=v;++m->now_calls;return m->now;}
static int npause(void *v)
{
    struct model *m=v;
    if(m->audit_pause){
        const unsigned op=taau_mb_get(m->request,1)&0xffffu;
        CHECK(op>0&&op<=TAAU_MB_PROFILE);
        CHECK(m->request_polls>=(op==TAAU_MB_EXEC?1u:
              op==TAAU_MB_READ?2u:op==TAAU_MB_WRITE?33u:9u));
        if(!m->op_pauses[op])m->first_pause[op]=m->request_polls;
        ++m->op_pauses[op];
    }
    if(m->pause_eintr){errno=EINTR;return -1;}
    m->now+=m->pause_step_ns?m->pause_step_ns:1000000;return 0;
}
static int create(struct model *m,struct taau_live **out,uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh)
{
    const struct taau_native_dma_io io={m,nopen,nclose,nstat,nioctl,nmap,nunmap,nnow,npause};
    /* io and its clock callback context must outlive the client. */
    static struct taau_native_dma_io retained;retained=io;
    return taau_native_live_create_with_io(out,"/dev/mailbox-model",iw,ih,ow,oh,&retained,UINT64_C(0x12345678abcdef01));
}
/* The legacy policy splits logical DDR pages into960B packets; the active
 * native protocol packs its payload independently of logical page/row ends. */
static unsigned legacy_packet_cost(uint32_t address,uint32_t bytes)
{
    unsigned cost=0;
    while(bytes){
        const uint32_t span=bytes<4096u-(address&4095u)?bytes:4096u-(address&4095u);
        cost+=(span+959u)/960u;
        address+=span;bytes-=span;
    }
    return cost;
}
static unsigned native_packet_cost(uint32_t bytes){return (bytes+TAAU_MAILBOX_PAYLOAD-1u)/TAAU_MAILBOX_PAYLOAD;}
static unsigned expected_crossings(uint32_t address,uint32_t bytes,uint32_t boundary)
{
    unsigned count=0;
    while(bytes){
        const uint32_t part=bytes<TAAU_MAILBOX_PAYLOAD?bytes:TAAU_MAILBOX_PAYLOAD;
        if(address/boundary!=(address+part-1u)/boundary)++count;
        address+=part;bytes-=part;
    }
    return count;
}
static void success(uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh)
{
    struct model *m=calloc(1,sizeof *m);CHECK(m!=NULL);m->wait_polls=2;
    struct taau_live *c=NULL;CHECK(!create(m,&c,iw,ih,ow,oh));
    const size_t ss=(size_t)iw*4u+12u,ds=(size_t)ow*4u+20u;
    unsigned char *src=malloc(ss*ih),*src_before=malloc(ss*ih),*dst=malloc(ds*oh);
    CHECK(src&&src_before&&dst);memset(src,0x72,ss*ih);
    for(uint64_t id=UINT64_C(0x100000001);id<UINT64_C(0x100000004);++id){
        const unsigned writes=m->writes,reads=m->reads,bank=m->next_bank;
        unsigned old_4k[2],old_64k[2],old_words[2];
        memcpy(old_4k,m->spans_4k,sizeof old_4k);memcpy(old_64k,m->spans_64k,sizeof old_64k);
        memcpy(old_words,m->memory_words,sizeof old_words);
        for(uint32_t y=0;y<ih;++y)for(uint32_t x=0;x<iw*4u;++x)
            src[(size_t)y*ss+x]=(unsigned char)(x*37u+y*17u+(uint32_t)id*13u);
        memcpy(src_before,src,ss*ih);
        memset(dst,0x96,ds*oh);CHECK(!taau_live_process(c,src,ss,dst,ds,id));
        const uint32_t input_bytes=m->source_stride*ih;
        const unsigned want_writes=native_packet_cost(input_bytes);
        unsigned old_writes=0;
        for(uint32_t y=0;y<ih;++y){
            const uint32_t address=m->source_base+y*m->source_stride;
            old_writes+=legacy_packet_cost(address,m->source_stride);
            for(uint32_t x=0;x<m->source_stride;++x)
                CHECK(m->memory[address+x]==(x<iw*4u?src_before[(size_t)y*ss+x]:0));
        }
        const uint32_t *output=m->banks[4u+bank];
        unsigned guard_reads=0;
        for(unsigned i=0;i<7;++i){
            const uint32_t base=i<6?m->banks[i][0]:m->source_base;
            const uint32_t capacity=i<6?m->banks[i][2]:m->source_stride*ih;
            guard_reads+=native_packet_cost(64u)+native_packet_cost(64u);
            CHECK((base-64u)/4096u==(base-1u)/4096u);
            CHECK((base+capacity)/4096u==(base+capacity+63u)/4096u);
        }
        const unsigned want_reads=native_packet_cost(output[2])+guard_reads;
        const unsigned old_reads=legacy_packet_cost(output[0],output[2])+guard_reads;
        CHECK(m->writes-writes==want_writes);CHECK(m->reads-reads==want_reads);
        CHECK(m->last_write_bytes==(input_bytes%TAAU_MAILBOX_PAYLOAD?input_bytes%TAAU_MAILBOX_PAYLOAD:TAAU_MAILBOX_PAYLOAD));
        CHECK(m->last_output_read_bytes==(output[2]%TAAU_MAILBOX_PAYLOAD?output[2]%TAAU_MAILBOX_PAYLOAD:TAAU_MAILBOX_PAYLOAD));
        CHECK(!memcmp(src,src_before,ss*ih));
        CHECK(m->spans_4k[0]-old_4k[0]==expected_crossings(m->source_base,input_bytes,4096));
        CHECK(m->spans_4k[1]-old_4k[1]==expected_crossings(output[0],output[2],4096));
        CHECK(m->spans_64k[0]-old_64k[0]==expected_crossings(m->source_base,input_bytes,65536));
        CHECK(m->spans_64k[1]-old_64k[1]==expected_crossings(output[0],output[2],65536));
        CHECK(m->memory_words[0]-old_words[0]==input_bytes/8u);
        CHECK(m->memory_words[1]-old_words[1]==output[2]/8u+14u*8u);
        if(iw>=300u){
            CHECK(want_writes<old_writes&&want_reads<old_reads);
            CHECK(old_writes==1215&&want_writes==native_packet_cost(IW*IH*4u)&&old_reads==4514&&want_reads==native_packet_cost(OW*OH*4u)+14u);
            CHECK(m->spans_4k[0]>old_4k[0]&&m->spans_4k[1]>old_4k[1]);
            CHECK(m->spans_64k[0]>old_64k[0]&&m->spans_64k[1]>old_64k[1]);
            if(id==UINT64_C(0x100000001))printf("native logical-DDR spans %ux%u -> %ux%u: WRITE %u->%u READ %u->%u (including14 guards); 4KiB crossings %u/%u,64KiB crossings %u/%u; injected peer only\n",iw,ih,ow,oh,old_writes,want_writes,old_reads,want_reads,m->spans_4k[0]-old_4k[0],m->spans_4k[1]-old_4k[1],m->spans_64k[0]-old_64k[0],m->spans_64k[1]-old_64k[1]);
        }
        for(uint32_t y=0;y<oh;++y){
            for(uint32_t x=0;x<ow;++x)CHECK(taau_mb_get(dst+(size_t)y*ds+x*4u,0)==UINT32_C(0x001247ac)+x*13u+y*103u+(uint32_t)id);
            for(size_t i=(size_t)ow*4u;i<ds;++i)CHECK(dst[(size_t)y*ds+i]==0x96);
        }
        CHECK(!m->owned);
    }
    CHECK(m->executes==3&&m->releases==3&&m->opens==1&&!m->abort);
    if(iw>=300u)CHECK(m->max_write==TAAU_MAILBOX_PAYLOAD&&m->max_read==TAAU_MAILBOX_PAYLOAD&&m->saw_960);
    taau_live_destroy(c);CHECK(m->closes==1&&m->quiesce==1&&!m->abort);
    /* Idle-only new OPEN, fresh session, config and frame sequence. */
    m->sequence=0;m->frame_sequence=0;CHECK(!create(m,&c,iw,ih,ow,oh));taau_live_destroy(c);CHECK(m->opens==2&&m->closes==2);
    free(src);free(src_before);free(dst);free(m);
}
static void invalid_private_limits(void)
{
    const struct taau_live_io io={NULL,nopen,nclose,nstat,nioctl};
    const uint32_t bad[]={0,31,33,1056,3008,UINT32_MAX};
    for(size_t i=0;i<sizeof bad/sizeof bad[0];++i){
        struct taau_live *c=(struct taau_live *)(uintptr_t)1;
        CHECK(taau_live_create_with_io_limit(&c,"/dev/mailbox-model",IW,IH,OW,OH,&io,bad[i])==-1);
        CHECK(!c&&errno==EINVAL);
    }
}
static void bounded_poll_policy(unsigned waits,unsigned wait_opcode)
{
    struct model *m=calloc(1,sizeof *m);CHECK(m);
    m->wait_polls=waits;m->wait_opcode=wait_opcode;m->audit_pause=true;
    struct taau_live *c=NULL;CHECK(!create(m,&c,IW,IH,OW,OH));
    unsigned char src[IW*IH*4]={0},dst[OW*OH*4];
    CHECK(!taau_live_process(c,src,IW*4u,dst,OW*4u,1));taau_live_destroy(c);
    CHECK(m->submits==m->echo_submissions);
    unsigned expected_replies=0;
    for(unsigned op=1;op<=7;++op)
        expected_replies+=m->op_commands[op]*
            ((!wait_opcode||op==wait_opcode?waits:0u)+1u);
    CHECK(m->reply_submissions==expected_replies);
    CHECK(!m->abort&&m->quiesce==1&&m->executes==1&&m->closes==1);
    for(unsigned op=1;op<=7;++op){
        const unsigned hot=op==TAAU_MB_EXEC?0u:
            op==TAAU_MB_READ?1u:op==TAAU_MB_WRITE?32u:8u;
        const unsigned op_waits=!wait_opcode||op==wait_opcode?waits:0u;
        const unsigned first=op_waits>hot?hot+1u:0u;
        CHECK(m->first_pause[op]==first);
        CHECK((m->op_pauses[op]!=0)==(first!=0));
        CHECK(m->op_pauses[op]==(op_waits>hot?op_waits-hot:0u)*m->op_commands[op]);
    }
    CHECK(m->op_pauses[TAAU_MB_EXEC]==(!wait_opcode||wait_opcode==TAAU_MB_EXEC?waits:0u));
    free(m);
}
static void interrupted_backoff(void)
{
    /* A signal during the unchanged slow backoff must abort rather than
     * retry H2C or treat any of the eight preceding WAITs as completion. */
    struct model *m=calloc(1,sizeof *m);CHECK(m);
    m->wait_polls=9;m->audit_pause=true;m->pause_eintr=true;
    struct taau_live *c=NULL;
    CHECK(create(m,&c,IW,IH,OW,OH)==-1&&!c&&errno==EINTR);
    CHECK(m->submits==1&&m->echo_submissions==1&&m->reply_submissions==9);
    CHECK(m->first_pause[TAAU_MB_OPEN]==9&&m->op_pauses[TAAU_MB_OPEN]==1);
    CHECK(m->abort==1&&!m->quiesce&&!m->configured);
    free(m);
}
static void hot_poll_deadline(void)
{
    /* Each individual C2H completes within its two-second DMA budget, but
     * three hot WAITs together exceed the unchanged OPEN command deadline.
     * No sleep callback advances the clock in this case. */
    struct model *m=calloc(1,sizeof *m);CHECK(m);
    m->wait_polls=16;m->audit_pause=true;m->hot_poll_clock_step=INT64_C(750000000);
    struct taau_live *c=NULL;
    CHECK(create(m,&c,IW,IH,OW,OH)==-1&&!c&&errno==ETIMEDOUT);
    CHECK(m->submits==1&&m->echo_submissions==1&&m->reply_submissions==3);
    CHECK(!m->op_pauses[TAAU_MB_OPEN]&&m->now==INT64_C(2250000000));
    CHECK(m->abort==1&&!m->quiesce&&!m->configured);
    free(m);
}
static void data_backoff_failure(unsigned opcode,bool deadline)
{
    /* READ retries its first WAIT immediately, WRITE retains32 hot WAITs.
     * A signal at the first backoff or deadline expiry must abort once, preserve caller
     * output and forbid later submissions. A failed WRITE must not EXEC. */
    CHECK(opcode==TAAU_MB_READ||opcode==TAAU_MB_WRITE);
    struct model *m=calloc(1,sizeof *m);CHECK(m);
    m->audit_pause=true;
    struct taau_live *c=NULL;CHECK(!create(m,&c,IW,IH,OW,OH));
    const unsigned initial_reads=m->op_commands[TAAU_MB_READ];
    const unsigned initial_writes=m->op_commands[TAAU_MB_WRITE];
    m->wait_opcode=opcode;m->wait_polls=33;
    m->pause_eintr=!deadline;
    if(deadline){
        m->hot_poll_clock_opcode=opcode;
        m->hot_poll_clock_step=INT64_C(750000000);
    }
    unsigned char src[IW*IH*4]={0},dst[OW*OH*4];memset(dst,0x99,sizeof dst);
    const int expected=deadline?ETIMEDOUT:EINTR;
    CHECK(taau_live_process(c,src,IW*4u,dst,OW*4u,1)==-1&&errno==expected);
    if(opcode==TAAU_MB_READ){
        CHECK(m->op_commands[TAAU_MB_READ]==initial_reads+1u&&m->executes==1);
        CHECK(m->op_commands[TAAU_MB_WRITE]==initial_writes+native_packet_cost(IW*IH*4u));
    }else{
        CHECK(m->op_commands[TAAU_MB_WRITE]==initial_writes+1u&&!m->executes);
        CHECK(m->op_commands[TAAU_MB_READ]==initial_reads);
    }
    CHECK(!m->releases);
    CHECK(m->request_polls==(deadline?3u:opcode==TAAU_MB_READ?2u:33u));
    CHECK(m->first_pause[opcode]==(deadline?opcode==TAAU_MB_READ?2u:0u:opcode==TAAU_MB_READ?2u:33u));
    CHECK(m->op_pauses[opcode]==(deadline?opcode==TAAU_MB_READ?1u:0u:1u));
    CHECK(m->submits==m->echo_submissions&&m->abort==1&&!m->quiesce);
    if(deadline)CHECK(m->now==INT64_C(2250000000)+(opcode==TAAU_MB_READ?INT64_C(1000000):0));
    for(size_t i=0;i<sizeof dst;++i)CHECK(dst[i]==0x99);
    const unsigned submitted=m->submits,replies=m->reply_submissions;
    const unsigned reads=m->reads,writes=m->writes;
    CHECK(taau_live_process(c,src,IW*4u,dst,OW*4u,2)==-1&&errno==expected);
    CHECK(m->submits==submitted&&m->reply_submissions==replies&&
          m->reads==reads&&m->writes==writes&&m->abort==1);
    taau_live_destroy(c);
    CHECK(m->abort==1&&!m->quiesce&&!m->closes);
    free(m);
}
static void timed_read_readiness(void)
{
    /* Semantic transport fixture: replies become ready after100us, rather
     * than after an arbitrary number of C2H attempts. Each attempt costs1us
     * in this injected clock; after one hot WAIT, the callback models the
     * unchanged20us READ delay. This takes7 attempts versus6 for immediate
     * pacing, so a hot retry need not reduce attempts for a slower peer.
     * This measures protocol operations in a model, not hardware latency. */
    struct model *m=calloc(1,sizeof *m);CHECK(m);struct taau_live *c=NULL;
    CHECK(!create(m,&c,IW,IH,OW,OH));
    const unsigned old_reads=m->reads,old_writes=m->writes,old_read_polls=m->op_reply_polls[TAAU_MB_READ];
    m->read_ready_delay_ns=100000;m->read_transfer_ns=1000;m->pause_step_ns=20000;
    unsigned char *src=calloc(1,IW*IH*4u),*dst=malloc(OW*OH*4u);CHECK(src&&dst);
    memset(dst,0x96,OW*OH*4u);
    CHECK(!taau_live_process(c,src,IW*4u,dst,OW*4u,1));
    const unsigned reads=native_packet_cost(OW*OH*4u)+14u;
    CHECK(m->reads-old_reads==reads);
    CHECK(m->op_reply_polls[TAAU_MB_READ]-old_read_polls==reads*7u);
    unsigned legacy_polls=0;int64_t legacy_ns=0;
    do {
        legacy_ns+=1000;++legacy_polls;
        if(legacy_ns>=100000)break;
        if(legacy_polls>32u)legacy_ns+=100000;
    } while(legacy_polls<30000u);
    CHECK(legacy_polls==34u&&7u<legacy_polls);
    CHECK(m->writes-old_writes==native_packet_cost(IW*IH*4u)&&m->executes==1&&m->releases==1);
    CHECK(m->submits==m->echo_submissions&&!m->abort);
    for(unsigned y=0;y<OH;++y)for(unsigned x=0;x<OW;++x)
        CHECK(taau_mb_get(dst+(size_t)y*OW*4u+x*4u,0)==UINT32_C(0x001247ac)+x*13u+y*103u+1u);
    printf("Timed READ peer v%u: %u READ commands, %u actual C2H attempts; modeled legacy32-hot policy %u attempts. Not a hardware speed measurement.\n",
           TAAU_MAILBOX_VERSION,reads,m->op_reply_polls[TAAU_MB_READ]-old_read_polls,reads*legacy_polls);
    taau_live_destroy(c);CHECK(m->quiesce==1&&m->closes==1&&!m->abort);
    free(src);free(dst);free(m);
}
static void read_pacing_clock_failure(bool backward)
{
    struct model *m=calloc(1,sizeof *m);CHECK(m);struct taau_live *c=NULL;
    CHECK(!create(m,&c,IW,IH,OW,OH));
    const unsigned old_polls=m->op_reply_polls[TAAU_MB_READ];
    m->wait_opcode=TAAU_MB_READ;m->wait_polls=2;
    m->pause_step_ns=backward?-1:INT64_C(2000000000);
    unsigned char *src=calloc(1,IW*IH*4u),*dst=malloc(OW*OH*4u);CHECK(src&&dst);memset(dst,0x96,OW*OH*4u);
    const int error=backward?EIO:ETIMEDOUT;
    CHECK(taau_live_process(c,src,IW*4u,dst,OW*4u,1)==-1&&errno==error);
    CHECK(m->op_reply_polls[TAAU_MB_READ]-old_polls==2&&m->abort==1&&!m->releases);
    for(size_t i=0;i<OW*OH*4u;++i)CHECK(dst[i]==0x96);
    const unsigned submissions=m->submits,replies=m->reply_submissions;
    CHECK(taau_live_process(c,src,IW*4u,dst,OW*4u,2)==-1&&errno==error);
    CHECK(m->submits==submissions&&m->reply_submissions==replies);
    taau_live_destroy(c);CHECK(m->abort==1&&!m->quiesce&&!m->closes);
    free(src);free(dst);free(m);
}
static void opening_failure(enum defect defect)
{
    struct model *m=calloc(1,sizeof *m);CHECK(m!=NULL);m->defect=defect;struct taau_live *c=NULL;
    CHECK(create(m,&c,IW,IH,OW,OH)==-1&&!c);CHECK(m->submits==1&&m->abort==1&&!m->quiesce);free(m);
}
static void frame_failure(enum defect defect)
{
    struct model *m=calloc(1,sizeof *m);CHECK(m!=NULL);struct taau_live *c=NULL;CHECK(!create(m,&c,IW,IH,OW,OH));m->defect=defect;
    unsigned char src[IW*IH*4]={0},dst[OW*OH*4];memset(dst,0x99,sizeof dst);
    CHECK(taau_live_process(c,src,IW*4u,dst,OW*4u,1)==-1);
    for(size_t i=0;i<sizeof dst;++i)CHECK(dst[i]==0x99);
    const unsigned submitted=m->submits;CHECK(taau_live_process(c,src,IW*4u,dst,OW*4u,2)==-1);CHECK(m->submits==submitted);
    taau_live_destroy(c);CHECK(m->abort==1&&!m->quiesce);free(m);
}
static void codec(void)
{
    unsigned char request[TAAU_MAILBOX_BYTES]={0},reply[TAAU_MAILBOX_BYTES];
    taau_mb_put(request,0,TAAU_MAILBOX_REQUEST);taau_mb_put(request,1,(TAAU_MAILBOX_VERSION<<16)|TAAU_MB_OPEN);
    taau_mb_put(request,2,0xabcdef01);taau_mb_put(request,3,0x12345678);taau_mb_put(request,4,1);
    /* Independently calculated using Python zlib.crc32 over this whole packet. */
    #if TAAU_MAILBOX_VERSION == 3u
    CHECK(taau_mb_crc(request)==UINT32_C(0x3283c80d));
#else
    CHECK(taau_mb_crc(request)==UINT32_C(0x2967e8b1));
#endif
    memcpy(reply,request,sizeof reply);taau_mb_put(reply,0,TAAU_MAILBOX_REPLY);taau_mb_put(reply,6,TAAU_MB_DONE);taau_mb_seal(reply);
    CHECK(taau_mb_valid_reply(reply,sizeof reply));CHECK(!taau_mb_valid_reply(reply,sizeof reply-1));
    /* A valid CRC does not negotiate a different wire protocol. Defaultv1
     * and opt-inv3 have distinct fixed sizes, magics and versions. */
    const uint32_t other_magic=TAAU_MAILBOX_VERSION==1u?UINT32_C(0x33524d54):UINT32_C(0x31524d54);
    const uint32_t other_version=TAAU_MAILBOX_VERSION==1u?3u:1u;
    CHECK(!taau_mb_valid_reply(reply,TAAU_MAILBOX_BYTES==1024u?3072u:1024u));
    taau_mb_put(reply,0,other_magic);taau_mb_seal(reply);CHECK(!taau_mb_valid_reply(reply,sizeof reply));
    taau_mb_put(reply,0,TAAU_MAILBOX_REPLY);taau_mb_put(reply,1,(other_version<<16)|TAAU_MB_OPEN);taau_mb_seal(reply);
    CHECK(!taau_mb_valid_reply(reply,sizeof reply));
    taau_mb_put(reply,1,(TAAU_MAILBOX_VERSION<<16)|TAAU_MB_OPEN);taau_mb_seal(reply);
    for(unsigned i=0;i<TAAU_MAILBOX_BYTES;++i){reply[i]^=1;CHECK(!taau_mb_valid_reply(reply,sizeof reply));reply[i]^=1;}
    reply[1000]=1;taau_mb_seal(reply);CHECK(!taau_mb_valid_reply(reply,sizeof reply));reply[1000]=0;
    taau_mb_put(reply,15,1);taau_mb_seal(reply);CHECK(!taau_mb_valid_reply(reply,sizeof reply));
    taau_mb_put(reply,15,0);taau_mb_put(reply,1,0x20001);taau_mb_seal(reply);CHECK(!taau_mb_valid_reply(reply,sizeof reply));
}
static void diagnostic_open_failure(enum defect defect,const char *reason,const char *observation)
{
    FILE *capture=tmpfile();CHECK(capture);int saved=dup(STDERR_FILENO);CHECK(saved>=0);
    CHECK(!fflush(stderr));CHECK(dup2(fileno(capture),STDERR_FILENO)>=0);
    CHECK(!setenv("GROAD_TANG_NATIVE_DIAGNOSTICS","1",1));
    struct model *m=calloc(1,sizeof *m);CHECK(m);m->defect=defect;struct taau_live *client=NULL;
    CHECK(create(m,&client,IW,IH,OW,OH)==-1&&!client);
    const int error=errno;
    CHECK(!fflush(stderr));CHECK(dup2(saved,STDERR_FILENO)>=0);CHECK(!close(saved));
    CHECK(!unsetenv("GROAD_TANG_NATIVE_DIAGNOSTICS"));
    CHECK(!fseek(capture,0,SEEK_END));long bytes=ftell(capture);CHECK(bytes>0);
    char *log=malloc((size_t)bytes+1u);CHECK(log);CHECK(!fseek(capture,0,SEEK_SET));
    CHECK(fread(log,1,(size_t)bytes,capture)==(size_t)bytes);log[bytes]=0;CHECK(!fclose(capture));
    CHECK(strstr(log,reason));CHECK(strstr(log,observation));
    CHECK(strstr(log,"\"opcode\":1"));
    CHECK(strstr(log,"\"nonce\":\"0x12345678abcdef01\""));
    CHECK(strstr(log,"\"sequence\":\"0x0000000000000001\""));
    char snapshot[80];
    CHECK(snprintf(snapshot,sizeof snapshot,"\"tx_snapshot_bytes\":%u",TAAU_MAILBOX_BYTES)>0);
    CHECK(strstr(log,snapshot));
    CHECK(snprintf(snapshot,sizeof snapshot,"\"rx_snapshot_bytes\":%u",TAAU_MAILBOX_BYTES)>0);
    CHECK(strstr(log,snapshot));
    CHECK(m->submits==1&&m->echo_submissions==1&&m->abort==1&&!m->quiesce);
    CHECK(!m->configured&&!m->executes&&!m->reads&&!m->writes);
    CHECK(error==(defect==OPEN_ERROR?EIO:ETIMEDOUT));
    if(defect==NO_ECHO)CHECK(!m->reply_submissions&&!m->opens);
    else if(defect==REPLY_POISON||defect==BAD_CRC||defect==OPEN_ERROR)CHECK(m->reply_submissions==1);
    else CHECK(m->reply_submissions>1); /* Explicit successful C2H polls, never H2C retry. */
    const char *fault=strstr(log,"first-failure-before-abort");CHECK(fault);
    CHECK(!strstr(fault+1,"first-failure-before-abort"));
    if(defect==OLD_IMAGE||defect==WRONG_NONCE||defect==OPEN_BUSY){
        CHECK(strstr(fault,"\"informational_record_limit\":64"));
        CHECK(!strstr(fault,"\"informational_records_suppressed\":0"));
    }
    const char *directory=getenv("TAAU_NATIVE_TEST_LOG_DIR");
    if(directory){
        char path[4096];int n=snprintf(path,sizeof path,"%s/live-%u.jsonl",directory,(unsigned)defect);
        CHECK(n>0&&(size_t)n<sizeof path);FILE *file=fopen(path,"wx");CHECK(file);
        CHECK(fputs(log,file)>=0);CHECK(!fclose(file));
    }
    free(log);free(m);
}
static void unsupported_geometry(void)
{
    const uint32_t bad[][4]={{0,IH,OW,OH},{IW,0,OW,OH},{7,5,17,13},
        {640,360,1600,900},{640,360,1920,1080},{1280,720,1280,720},
        {640,359,1280,720},{640,360,1280,721},{320,180,640,360}};
    struct model *m=calloc(1,sizeof *m);CHECK(m);
    for(size_t i=0;i<sizeof bad/sizeof bad[0];++i){
        struct taau_live *out=(struct taau_live *)(uintptr_t)1;
        CHECK(create(m,&out,bad[i][0],bad[i][1],bad[i][2],bad[i][3])==-1);
        CHECK(out==NULL&&errno==EINVAL&&!m->io_opens&&!m->submits);
        CHECK(taau_native_live_create(&out,"/dev/must-not-open",bad[i][0],bad[i][1],bad[i][2],bad[i][3])==-1);
        CHECK(out==NULL&&errno==EINVAL);
    }
    free(m);
}
struct profile_observation { uint64_t hash; unsigned submits, reads, writes, replies, now_calls; unsigned char *trace;size_t trace_bytes; };
static unsigned failed_clock_calls;
static int failed_profile_clock(void *unused,uint64_t *t)
{ (void)unused;(void)t;++failed_clock_calls;errno=EIO;return -1; }
static const char *profile_rejection_reason(enum defect defect)
{
    switch(defect){
        case PROFILE_BAD_MAGIC:case PROFILE_BAD_VERSION:case PROFILE_BAD_CLOCK:
        case PROFILE_BAD_COUNT:case PROFILE_BAD_LENGTH:case PROFILE_BAD_ARG0:return "metadata";
        case PROFILE_BAD_FLAGS:case PROFILE_BAD_ID:case PROFILE_BAD_SEQUENCE:
        case PROFILE_UNKNOWN_FLAGS:return "identity";
        case PROFILE_BAD_PARTITION:return "cycle_partition";
        case PROFILE_BAD_CYCLES:return "engine_cycle_bounds";
        case PROFILE_BAD_OPERATIONS:case PROFILE_ROW_STREAM_RATE_EXCEEDED:
        case PROFILE_SCALAR_RATE_EXCEEDED:case PROFILE_ZERO_CYCLES:
        case PROFILE_SCALAR_SUM_OVERFLOW:return "engine_word_rate";
        case PROFILE_ROW_STREAM_BACKEND_RATE_EXCEEDED:return "backend_word_rate";
        case PROFILE_BAD_WAIT:case PROFILE_BAD_CACHE:return "wait_cycle_bounds";
        case PROFILE_BAD_READ_COUNTS:case PROFILE_BAD_WRITES:case PROFILE_ROW_STREAM_BAD_READS:
        case PROFILE_ROW_STREAM_BAD_WRITES:case PROFILE_ROW_STREAM_BAD_BACKEND_READS:
        case PROFILE_ROW_STREAM_BAD_BACKEND_WRITES:case PROFILE_ROW_STREAM_LEGACY_COUNTS:
        case PROFILE_SCALAR_ROW_COUNTS:return "memory_totals";
        default:return NULL;
    }
}
static char *profile_run(bool software,bool hardware,enum defect defect,bool fail_clock,
                         unsigned log_failure,struct profile_observation *observation)
{
    CHECK(!unsetenv("GROAD_TANG_PROFILE"));CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));
    if(software)CHECK(!setenv("GROAD_TANG_PROFILE","1",1));
    if(hardware)CHECK(!setenv("GROAD_TANG_HW_PROFILE","1",1));
    struct model *m=calloc(1,sizeof *m);CHECK(m);m->wait_polls=2;m->capture_trace=observation!=NULL;
    struct taau_live *c=NULL;CHECK(!create(m,&c,IW,IH,OW,OH));
    m->defect=defect;
    failed_clock_calls=0;
    taau_live_set_profile_clock_for_test(c,failed_profile_clock,NULL);
    /* Install a failing clock even when disabled: no observation must occur. */
    if(!fail_clock&&(software||hardware))taau_live_set_profile_clock_for_test(c,taau_profile_clock,NULL);
    FILE *capture=tmpfile();CHECK(capture);int saved=dup(STDERR_FILENO);CHECK(saved>=0);
    CHECK(!fflush(stderr));
    int pipefd[2]={-1,-1};
    if(log_failure==1){CHECK(!pipe(pipefd));CHECK(!close(pipefd[0]));CHECK(dup2(pipefd[1],STDERR_FILENO)>=0);CHECK(!close(pipefd[1]));}
    else if(log_failure==2)CHECK(!close(STDERR_FILENO));
    else if(log_failure==3){int fd=open("/dev/full",O_WRONLY);CHECK(fd>=0);CHECK(dup2(fd,STDERR_FILENO)>=0);CHECK(!close(fd));}
    else CHECK(dup2(fileno(capture),STDERR_FILENO)>=0);
    unsigned char *src=calloc(1,IW*IH*4u),*dst=malloc(OW*OH*4u);CHECK(src&&dst);memset(dst,0x96,OW*OH*4u);
    const unsigned reads_before=m->reads;
    errno=EDOM;
    const int rc=taau_live_process(c,src,IW*4u,dst,OW*4u,UINT64_C(0x100000001));const int error=errno;
    const bool command_error=defect==NO_ECHO||defect==ERROR_REPLY||defect==BAD_EXEC||defect==BAD_RELEASE||defect==BAD_READ_DATA;
    const bool reject=command_error||(hardware&&defect>=PROFILE_OLD&&defect!=PROFILE_OVERFLOW);
    if(rc!=(reject?-1:0))CHECK(dup2(saved,STDERR_FILENO)>=0);
    CHECK(rc==(reject?-1:0));
    if(reject){CHECK(error==EPROTO||error==EIO||error==ETIMEDOUT||error==EILSEQ);CHECK(m->abort==(defect==BAD_READ_DATA?0u:1u)&&m->releases==(defect==BAD_RELEASE?1u:0u));for(size_t i=0;i<OW*OH*4u;++i)CHECK(dst[i]==0x96);}
    else {CHECK(error==EDOM);CHECK(m->releases==1&&!m->abort);}
    CHECK(m->profile_queries==((hardware&&defect!=ERROR_REPLY&&defect!=BAD_EXEC)?1u:0u));
    CHECK(failed_clock_calls==0||software||hardware);
    if(observation)*observation=(struct profile_observation){m->request_hash,m->submits,m->reads,m->writes,m->reply_submissions,m->now_calls,m->request_trace,m->request_trace_bytes};
    if(reject){const unsigned submitted=m->submits;CHECK(taau_live_process(c,src,IW*4u,dst,OW*4u,2)==-1);CHECK(m->submits==submitted);}
    CHECK(dup2(saved,STDERR_FILENO)>=0);CHECK(!close(saved));
    CHECK(!fseek(capture,0,SEEK_END));const long n=ftell(capture);CHECK(n>=0&&n<16384);
    char *text=calloc(1,(size_t)n+1u);CHECK(text);CHECK(!fseek(capture,0,SEEK_SET));CHECK(fread(text,1,(size_t)n,capture)==(size_t)n);CHECK(!fclose(capture));
    if(!software&&!hardware)CHECK(n==0);
    if((software||hardware)&&!log_failure){
        CHECK(strstr(text,"groad-taau-software-profile-v1"));CHECK(strstr(text,"groad-taau-native-commands-profile-v1"));
        CHECK((strstr(text,"groad-taau-hardware-profile-v1")!=NULL)==(hardware&&!reject));
        if(fail_clock)CHECK(strstr(text,"\"timing_valid\":false"));
        if(defect==PROFILE_OVERFLOW||defect==PROFILE_ROW_STREAM_OVERFLOW||defect==PROFILE_ROW_STREAM_PACKED_OVERFLOW)CHECK(strstr(text,"\"ratios_valid\":false"));
        if(command_error){CHECK(strstr(text,"\"result\":\"error\""));CHECK(strstr(text,"\"failed_phase\":\"upload\"")||strstr(text,"\"failed_phase\":\"execute_call\"")||strstr(text,"\"failed_phase\":\"guards\"")||strstr(text,"\"failed_phase\":\"release\""));}
    }
    const char *reason=hardware?profile_rejection_reason(defect):NULL;
    if(reason){
        CHECK(error==EPROTO&&m->abort==1&&!m->releases&&m->reads==reads_before);
        if(!log_failure){
            const char *line=strstr(text,"TAAU_PROFILE_REJECT ");CHECK(line);
            CHECK(!strstr(line+1,"TAAU_PROFILE_REJECT "));
            char expected[256];
            CHECK(snprintf(expected,sizeof expected,"\"reason\":\"%s\"",reason)>0);CHECK(strstr(line,expected));
            CHECK(strstr(line,"\"schema\":\"groad-taau-profile-rejection-v1\""));
            CHECK(strstr(line,"\"expected_frame_id\":\"0x0000000100000001\"")&&
                  strstr(line,"\"expected_frame_sequence\":1"));
            char raw[TAAU_PROFILE_BYTES*2u+1u];
            for(unsigned i=0;i<TAAU_PROFILE_BYTES;++i)
                CHECK(snprintf(raw+i*2u,3,"%02x",m->reply[TAAU_MAILBOX_HEADER+i])==2);
            CHECK(snprintf(expected,sizeof expected,"\"raw_payload_hex\":\"%s\"",raw)>0);CHECK(strstr(line,expected));
            const char *directory=getenv("TAAU_NATIVE_TEST_LOG_DIR");
            if(directory){
                char path[4096];CHECK(snprintf(path,sizeof path,"%s/rejected-profile-%u-INJECTED.jsonl",directory,(unsigned)defect)>0);
                FILE *f=fopen(path,"wx");CHECK(f);CHECK(fputs(text,f)>=0);CHECK(!fclose(f));
            }
        }
    }else if(!log_failure)CHECK(!strstr(text,"TAAU_PROFILE_REJECT "));
    taau_live_destroy(c);free(m);free(src);free(dst);
    CHECK(!unsetenv("GROAD_TANG_PROFILE"));CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));
    return text;
}
static void profiling(void)
{
    struct profile_observation off,on;
    char *a=profile_run(false,false,NONE,false,false,&off);free(a);
    a=profile_run(true,false,PROFILE_OLD,false,false,&on); /* old image still works: never queries op8 */
    CHECK(off.hash==on.hash&&off.submits==on.submits&&off.reads==on.reads&&off.writes==on.writes&&off.replies==on.replies&&off.now_calls==on.now_calls);
    CHECK(off.trace_bytes==on.trace_bytes&&off.trace_bytes>0&&!memcmp(off.trace,on.trace,off.trace_bytes));
    printf("CPU profile on/off: %zu exact request bytes, %u submissions and %u protocol-clock calls identical; no opcode8.\n",off.trace_bytes,off.submits,off.now_calls);
    free(off.trace);free(on.trace);
    const char *directory=getenv("TAAU_NATIVE_TEST_LOG_DIR");
    if(directory){char path[4096];CHECK(snprintf(path,sizeof path,"%s/profile-software.jsonl",directory)>0);FILE *f=fopen(path,"wx");CHECK(f);CHECK(fputs(a,f)>=0);CHECK(!fclose(f));}
    free(a);
    a=profile_run(true,true,NONE,false,false,NULL);
    if(directory){char path[4096];CHECK(snprintf(path,sizeof path,"%s/profile-hardware.jsonl",directory)>0);FILE *f=fopen(path,"wx");CHECK(f);CHECK(fputs(a,f)>=0);CHECK(!fclose(f));}
    free(a);
    a=profile_run(false,true,NONE,false,0,NULL);free(a); /* Hardware-only env implies CPU observations. */
    a=profile_run(true,true,PROFILE_ROW_STREAM,false,0,NULL);
    CHECK(strstr(a,"\"flags\":35")&&strstr(a,"\"engine_reads\":115200")&&
          strstr(a,"\"engine_writes\":1382400")&&strstr(a,"\"cache_clear_wait_cycles\":0"));
    if(directory){char path[4096];CHECK(snprintf(path,sizeof path,"%s/profile-row-stream-INJECTED.jsonl",directory)>0);FILE *f=fopen(path,"wx");CHECK(f);CHECK(fputs(a,f)>=0);CHECK(!fclose(f));}free(a);
    a=profile_run(false,true,PROFILE_ROW_STREAM_OVERFLOW,false,0,NULL);
    CHECK(strstr(a,"\"flags\":51")&&strstr(a,"\"ratios_valid\":false"));free(a);
    a=profile_run(true,true,PROFILE_ROW_STREAM_PACKED,false,0,NULL);
    CHECK(strstr(a,"\"engine_cycles\":374400")&&strstr(a,"\"flags\":35"));
    if(directory){char path[4096];CHECK(snprintf(path,sizeof path,"%s/profile-packed-INJECTED.jsonl",directory)>0);FILE *f=fopen(path,"wx");CHECK(f);CHECK(fputs(a,f)>=0);CHECK(!fclose(f));}free(a);
    a=profile_run(true,true,PROFILE_ROW_STREAM_PACKED_OVERFLOW,false,0,NULL);free(a);
    a=profile_run(true,true,PROFILE_SCALAR_RATE_BOUNDARY,false,0,NULL);free(a);
    a=profile_run(true,true,PROFILE_ROW_STREAM_HIGH_CYCLES,false,0,NULL);free(a);
    a=profile_run(true,true,PROFILE_OVERFLOW,false,0,NULL);
    if(directory){char path[4096];CHECK(snprintf(path,sizeof path,"%s/profile-overflow.jsonl",directory)>0);FILE *f=fopen(path,"wx");CHECK(f);CHECK(fputs(a,f)>=0);CHECK(!fclose(f));}free(a);
    a=profile_run(true,false,NONE,true,false,NULL);free(a);
    for(unsigned log_failure=1;log_failure<=3;++log_failure){a=profile_run(true,false,NONE,false,log_failure,NULL);free(a);}
    a=profile_run(true,false,ERROR_REPLY,true,0,NULL);free(a);
    a=profile_run(true,false,ERROR_REPLY,false,1,NULL);free(a);
    const enum defect partial[]={NO_ECHO,ERROR_REPLY,BAD_EXEC,BAD_RELEASE,BAD_READ_DATA};
    for(size_t i=0;i<sizeof partial/sizeof partial[0];++i){a=profile_run(true,false,partial[i],false,0,NULL);free(a);}
    a=profile_run(true,true,ERROR_REPLY,false,0,NULL);free(a); /* No query after failed EXEC. */
    const enum defect invalid[]={PROFILE_OLD,PROFILE_BAD_MAGIC,PROFILE_BAD_VERSION,PROFILE_BAD_FLAGS,
        PROFILE_BAD_CLOCK,PROFILE_BAD_ID,PROFILE_BAD_SEQUENCE,PROFILE_BAD_COUNT,PROFILE_BAD_LENGTH,
        PROFILE_BAD_PARTITION,PROFILE_BAD_READ_COUNTS,PROFILE_BAD_WRITES,PROFILE_BAD_CRC,PROFILE_WRONG_NONCE,
        PROFILE_BAD_CYCLES,PROFILE_BAD_OPERATIONS,PROFILE_BAD_WAIT,PROFILE_BAD_CACHE,
        PROFILE_UNKNOWN_FLAGS,PROFILE_ROW_STREAM_BAD_READS,PROFILE_ROW_STREAM_BAD_WRITES,
        PROFILE_ROW_STREAM_BAD_BACKEND_READS,PROFILE_ROW_STREAM_BAD_BACKEND_WRITES,
        PROFILE_ROW_STREAM_LEGACY_COUNTS,PROFILE_SCALAR_ROW_COUNTS,
        PROFILE_ROW_STREAM_RATE_EXCEEDED,PROFILE_SCALAR_RATE_EXCEEDED,
        PROFILE_ROW_STREAM_BACKEND_RATE_EXCEEDED,PROFILE_BAD_ARG0,PROFILE_ZERO_CYCLES,
        PROFILE_SCALAR_SUM_OVERFLOW};
    for(size_t i=0;i<sizeof invalid/sizeof invalid[0];++i){a=profile_run(true,true,invalid[i],false,false,NULL);free(a);}
    for(unsigned log_failure=1;log_failure<=3;++log_failure){
        a=profile_run(true,true,PROFILE_BAD_MAGIC,false,log_failure,NULL);free(a);
    }
}
static void two_frame_profiles(bool hardware)
{
    const char *directory=getenv("TAAU_NATIVE_TEST_LOG_DIR");if(!directory)return;
    CHECK(!setenv("GROAD_TANG_PROFILE","1",1));
    if(hardware)CHECK(!setenv("GROAD_TANG_HW_PROFILE","1",1));
    struct model *m=calloc(1,sizeof *m);CHECK(m);m->wait_polls=2;
    struct taau_live *c=NULL;CHECK(!create(m,&c,IW,IH,OW,OH));
    char path[4096];CHECK(snprintf(path,sizeof path,"%s/two-frame-%s-INJECTED.jsonl",directory,hardware?"hardware":"software")>0);
    FILE *capture=fopen(path,"wx");CHECK(capture);int saved=dup(STDERR_FILENO);CHECK(saved>=0);
    CHECK(dup2(fileno(capture),STDERR_FILENO)>=0);
    unsigned char *src=calloc(1,IW*IH*4u),*dst=malloc(OW*OH*4u);CHECK(src&&dst);
    for(unsigned i=1;i<=2;++i){errno=EDOM;CHECK(!taau_live_process(c,src,IW*4u,dst,OW*4u,UINT64_C(0x100000000)+i));CHECK(errno==EDOM);}
    CHECK(m->releases==2&&!m->abort&&m->profile_queries==(hardware?2u:0u));
    taau_live_destroy(c);CHECK(!m->abort&&m->closes==1);free(src);free(dst);free(m);
    CHECK(dup2(saved,STDERR_FILENO)>=0);CHECK(!close(saved));CHECK(!fclose(capture));
    CHECK(!unsetenv("GROAD_TANG_PROFILE"));CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));
}
int main(void)
{
#ifdef TAAU_NATIVE_ECHO_COMPARE_TEST
    echo_compare_regressions();
    first_write_pacing_regressions();
#ifdef TAAU_NATIVE_ECHO_COMPARE_ONLY
    if(TAAU_MAILBOX_VERSION==6u){
        bounded_poll_policy(0,TAAU_MB_WRITE);
        bounded_poll_policy(2,TAAU_MB_WRITE);
        bounded_poll_policy(33,TAAU_MB_WRITE);
    }
    puts("Private CPU echo comparison and first-WRITE pacing PASS; no hardware executed.");
    printf("%u checks\n", checks);
    return 0;
#endif
#endif
    CHECK(!unsetenv("GROAD_TANG_NATIVE_DIAGNOSTICS"));
    CHECK(!unsetenv("GROAD_TANG_PROFILE"));CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));
    profiling();
    two_frame_profiles(false);two_frame_profiles(true);
    codec();invalid_private_limits();unsupported_geometry();
    const unsigned read_boundary_waits[]={0,1,2};
    for(size_t i=0;i<sizeof read_boundary_waits/sizeof read_boundary_waits[0];++i)
        bounded_poll_policy(read_boundary_waits[i],TAAU_MB_READ);
    const unsigned waits[]={0,1,8,9,10,16};
    for(size_t i=0;i<sizeof waits/sizeof waits[0];++i)bounded_poll_policy(waits[i],0);
    const unsigned read_waits[]={32,33,34,40};
    for(size_t i=0;i<sizeof read_waits/sizeof read_waits[0];++i){
        bounded_poll_policy(read_waits[i],TAAU_MB_READ);
        bounded_poll_policy(read_waits[i],TAAU_MB_WRITE);
    }
    interrupted_backoff();hot_poll_deadline();
    data_backoff_failure(TAAU_MB_READ,false);data_backoff_failure(TAAU_MB_READ,true);
    data_backoff_failure(TAAU_MB_WRITE,false);data_backoff_failure(TAAU_MB_WRITE,true);
    timed_read_readiness();read_pacing_clock_failure(false);read_pacing_clock_failure(true);
    success(IW,IH,OW,OH);
    opening_failure(OLD_IMAGE);opening_failure(BAD_CRC);opening_failure(WRONG_NONCE);
    diagnostic_open_failure(NO_ECHO,"native-echo-idle-bytes-mismatch-timeout","\"poll_index\":0");
    diagnostic_open_failure(REPLY_POISON,"native-reply-idle-packet-not-accepted-timeout","\"poll_index\":1");
    diagnostic_open_failure(BAD_CRC,"native-reply-idle-packet-not-accepted-timeout","\"packet_accept\":0");
    diagnostic_open_failure(OLD_IMAGE,"protocol-no-matching-DONE-before-deadline","exact-current-request-echo-wait");
    diagnostic_open_failure(WRONG_NONCE,"protocol-no-matching-DONE-before-deadline","CRC-valid-unmatched-command");
    diagnostic_open_failure(OPEN_BUSY,"protocol-no-matching-DONE-before-deadline","matching-busy-header");
    diagnostic_open_failure(OPEN_ERROR,"protocol-matching-error-response","matching-error-header");
    frame_failure(ERROR_REPLY);frame_failure(BAD_EXEC);frame_failure(BAD_RELEASE);
    frame_failure(STALE_READ_SEQUENCE);frame_failure(STALE_READ_NONCE);frame_failure(BAD_READ_CRC);
    /* A valid CRC does not claim arithmetic parity: that requires a real
     * whole-frame hardware comparison, beyond this transport peer. */
    puts("Native live mailbox peer PASS; no CPU upscaler or hardware execution.");printf("%u checks\n",checks);return 0;
}
