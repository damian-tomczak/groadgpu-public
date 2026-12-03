/* SPDX-License-Identifier: GPL-2.0 */
#define _DEFAULT_SOURCE
#include "taau_native_dma_test.h"
#include "../vendor/gowin_pcie_demo/include/gowin_pcie_bar_drv_uapi.h"
#include "../vendor/gowin_pcie_demo/include/gowin_native_dma_uapi.h"
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static unsigned checks;
#define CHECK(x) do { ++checks; if (!(x)) { fprintf(stderr,"line %d: %s\n",__LINE__,#x); exit(1); } } while (0)
enum injection { CLEAN, DELAYED, STALE_IDLE, DOORBELL_EINTR, SOURCE_CHANGED,
    GUARD_CHANGED, READ_ERROR, WRONG_ID, NON_CHAR, UNALIGNED, DUPLICATE,
    KERNEL_POINTER, MAP_ERROR, QUIESCE_ERROR, LATE_READBACK, LATE_COMPLETE,
    CHANNEL_BUSY, ABORT_OVERWRITE, PAYLOAD_CHANGED };
enum h2c_script_fault {
    H2C_SCRIPT_GOOD, H2C_READ_ERROR, H2C_READ_ONES, H2C_PAUSE_EINTR,
    H2C_TIMEOUT_BEFORE_READ, H2C_TIMEOUT_AFTER_READ,
    H2C_NEGATIVE_BEFORE_READ, H2C_NEGATIVE_AFTER_READ,
    H2C_BACKWARD_BEFORE_READ, H2C_BACKWARD_AFTER_READ
};
struct peer {
    enum injection inject;
    _Alignas(64) unsigned char buffer[2][16384+64];
    unsigned char reply[TAAU_NATIVE_DMA_MAX_BYTES];
    unsigned map_offset,mutation_byte;
    bool indexed_corruption;
    unsigned selected, allocations, releases, maps, unmaps, closes, quiesces, aborts;
    unsigned doorbell[2], writes, tags[256], tag_count, readback, reads, post_abort_reads;
    uint32_t desc[2][4];
    bool pending_h2c, pending_c2h;
    int64_t now;
    const uint32_t *h2c_script;
    unsigned h2c_script_count, h2c_script_next, h2c_pauses, h2c_fault_at;
    enum h2c_script_fault h2c_fault;
    bool after_h2c_status_read;
    unsigned char payload_mask;
    bool paired_payload,expire_payload_wait;
    unsigned payload_wait_pauses;
};
static unsigned char *mapping(struct peer *p,unsigned index)
{return p->buffer[index]+p->map_offset;}
static int peer_open(void *v,const char *s,int f)
{ (void)v; CHECK(!strcmp(s,"/dev/model-native")); CHECK(f==(O_RDWR|O_CLOEXEC)); return 91; }
static int peer_close(void *v,int fd)
{ struct peer *p=v; CHECK(fd==91); ++p->closes; return 0; }
static int peer_stat(void *v,int fd,struct stat *s)
{ struct peer *p=v; CHECK(fd==91); memset(s,0,sizeof *s);s->st_mode=p->inject==NON_CHAR?S_IFREG:S_IFCHR;return 0; }
static void finish(struct peer *p)
{
    const size_t n=(size_t)p->desc[1][2]*4u;
    if (p->pending_h2c) {
        for(size_t i=0;i<n;++i)mapping(p,1)[1024+i]=(unsigned char)(mapping(p,0)[1024+i]^0xffu);
    } else memcpy(mapping(p,1)+1024,p->reply,n);
    if(p->inject==SOURCE_CHANGED)mapping(p,0)[p->indexed_corruption?p->mutation_byte:42u]^=1;
    if(p->inject==GUARD_CHANGED)mapping(p,1)[p->indexed_corruption?p->mutation_byte:16383u]^=1;
    if(p->inject==PAYLOAD_CHANGED){
        const unsigned char mask=p->payload_mask?p->payload_mask:1u;
        mapping(p,1)[1024+p->mutation_byte]^=mask;
        if(p->paired_payload)mapping(p,1)[1024+p->mutation_byte+8u]^=mask;
    }
    p->pending_h2c=p->pending_c2h=false;
}
static int peer_ioctl(void *v,int fd,unsigned long c,void *a)
{
    struct peer *p=v;struct gowin_iotcl_param *b=a;CHECK(fd==91);
    if (c == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS ||
        c == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)a)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if(c==GOWIN_NATIVE_DMA_CAPS){errno=ENOTTY;return -1;}
    if(c==GOWIN_QUIESCE){++p->quiesces;if(p->inject==QUIESCE_ERROR){errno=EIO;return -1;}return 0;}
    if(c==GOWIN_ABORT){
        ++p->aborts;
        if(p->inject==ABORT_OVERWRITE)memset(p->buffer,0x44,sizeof p->buffer);
        errno=EIO;return -1;
    }
    CHECK(b!=NULL);
    if(c==GOWIN_CONFIG_READ_DWORD){CHECK(b->cfg_type==2);b->cfg_dword=b->cfg_where==0?(p->inject==WRONG_ID?0:0x110022c2u):b->cfg_where==0x80?0x10u:0x2910u;return 0;}
    if(c==GOWIN_REQUEST_DMA_MEM){
        unsigned i=(unsigned)b->dma_idx;CHECK(i<2);CHECK(b->dma_size==16384);CHECK(!b->dma_realloc);++p->allocations;
        b->dma_handle=UINT64_C(0x100000000)+(p->inject==DUPLICATE?0:(uint64_t)i*16384u)+(p->inject==UNALIGNED?4096u:0u);
        b->dma_addr=p->inject==KERNEL_POINTER?(void *)(uintptr_t)1:NULL;return 0;
    }
    if(c==GOWIN_SWITCH_BAR_OR_MEM){CHECK(b->dma_select==1);CHECK(b->index>=0&&b->index<2);p->selected=(unsigned)b->index;return 0;}
    if(c==GOWIN_RELEASE_DMA_MEM){CHECK(b->dma_idx>=0&&b->dma_idx<2);++p->releases;return 0;}
    CHECK(c==GOWIN_BAR_READ_DWORD||c==GOWIN_BAR_WRITE_DWORD);CHECK(b->bar_idx==0&&b->bar_type==2);
    uint32_t off=b->bar_offset;
    if(c==GOWIN_BAR_READ_DWORD){
        ++p->reads;if(p->aborts)++p->post_abort_reads;
        if(off==0x114 && p->h2c_script && p->pending_h2c && !p->pending_c2h){
            CHECK(p->h2c_script_next<p->h2c_script_count);
            b->bar_dword=p->h2c_script[p->h2c_script_next++];
            p->after_h2c_status_read=true;
            if(p->h2c_script_next==p->h2c_fault_at){
                if(p->h2c_fault==H2C_READ_ERROR){errno=ENODEV;return -1;}
                if(p->h2c_fault==H2C_READ_ONES)b->bar_dword=UINT32_MAX;
            }
            return 0;
        }
        if(p->inject==READ_ERROR&&p->doorbell[1]){errno=ENODEV;return -1;}
        if(off==0)b->bar_dword=3;
        else {CHECK(off==0x114||off==0x214);if(off==0x114&&p->pending_h2c&&!p->doorbell[1]){++p->readback;if(p->inject==LATE_READBACK)p->now=2000000;}b->bar_dword=off==0x214&&p->doorbell[1]&&p->inject==CHANNEL_BUSY?0:0xc0000000u;}
        return 0;
    }
    ++p->writes;
    if(off<0x100){CHECK(off==0x20||off==8||off==0);if(off==0x20)CHECK(b->bar_dword==0x2910);return 0;}
    unsigned ch=off>=0x200;unsigned index=(off-(ch?0x200u:0x100u))/4u;
    CHECK(index<4);p->desc[ch][index]=b->bar_dword;
    if(index==3){
        ++p->doorbell[ch];CHECK(p->desc[ch][0]==1024u+ch*16384u);CHECK(p->desc[ch][1]==1);CHECK(p->desc[ch][2]>0&&p->desc[ch][2]<=TAAU_NATIVE_DMA_MAX_BYTES/4u);
        CHECK(b->bar_dword>=16&&b->bar_dword<=31);p->tags[p->tag_count++]=b->bar_dword;
        if(!ch){
            p->pending_h2c=true;
            p->h2c_script_next=0;
            p->after_h2c_status_read=false;
        }
        else {
            if(p->h2c_script){
                CHECK(p->h2c_script_count>=3u);
                CHECK(p->h2c_script_next==p->h2c_script_count);
                CHECK(p->h2c_script[p->h2c_script_next-1u]==UINT32_C(0xc0000000));
                CHECK(p->h2c_script[p->h2c_script_next-2u]==UINT32_C(0xc0000000));
            }
            const size_t bytes=(size_t)p->desc[1][2]*4u;
            for(size_t i=0;i<bytes;++i){
                const unsigned char expected=p->pending_h2c?
                    (unsigned char)(mapping(p,0)[1024+i]^1u):(unsigned char)(0x96u+i);
                CHECK(mapping(p,1)[1024+i]==expected);
            }
            p->pending_c2h=true;
            if(p->inject!=STALE_IDLE&&p->inject!=DELAYED&&p->inject!=ABORT_OVERWRITE)finish(p);
            if(p->inject==LATE_COMPLETE)p->now=2000000;
            if(p->inject==DOORBELL_EINTR){errno=EINTR;return -1;}
        }
    }
    return 0;
}
static void *peer_map(void *v,size_t n,int fd)
{struct peer *p=v;CHECK(fd==91&&n==16384);++p->maps;if(p->inject==MAP_ERROR){errno=ENOMEM;return MAP_FAILED;}return mapping(p,p->selected);}
static int peer_unmap(void *v,void *m,size_t n)
{struct peer *p=v;CHECK(n==16384);CHECK(m==mapping(p,0)||m==mapping(p,1));++p->unmaps;return 0;}
static int64_t peer_now(void *v)
{
    struct peer *p=v;
    const bool after=p->after_h2c_status_read;
    p->after_h2c_status_read=false;
    if(p->h2c_script && p->pending_h2c && !p->pending_c2h &&
       p->h2c_script_next==p->h2c_fault_at){
        const enum h2c_script_fault fault=p->h2c_fault;
        if((after && fault==H2C_TIMEOUT_AFTER_READ) ||
           (!after && fault==H2C_TIMEOUT_BEFORE_READ))p->now+=2000000;
        if((after && fault==H2C_NEGATIVE_AFTER_READ) ||
           (!after && fault==H2C_NEGATIVE_BEFORE_READ))return -1;
        if((after && fault==H2C_BACKWARD_AFTER_READ) ||
           (!after && fault==H2C_BACKWARD_BEFORE_READ))return 999;
    }
    return p->now;
}
static int peer_pause(void *v)
{
    struct peer *p=v;
    if(p->h2c_script && p->pending_h2c && !p->pending_c2h){
        ++p->h2c_pauses;
        p->now+=20000;
        if(p->h2c_fault==H2C_PAUSE_EINTR){errno=EINTR;return -1;}
    }else p->now+=1000000;
    if(p->expire_payload_wait && p->inject==PAYLOAD_CHANGED && p->doorbell[1]){
        ++p->payload_wait_pauses;
        p->now+=1000000;
    }
    if(p->inject==DELAYED && p->pending_c2h)finish(p);
    return 0;
}
static struct taau_native_dma *make(struct peer *p)
{
    const struct taau_native_dma_io io={p,peer_open,peer_close,peer_stat,peer_ioctl,peer_map,peer_unmap,peer_now,peer_pause};
    struct taau_native_dma *d=NULL;
    int r=taau_native_dma_open_with_io(&d,"/dev/model-native",2,&io);
    if(p->inject==WRONG_ID||p->inject==NON_CHAR||p->inject==UNALIGNED||p->inject==DUPLICATE||p->inject==KERNEL_POINTER||p->inject==MAP_ERROR){CHECK(r==-1&&!d);return NULL;}
    CHECK(r==0&&d);return d;
}
static int accept_reply(void *v,const unsigned char *packet,size_t n)
{struct peer *p=v;return memcmp(packet,p->reply,n)?0:1;}
static int reject_reply(void *v,const unsigned char *packet,size_t n)
{(void)v;(void)packet;(void)n;return -1;}
static void success(enum injection injection)
{
    struct peer p={.inject=injection};struct taau_native_dma *d=make(&p);unsigned char request[1024],output[1024];
    for(size_t i=0;i<1024;++i){request[i]=(unsigned char)(i*37u+5u);p.reply[i]=(unsigned char)(i*13u+42u);}
    for(unsigned i=0;i<20;++i)CHECK(!taau_native_dma_echo(d,request,sizeof request));
    CHECK(p.doorbell[0]==20&&p.doorbell[1]==20);CHECK(p.readback>=2); /* peer counter only distinguishes first pair */
    CHECK(p.tags[0]==16&&p.tags[30]==31&&p.tags[32]==16);
    CHECK(!taau_native_dma_receive(d,output,sizeof output,accept_reply,&p));CHECK(!memcmp(output,p.reply,sizeof output));
    CHECK(p.doorbell[0]==20&&p.doorbell[1]==21);
    CHECK(!taau_native_dma_close(d));CHECK(p.quiesces==1&&p.aborts==0&&p.releases==2&&p.unmaps==2&&p.closes==1);
}
static void failure(enum injection injection,int error)
{
    struct peer p={.inject=injection};struct taau_native_dma *d=make(&p);unsigned char request[128]={0};
    CHECK(taau_native_dma_echo(d,request,sizeof request)==-1&&errno==error);
    CHECK(p.doorbell[0]==1&&p.doorbell[1]==1&&p.aborts==1);
    const unsigned writes=p.writes;CHECK(taau_native_dma_echo(d,request,sizeof request)==-1&&errno==error);CHECK(p.writes==writes&&p.aborts==1);
    CHECK(taau_native_dma_close(d)==-1&&errno==error);CHECK(!p.quiesces&&!p.releases&&p.unmaps==2&&p.closes==1);
}
static void h2c_script_success(const uint32_t *statuses,unsigned count,unsigned pauses)
{
    struct peer p={.now=1000,.h2c_script=statuses,.h2c_script_count=count};
    struct taau_native_dma *d=make(&p);
    unsigned char request[1024];
    for(unsigned iteration=0;iteration<2u;++iteration){
        for(size_t i=0;i<sizeof request;++i)
            request[i]=(unsigned char)(i*37u+iteration);
        errno=EDOM;
        CHECK(!taau_native_dma_echo(d,request,sizeof request));
        CHECK(errno==EDOM);
        CHECK(p.h2c_script_next==count && p.h2c_pauses==(iteration+1u)*pauses);
        CHECK(p.doorbell[0]==iteration+1u && p.doorbell[1]==iteration+1u);
        CHECK(!p.aborts);
    }
    CHECK(!taau_native_dma_close(d));
    CHECK(p.quiesces==1u && p.releases==2u && p.unmaps==2u && p.closes==1u);
}
static void h2c_script_failure(enum h2c_script_fault fault,unsigned at,
                               unsigned reads,unsigned pauses,int error)
{
    const uint32_t idle=UINT32_C(0xc0000000),busy=UINT32_C(0x40000000);
    const uint32_t statuses[]={idle,busy,busy,busy,busy,busy,idle,idle};
    struct peer p={.now=1000,.h2c_script=statuses,
        .h2c_script_count=sizeof statuses/sizeof statuses[0],
        .h2c_fault=fault,.h2c_fault_at=at};
    struct taau_native_dma *d=make(&p);
    const unsigned char request[1024]={0};
    CHECK(taau_native_dma_echo(d,request,sizeof request)==-1 && errno==error);
    CHECK(p.h2c_script_next==reads && p.h2c_pauses==pauses);
    CHECK(p.doorbell[0]==1u && !p.doorbell[1] && p.aborts==1u);
    const unsigned previous_reads=p.reads,previous_writes=p.writes;
    CHECK(taau_native_dma_echo(d,request,sizeof request)==-1 && errno==error);
    CHECK(p.reads==previous_reads && p.writes==previous_writes && p.aborts==1u);
    CHECK(taau_native_dma_close(d)==-1 && errno==error);
    CHECK(!p.quiesces && !p.releases && !p.post_abort_reads);
    CHECK(p.unmaps==2u && p.closes==1u);
}
static void h2c_hot_busy_regressions(void)
{
    const uint32_t idle=UINT32_C(0xc0000000),busy=UINT32_C(0x40000000);
    const unsigned busy_counts[]={0,1,3,4,5,8};
    for(size_t i=0;i<sizeof busy_counts/sizeof busy_counts[0];++i){
        const unsigned count=busy_counts[i];
        uint32_t statuses[11]={idle};
        for(unsigned b=0;b<count;++b)statuses[b+1u]=busy;
        statuses[count+1u]=statuses[count+2u]=idle;
        h2c_script_success(statuses,count+3u,count>4u?count-4u:0u);
    }
    /* The initial flush is excluded. Every intervening BUSY resets the IDLE
     * confirmation, while the four-hot-BUSY budget spans the whole wait. */
    const uint32_t mixed[]={idle,busy,busy,idle,busy,busy,idle,busy,idle,idle};
    h2c_script_success(mixed,sizeof mixed/sizeof mixed[0],1u);
    /* A BUSY initial flush does not consume any hot-BUSY budget. */
    const uint32_t busy_flush[]={busy,busy,busy,busy,busy,idle,idle};
    h2c_script_success(busy_flush,sizeof busy_flush/sizeof busy_flush[0],0u);

    h2c_script_failure(H2C_READ_ERROR,3u,3u,0u,ENODEV);
    h2c_script_failure(H2C_READ_ONES,3u,3u,0u,EIO);
    h2c_script_failure(H2C_READ_ERROR,8u,8u,1u,ENODEV);
    h2c_script_failure(H2C_READ_ONES,8u,8u,1u,EIO);
    h2c_script_failure(H2C_PAUSE_EINTR,0u,6u,1u,EINTR);
    h2c_script_failure(H2C_TIMEOUT_BEFORE_READ,3u,3u,0u,ETIMEDOUT);
    h2c_script_failure(H2C_TIMEOUT_AFTER_READ,3u,3u,0u,ETIMEDOUT);
    h2c_script_failure(H2C_NEGATIVE_BEFORE_READ,3u,3u,0u,EIO);
    h2c_script_failure(H2C_NEGATIVE_AFTER_READ,3u,3u,0u,EIO);
    h2c_script_failure(H2C_BACKWARD_BEFORE_READ,3u,3u,0u,EIO);
    h2c_script_failure(H2C_BACKWARD_AFTER_READ,3u,3u,0u,EIO);
}
struct captured_log { FILE *file; int saved; };
static struct captured_log start_log(bool enabled)
{
    struct captured_log capture={tmpfile(),dup(STDERR_FILENO)};
    CHECK(capture.file&&capture.saved>=0);CHECK(!fflush(stderr));
    CHECK(dup2(fileno(capture.file),STDERR_FILENO)>=0);
    if(enabled)CHECK(!setenv("GROAD_TANG_NATIVE_DIAGNOSTICS","1",1));
    else CHECK(!unsetenv("GROAD_TANG_NATIVE_DIAGNOSTICS"));
    return capture;
}
static char *finish_log(struct captured_log capture)
{
    CHECK(!fflush(stderr));CHECK(dup2(capture.saved,STDERR_FILENO)>=0);CHECK(!close(capture.saved));
    CHECK(!fseek(capture.file,0,SEEK_END));long n=ftell(capture.file);CHECK(n>=0);
    CHECK(!fseek(capture.file,0,SEEK_SET));char *text=malloc((size_t)n+1u);CHECK(text);
    CHECK(fread(text,1,(size_t)n,capture.file)==(size_t)n);text[n]=0;CHECK(!fclose(capture.file));
    CHECK(!unsetenv("GROAD_TANG_NATIVE_DIAGNOSTICS"));return text;
}
static void preserve_log(unsigned id,const char *text)
{
    const char *directory=getenv("TAAU_NATIVE_TEST_LOG_DIR");if(!directory)return;
    char path[4096];int n=snprintf(path,sizeof path,"%s/dma-%u.jsonl",directory,id);
    CHECK(n>0&&(size_t)n<sizeof path);FILE *file=fopen(path,"wx");CHECK(file);
    CHECK(fputs(text,file)>=0);CHECK(!fclose(file));
}
static void exact_hex(const char *log,const char *field,const unsigned char *bytes,size_t count)
{
    const char digits[]="0123456789abcdef";char expected[2100];
    int prefix=snprintf(expected,sizeof expected,"\"%s\":\"",field);CHECK(prefix>0);
    size_t at=(size_t)prefix;
    for(size_t i=0;i<count;++i){expected[at++]=digits[bytes[i]>>4];expected[at++]=digits[bytes[i]&15u];}
    expected[at++]='"';expected[at]=0;CHECK(strstr(log,expected)!=NULL);
}
static void diagnostic_failure(enum injection injection,const char *kind,bool rx_present)
{
    struct captured_log capture=start_log(true);
    struct peer p={.inject=injection};struct taau_native_dma *d=make(&p);
    unsigned char request[1024],observed[1024];
    for(size_t i=0;i<sizeof request;++i){
        request[i]=(unsigned char)(i*29u+8u);
        observed[i]=(unsigned char)(request[i]^(injection==STALE_IDLE||injection==ABORT_OVERWRITE?1u:0xffu));
    }
    taau_native_dma_diagnostic_command(d,1,UINT64_C(0x12345678abcdef01),1);
    const int expected_error=injection==READ_ERROR?ENODEV:ETIMEDOUT;
    CHECK(taau_native_dma_echo(d,request,sizeof request)==-1&&errno==expected_error);
    const unsigned reads=p.reads,writes=p.writes;
    CHECK(taau_native_dma_echo(d,request,sizeof request)==-1&&errno==expected_error);
    CHECK(p.reads==reads&&p.writes==writes&&p.aborts==1);
    CHECK(taau_native_dma_close(d)==-1&&errno==expected_error);
    CHECK(!p.post_abort_reads&&!p.quiesces&&!p.releases);
    char *log=finish_log(capture);
    CHECK(strstr(log,"first-failure-before-abort")!=NULL);
    CHECK(strstr(strstr(log,"first-failure-before-abort")+1,"first-failure-before-abort")==NULL);
    CHECK(strstr(log,kind)!=NULL);
    CHECK(strstr(log,"\"bytes\":1024")&&strstr(log,"\"tag\":16"));
    CHECK(strstr(log,"\"source_dma_allocation\":\"0x0000000100000000\""));
    CHECK(strstr(log,"\"c2h_descriptor_address\":\"0x0000000100004400\""));
    exact_hex(log,"tx_hex",request,sizeof request);
    if(rx_present)exact_hex(log,"rx_hex",observed,sizeof observed);
    else CHECK(strstr(log,"\"rx_hex\":null"));
    if(injection==STALE_IDLE){
        CHECK(strstr(log,"\"h2c_status_valid\":true"));
        CHECK(strstr(log,"\"c2h_status\":\"0xc0000000\""));
        CHECK(strstr(log,"\"packet_accept\":0"));
    }
    if(injection==CHANNEL_BUSY)CHECK(strstr(log,"\"c2h_status\":\"0x00000000\""));
    if(injection==READ_ERROR)CHECK(strstr(log,"\"h2c_status_valid\":false"));
    if(injection==ABORT_OVERWRITE)CHECK(p.buffer[1][1024]==0x44);
    preserve_log((unsigned)injection,log);
    free(log);
}
static void diagnostics(void)
{
    struct captured_log capture=start_log(false);
    struct peer p={0};struct taau_native_dma *d=make(&p);unsigned char request[128]={0};
    CHECK(!taau_native_dma_echo(d,request,sizeof request));CHECK(!taau_native_dma_close(d));
    char *log=finish_log(capture);CHECK(!*log);free(log);
    diagnostic_failure(STALE_IDLE,"native-echo-idle-bytes-mismatch-timeout",true);
    diagnostic_failure(CHANNEL_BUSY,"native-channel-idle-not-established-timeout",true);
    diagnostic_failure(READ_ERROR,"native-transfer-error",false);
    diagnostic_failure(ABORT_OVERWRITE,"native-echo-idle-bytes-mismatch-timeout",true);
    diagnostic_failure(LATE_COMPLETE,"native-deadline-expired-despite-idle-and-valid-packet",true);
    /* A later shorter C2H keeps the entire previously submitted TX packet,
     * not a misleading truncation to the current receive length. */
    capture=start_log(true);struct peer short_rx={0};d=make(&short_rx);
    unsigned char long_tx[1024],out[128];
    for(size_t i=0;i<sizeof long_tx;++i)long_tx[i]=(unsigned char)(i*5u);
    CHECK(!taau_native_dma_echo(d,long_tx,sizeof long_tx));
    CHECK(taau_native_dma_receive(d,out,sizeof out,reject_reply,NULL)==-1&&errno==EPROTO);
    CHECK(taau_native_dma_close(d)==-1);
    log=finish_log(capture);exact_hex(log,"tx_hex",long_tx,sizeof long_tx);
    CHECK(strstr(log,"\"tx_snapshot_bytes\":1024")&&strstr(log,"\"rx_snapshot_bytes\":128"));
    preserve_log(100,log);free(log);
    /* Diagnostics must preserve the exact ordinary I/O sequence. */
    unsigned reads[2],writes[2];
    for(unsigned enabled=0;enabled<2;++enabled){
        capture=start_log(enabled!=0);struct peer same={.inject=STALE_IDLE};d=make(&same);
        CHECK(taau_native_dma_echo(d,request,sizeof request)==-1&&errno==ETIMEDOUT);
        CHECK(taau_native_dma_close(d)==-1);reads[enabled]=same.reads;writes[enabled]=same.writes;
        log=finish_log(capture);free(log);
    }
    CHECK(reads[0]==reads[1]&&writes[0]==writes[1]);
}
static void one_corruption(enum injection injection,unsigned where,unsigned bytes,unsigned alignment)
{
    struct peer p={.inject=injection,.map_offset=alignment,.mutation_byte=where,.indexed_corruption=true};
    struct taau_native_dma *d=make(&p);unsigned char request[1024];
    for(unsigned i=0;i<bytes;++i)request[i]=(unsigned char)(i*37u+9u);
    CHECK(((uintptr_t)mapping(&p,0)&63u)==alignment);
    const int error=injection==PAYLOAD_CHANGED?ETIMEDOUT:EOVERFLOW;
    CHECK(taau_native_dma_echo(d,request,bytes)==-1&&errno==error);
    const unsigned reads=p.reads,writes=p.writes;
    CHECK(p.doorbell[0]==1&&p.doorbell[1]==1&&p.aborts==1);
    CHECK(taau_native_dma_echo(d,request,bytes)==-1&&errno==error);
    CHECK(p.reads==reads&&p.writes==writes&&p.aborts==1);
    CHECK(taau_native_dma_close(d)==-1&&errno==error);
    CHECK(!p.post_abort_reads&&!p.quiesces&&!p.releases);
}
static void private_echo_success(unsigned bytes,unsigned alignment)
{
    struct peer p={.map_offset=alignment};
    struct taau_native_dma *d=make(&p);
    unsigned char request[TAAU_NATIVE_DMA_MAX_BYTES];
    for(unsigned i=0;i<bytes;++i)request[i]=(unsigned char)(i*37u+(i>>8)+0x5au);
    CHECK(!taau_native_dma_echo(d,request,bytes));
    CHECK(p.doorbell[0]==1u && p.doorbell[1]==1u && !p.aborts);
    CHECK(!taau_native_dma_close(d));
    CHECK(p.quiesces==1u && p.releases==2u && p.unmaps==2u && p.closes==1u);
}
static void private_echo_corruption(unsigned bytes,unsigned where,unsigned char mask,
                                     bool paired,unsigned alignment)
{
    struct peer p={.inject=PAYLOAD_CHANGED,.map_offset=alignment,
        .mutation_byte=where,.payload_mask=mask,.paired_payload=paired,
        .expire_payload_wait=true};
    struct taau_native_dma *d=make(&p);
    unsigned char request[TAAU_NATIVE_DMA_MAX_BYTES];
    for(unsigned i=0;i<bytes;++i)request[i]=(unsigned char)(i*37u+(i>>8)+0x5au);
    CHECK(taau_native_dma_echo(d,request,bytes)==-1 && errno==ETIMEDOUT);
    /* Only a rejected private echo reaches this pause. Advancing its virtual
     * clock expires the original deadline without a long mismatch poll run.
     * A comparison that wrongly accepts a bit or cancels equal differences
     * would return success before this callback and fail the assertions. */
    CHECK(p.payload_wait_pauses==1u);
    CHECK(p.doorbell[0]==1u && p.doorbell[1]==1u && p.aborts==1u);
    const unsigned reads=p.reads,writes=p.writes;
    CHECK(taau_native_dma_echo(d,request,bytes)==-1 && errno==ETIMEDOUT);
    CHECK(p.reads==reads && p.writes==writes && p.aborts==1u);
    CHECK(taau_native_dma_close(d)==-1 && errno==ETIMEDOUT);
    CHECK(!p.quiesces && !p.releases && !p.post_abort_reads);
    CHECK(p.unmaps==2u && p.closes==1u);
}
static void private_echo_regressions(void)
{
    const unsigned sizes[]={1024,3072,TAAU_NATIVE_DMA_MAX_BYTES};
    const unsigned alignments[]={0,1,4,7,8,15,16};
    for(size_t size=0;size<sizeof sizes/sizeof sizes[0];++size){
        const unsigned bytes=sizes[size];
        for(size_t a=0;a<sizeof alignments/sizeof alignments[0];++a){
            private_echo_success(bytes,alignments[a]);
            private_echo_corruption(bytes,bytes-1u,0x01u,false,alignments[a]);
            private_echo_corruption(bytes,7u,0x80u,true,alignments[a]);
        }
        for(unsigned word=0;word<bytes;word+=8u){
            for(unsigned lane=0;lane<8u;++lane){
                for(unsigned bit=0;bit<8u;++bit)
                    private_echo_corruption(bytes,word+lane,
                        (unsigned char)(1u<<bit),false,0);
            }
        }
        /* Matching bit differences in separate words must never cancel. */
        for(unsigned lane=0;lane<8u;++lane){
            for(unsigned bit=0;bit<8u;++bit)
                private_echo_corruption(bytes,lane,(unsigned char)(1u<<bit),true,0);
        }
    }
}
static void scan_regressions(void)
{
    /* Every source byte and every destination byte for a whole1024B case.
     * Payload mismatches time out; prefix/suffix corruption is EOVERFLOW. */
    for(unsigned at=0;at<16384;++at){
        one_corruption(SOURCE_CHANGED,at,1024,0);
        if(at<1024||at>=2048)one_corruption(GUARD_CHANGED,at,1024,0);
        else one_corruption(PAYLOAD_CHANGED,at-1024,1024,0);
    }
    const unsigned alignments[]={0,1,4,7,8,15,16};
    for(unsigned n=32;n<=1024;n+=32)for(unsigned a=0;a<sizeof alignments/sizeof alignments[0];++a){
        unsigned alignment=alignments[a];
        struct peer clean={.map_offset=alignment};struct taau_native_dma *d=make(&clean);
        unsigned char request[1024],out[1024];memset(request,0x5a,sizeof request);
        memset(clean.reply,0x39,sizeof clean.reply);memset(out,0x77,sizeof out);
        CHECK(!taau_native_dma_echo(d,request,n));
        CHECK(!taau_native_dma_receive(d,out,n,accept_reply,&clean));
        for(unsigned i=0;i<n;++i)CHECK(out[i]==0x39);
        for(unsigned i=n;i<1024;++i)CHECK(out[i]==0x77);
        CHECK(!taau_native_dma_close(d));
        for(unsigned lane=0;lane<16;++lane){
            const unsigned source[]={lane,1024-16+lane,1024+lane,
                1024+n-16+lane,1024+n+lane,16384-16+lane};
            const unsigned guard[]={lane,1024-16+lane,1024+n+lane,16384-16+lane};
            for(unsigned i=0;i<sizeof source/sizeof source[0];++i)
                one_corruption(SOURCE_CHANGED,source[i],n,alignment);
            for(unsigned i=0;i<sizeof guard/sizeof guard[0];++i)
                one_corruption(GUARD_CHANGED,guard[i],n,alignment);
            one_corruption(PAYLOAD_CHANGED,lane,n,alignment);
            one_corruption(PAYLOAD_CHANGED,n-16+lane,n,alignment);
        }
    }
}
int main(void)
{
    CHECK(!unsetenv("GROAD_TANG_NATIVE_DIAGNOSTICS"));
    h2c_hot_busy_regressions();
    success(CLEAN);success(DELAYED);
    failure(STALE_IDLE,ETIMEDOUT);failure(DOORBELL_EINTR,EINTR);failure(SOURCE_CHANGED,EOVERFLOW);failure(GUARD_CHANGED,EOVERFLOW);failure(READ_ERROR,ENODEV);
    failure(LATE_COMPLETE,ETIMEDOUT);
    struct peer slow={.inject=LATE_READBACK};struct taau_native_dma *slow_dma=make(&slow);unsigned char slow_request[128]={0};
    CHECK(taau_native_dma_echo(slow_dma,slow_request,sizeof slow_request)==-1&&errno==ETIMEDOUT);
    CHECK(slow.doorbell[0]==1&&!slow.doorbell[1]&&slow.aborts==1);CHECK(taau_native_dma_close(slow_dma)==-1);
    const enum injection setup[]={WRONG_ID,NON_CHAR,UNALIGNED,DUPLICATE,KERNEL_POINTER,MAP_ERROR};
    for(size_t i=0;i<sizeof setup/sizeof setup[0];++i){struct peer p={.inject=setup[i]};CHECK(!make(&p));CHECK(!p.doorbell[0]&&!p.doorbell[1]&&!p.aborts&&p.closes==1);}
    struct peer p={0};struct taau_native_dma *d=make(&p);unsigned char out[128];memset(out,0x55,sizeof out);
    CHECK(taau_native_dma_receive(d,out,sizeof out,reject_reply,NULL)==-1&&errno==EPROTO);for(size_t i=0;i<sizeof out;++i)CHECK(out[i]==0x55);CHECK(p.aborts==1);CHECK(taau_native_dma_close(d)==-1);
    struct peer q={.inject=QUIESCE_ERROR};d=make(&q);CHECK(taau_native_dma_close(d)==-1);CHECK(q.quiesces==1&&!q.releases&&q.unmaps==2&&q.closes==1);
    CHECK(taau_native_dma_echo(NULL,NULL,0)==-1&&errno==EINVAL);
    scan_regressions();private_echo_regressions();diagnostics();
    puts("Native DMA transport model PASS; no device opened, no hardware qualification.");printf("%u checks\n",checks);return 0;
}
