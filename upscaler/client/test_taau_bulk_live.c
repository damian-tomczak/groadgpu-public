/* SPDX-License-Identifier: GPL-2.0 */
#define _DEFAULT_SOURCE
#include "taau_bulk_live_test.h"
#include "taau_bulk_mailbox.h"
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

static unsigned checks;
#define CHECK(x) do{++checks;if(!(x)){fprintf(stderr,"line %d: %s\n",__LINE__,#x);exit(1);}}while(0)
enum defect { NONE, OLD_IMAGE, BAD_CRC, WRONG_NONCE, ERROR_REPLY, BAD_EXEC,
    BAD_RELEASE, BAD_READ_DATA, NO_ECHO, REPLY_POISON, OPEN_BUSY, OPEN_ERROR };
struct model {
    enum defect defect;
    unsigned char dma[2][16384], request[8192], reply[8192], memory[32u*1024u*1024u];
    uint32_t desc[2][4], banks[6][3];
    uint64_t nonce,sequence,frame_id;
    uint32_t frame_sequence,next_bank,source_base,source_stride;
    unsigned io_opens,io_calls,selected,submits,reads,writes,executes,releases,opens,closes,quiesce,abort,wait_polls,wait_left;
    unsigned max_write,max_read,saw_8128,saw_64,echo_submissions,reply_submissions;
    bool pending_h2c,session,configured,owned,audit_pause;
    unsigned request_polls,op_pauses[8],first_pause[8];
    int64_t now;
};
static int nopen(void *v,const char *s,int f)
{++((struct model *)v)->io_opens;CHECK(!strcmp(s,"/dev/mailbox-model"));CHECK(f==(O_RDWR|O_CLOEXEC));return 7;}
static int nclose(void *v,int fd){(void)v;CHECK(fd==7);return 0;}
static int nstat(void *v,int fd,struct stat *s){(void)v;CHECK(fd==7);memset(s,0,sizeof *s);s->st_mode=S_IFCHR;return 0;}
static uint64_t wide(const unsigned char *p,unsigned i)
{return (uint64_t)taau_bulk_mb_get(p,i)|(uint64_t)taau_bulk_mb_get(p,i+1)<<32;}
static void make_reply(struct model *m)
{
    const unsigned char *q=m->request;
    CHECK(taau_bulk_mb_get(q,0)==TAAU_BULK_MAILBOX_REQUEST);CHECK(taau_bulk_mb_get(q,14)==taau_bulk_mb_crc(q));CHECK(taau_bulk_mb_get(q,15)==0);
    CHECK(taau_bulk_mb_get(q,6)==0&&taau_bulk_mb_get(q,9)==0&&taau_bulk_mb_get(q,11)==0&&taau_bulk_mb_get(q,12)==0&&taau_bulk_mb_get(q,13)==0);
    const unsigned op=taau_bulk_mb_get(q,1)&0xffffu;const unsigned n=taau_bulk_mb_get(q,7);CHECK(n<=8128);
    for(unsigned i=64+n;i<8192;++i)CHECK(q[i]==0);
    const uint64_t nonce=wide(q,2),seq=wide(q,4);
    if(op==TAAU_BULK_MB_OPEN){CHECK(!m->session&&nonce&&seq==1);m->session=true;m->nonce=nonce;m->sequence=0;m->next_bank=1;++m->opens;}
    CHECK(m->session&&nonce==m->nonce&&seq==m->sequence+1);m->sequence=seq;
    memcpy(m->reply,q,64);memset(m->reply+64,0,8128);taau_bulk_mb_put(m->reply,0,TAAU_BULK_MAILBOX_REPLY);taau_bulk_mb_put(m->reply,6,TAAU_BULK_MB_DONE);taau_bulk_mb_put(m->reply,7,0);taau_bulk_mb_put(m->reply,10,0);
    const unsigned char *data=q+64;unsigned char *result=m->reply+64;
    const uint32_t address=taau_bulk_mb_get(q,8);
    if(op==TAAU_BULK_MB_CONFIG){
        CHECK(n==80&&!m->configured);CHECK(taau_bulk_mb_get(data,0)==1&&!taau_bulk_mb_get(data,1));
        for(unsigned i=0;i<6;++i)for(unsigned j=0;j<3;++j)m->banks[i][j]=taau_bulk_mb_get(data,2+i*3+j);
        m->configured=true;
    }else if(op==TAAU_BULK_MB_WRITE){
        CHECK(m->configured&&n&&!(n&31)&&n<=8128);CHECK(address+n<=sizeof m->memory);CHECK(!taau_bulk_mb_get(q,10));
        CHECK(n<=8128u);
        memcpy(m->memory+address,data,n);taau_bulk_mb_put(m->reply,10,n);++m->writes;if(n>m->max_write)m->max_write=n;
        m->saw_8128+=n==8128;m->saw_64+=n==64;
    }else if(op==TAAU_BULK_MB_READ){
        const unsigned count=taau_bulk_mb_get(q,10);CHECK(!n&&count&&!(count&31)&&count<=8128);CHECK(address+count<=sizeof m->memory);
        CHECK(count<=8128u);
        memcpy(result,m->memory+address,count);taau_bulk_mb_put(m->reply,7,count);++m->reads;if(count>m->max_read)m->max_read=count;
        if(m->defect==BAD_READ_DATA&&m->owned)result[0]^=1;
    }else if(op==TAAU_BULK_MB_EXEC){
        CHECK(n==112&&m->configured&&!m->owned);for(unsigned i=84;i<112;++i)CHECK(data[i]==0);
        CHECK(taau_bulk_mb_get(data,0)==TAAU_FRAME_FLAG_RESET);m->frame_id=wide(data,1);
        CHECK(wide(data,3)==UINT64_MAX);const unsigned w=taau_bulk_mb_get(data,7),h=taau_bulk_mb_get(data,8);
        m->source_base=taau_bulk_mb_get(data,15);m->source_stride=taau_bulk_mb_get(data,16);
        const uint32_t *bank=m->banks[4+m->next_bank];CHECK(bank[0]+bank[2]<=sizeof m->memory);
        /* A transport peer fixture, deliberately not a software upscaler. */
        for(unsigned y=0;y<h;++y)for(unsigned x=0;x<w;++x){
            uint32_t value=UINT32_C(0x001247ac)+x*13u+y*103u+(uint32_t)m->frame_id;
            unsigned char *p=m->memory+bank[0]+y*bank[1]+x*4u;taau_bulk_mb_put(p,0,value);
        }
        taau_bulk_mb_put(m->reply,7,24);taau_bulk_mb_put(result,0,++m->frame_sequence);
        taau_bulk_mb_put(result,1,bank[0]);taau_bulk_mb_put(result,2,bank[1]);taau_bulk_mb_put(result,3,bank[2]);
        taau_bulk_mb_put(result,4,w*h);taau_bulk_mb_put(result,5,m->next_bank);++m->executes;m->owned=true;
        if(m->defect==BAD_EXEC)taau_bulk_mb_put(result,3,bank[2]+32u);
    }else if(op==TAAU_BULK_MB_RELEASE){
        CHECK(n==16&&m->owned);CHECK(taau_bulk_mb_get(data,0)==1&&taau_bulk_mb_get(data,1)==m->frame_sequence&&wide(data,2)==m->frame_id);
        ++m->releases;m->owned=false;m->next_bank^=1u;
        if(m->defect==BAD_RELEASE)taau_bulk_mb_put(m->reply,10,1);
    }else if(op==TAAU_BULK_MB_CLOSE){CHECK(!n&&!m->owned);++m->closes;m->session=m->configured=false;}
    else CHECK(op==TAAU_BULK_MB_OPEN);
    if(m->defect==ERROR_REPLY&&op==TAAU_BULK_MB_EXEC)taau_bulk_mb_put(m->reply,6,TAAU_BULK_MB_ERROR);
    if(m->defect==OPEN_BUSY&&op==TAAU_BULK_MB_OPEN)taau_bulk_mb_put(m->reply,6,TAAU_BULK_MB_BUSY);
    if(m->defect==OPEN_ERROR&&op==TAAU_BULK_MB_OPEN){
        taau_bulk_mb_put(m->reply,6,TAAU_BULK_MB_ERROR);taau_bulk_mb_put(m->reply,10,5);
    }
    if(m->defect==WRONG_NONCE)taau_bulk_mb_put(m->reply,2,taau_bulk_mb_get(m->reply,2)^1u);
    taau_bulk_mb_seal(m->reply);
    if(m->defect==BAD_CRC)m->reply[500]^=1;
    m->wait_left=m->wait_polls;m->request_polls=0;
}
static int nioctl(void *v,int fd,unsigned long op,void *a)
{
    if (op == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS ||
        op == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)a)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if(op==GOWIN_NATIVE_DMA_CAPS){errno=ENOTTY;return -1;}
    struct model *m=v;struct gowin_iotcl_param *p=a;++m->io_calls;CHECK(fd==7);
    if(op==GOWIN_QUIESCE){++m->quiesce;return 0;}if(op==GOWIN_ABORT){++m->abort;errno=EIO;return -1;}CHECK(p!=NULL);
    if(op==GOWIN_CONFIG_READ_DWORD){p->cfg_dword=p->cfg_where==0?0x110022c2u:p->cfg_where==0x80?0x10u:0;return 0;}
    if(op==GOWIN_REQUEST_DMA_MEM){CHECK(p->dma_idx==0||p->dma_idx==1);p->dma_handle=UINT64_C(0x100000000)+(uint64_t)(unsigned)p->dma_idx*16384u;p->dma_addr=NULL;return 0;}
    if(op==GOWIN_SWITCH_BAR_OR_MEM){m->selected=(unsigned)p->index;return 0;}if(op==GOWIN_RELEASE_DMA_MEM)return 0;
    if(op==GOWIN_BAR_READ_DWORD){p->bar_dword=p->bar_offset==0?3u:0xc0000000u;return 0;}
    CHECK(op==GOWIN_BAR_WRITE_DWORD);
    if(p->bar_offset<0x100)return 0;
    const unsigned ch=p->bar_offset>=0x200,idx=(p->bar_offset-(ch?0x200u:0x100u))/4u;CHECK(idx<4);m->desc[ch][idx]=p->bar_dword;
    if(idx==3){
        CHECK(m->desc[ch][0]==1024u+ch*16384u&&m->desc[ch][1]==1&&m->desc[ch][2]==2048);
        if(ch&&!m->pending_h2c)++m->request_polls;
        if(!ch){m->pending_h2c=true;++m->submits;}
        else if(m->pending_h2c){
            ++m->echo_submissions;
            if(m->defect==NO_ECHO)return 0;
            memcpy(m->request,m->dma[0]+1024,8192);for(unsigned i=0;i<8192;++i)m->dma[1][1024+i]=(unsigned char)(m->request[i]^0xffu);
            m->pending_h2c=false;if(m->defect!=OLD_IMAGE)make_reply(m);
        }else if(m->defect==REPLY_POISON){
            ++m->reply_submissions; /* Existing destination poison is immutable. */
        }else if(m->defect==OLD_IMAGE||m->wait_left){
            ++m->reply_submissions;
            for(unsigned i=0;i<8192;++i)m->dma[1][1024+i]=(unsigned char)(m->request[i]^0xffu);
            if(m->wait_left)--m->wait_left;
        }else {++m->reply_submissions;memcpy(m->dma[1]+1024,m->reply,8192);}
    }
    return 0;
}
static void *nmap(void *v,size_t n,int fd){struct model *m=v;CHECK(n==16384&&fd==7);return m->dma[m->selected];}
static int nunmap(void *v,void *p,size_t n){(void)v;(void)p;CHECK(n==16384);return 0;}
static int64_t nnow(void *v){return ((struct model *)v)->now;}
static int npause(void *v)
{
    struct model *m=v;
    if(m->audit_pause){
        const unsigned op=taau_bulk_mb_get(m->request,1)&0xffffu;
        CHECK(op>0&&op<8);
        CHECK(m->request_polls>=(op==TAAU_BULK_MB_EXEC?1u:9u));
        if(!m->op_pauses[op])m->first_pause[op]=m->request_polls;
        ++m->op_pauses[op];
    }
    m->now+=1000000;return 0;
}
static int create(struct model *m,struct taau_live **out,uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh)
{
    const struct taau_native_dma_io io={m,nopen,nclose,nstat,nioctl,nmap,nunmap,nnow,npause};
    /* io and its clock callback context must outlive the client. */
    static struct taau_native_dma_io retained;retained=io;
    return taau_bulk_live_create_with_io(out,"/dev/mailbox-model",iw,ih,ow,oh,&retained,UINT64_C(0x12345678abcdef01));
}
/* Independent bulk cost. No per-row or4KiB fragmentation in opt-in v2. */
static unsigned packet_cost(uint32_t address,uint32_t bytes,bool preferred)
{(void)address;(void)preferred;return (bytes+8127u)/8128u;}
static void success(uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh)
{
    struct model *m=calloc(1,sizeof *m);CHECK(m!=NULL);m->wait_polls=2;
    struct taau_live *c=NULL;CHECK(!create(m,&c,iw,ih,ow,oh));
    const size_t ss=(size_t)iw*4u+12u,ds=(size_t)ow*4u+20u;
    unsigned char *src=malloc(ss*ih),*dst=malloc(ds*oh);CHECK(src&&dst);memset(src,0x72,ss*ih);
    for(uint64_t id=UINT64_C(0x100000001);id<UINT64_C(0x100000004);++id){
        const unsigned writes=m->writes,reads=m->reads,bank=m->next_bank;
        memset(dst,0x96,ds*oh);CHECK(!taau_live_process(c,src,ss,dst,ds,id));
        unsigned want_writes=packet_cost(m->source_base,m->source_stride*ih,true);
        for(uint32_t y=0;y<ih;++y)for(uint32_t x=0;x<m->source_stride;++x)
            CHECK(m->memory[m->source_base+y*m->source_stride+x]==(x<iw*4u?0x72:0));
        const uint32_t *output=m->banks[4u+bank];
        unsigned guard_reads=0;
        for(unsigned i=0;i<7;++i){
            const uint32_t base=i<6?m->banks[i][0]:m->source_base;
            const uint32_t capacity=i<6?m->banks[i][2]:m->source_stride*ih;
            guard_reads+=packet_cost(base-64u,64u,true)+packet_cost(base+capacity,64u,true);
        }
        const unsigned want_reads=packet_cost(output[0],output[2],true)+guard_reads;
        CHECK(m->writes-writes==want_writes);CHECK(m->reads-reads==want_reads);
        for(size_t i=0;i<ss*ih;++i)CHECK(src[i]==0x72);
        for(uint32_t y=0;y<oh;++y){
            for(uint32_t x=0;x<ow;++x)CHECK(taau_bulk_mb_get(dst+(size_t)y*ds+x*4u,0)==UINT32_C(0x001247ac)+x*13u+y*103u+(uint32_t)id);
            for(size_t i=(size_t)ow*4u;i<ds;++i)CHECK(dst[(size_t)y*ds+i]==0x96);
        }
        CHECK(!m->owned);
    }
    CHECK(m->executes==3&&m->releases==3&&m->opens==1&&!m->abort);
    if(iw>=640u&&ih>=7u)CHECK(m->max_write==8128&&m->max_read==8128&&m->saw_8128);
    taau_live_destroy(c);CHECK(m->closes==1&&m->quiesce==1&&!m->abort);
    /* Idle-only new OPEN, fresh session, config and frame sequence. */
    m->sequence=0;m->frame_sequence=0;CHECK(!create(m,&c,iw,ih,ow,oh));taau_live_destroy(c);CHECK(m->opens==2&&m->closes==2);
    free(src);free(dst);free(m);
}
/* Exercise the real command loop, not a mirrored policy helper. The native
 * DMA fixture completes every submitted descriptor immediately, so pauses
 * here can only follow the deliberately injected valid echo-WAIT packets. */
static void bounded_poll_policy(unsigned waits)
{
    struct model *m=calloc(1,sizeof *m);CHECK(m);
    m->wait_polls=waits;m->audit_pause=true;
    struct taau_live *c=NULL;CHECK(!create(m,&c,IW,IH,OW,OH));
    unsigned char src[IW*IH*4]={0},dst[OW*OH*4];
    CHECK(!taau_live_process(c,src,IW*4u,dst,OW*4u,1));taau_live_destroy(c);
    CHECK(m->submits==m->echo_submissions);
    CHECK(m->reply_submissions==m->submits*(waits+1u));
    CHECK(!m->abort&&m->quiesce==1&&m->executes==1&&m->closes==1);
    for(unsigned op=1;op<=7;++op){
        const unsigned first=waits>(op==TAAU_BULK_MB_EXEC?0u:8u)?
            (op==TAAU_BULK_MB_EXEC?1u:9u):0u;
        CHECK(m->first_pause[op]==first);
        CHECK((m->op_pauses[op]!=0)==(first!=0));
    }
    CHECK(m->op_pauses[TAAU_BULK_MB_EXEC]==waits);
    free(m);
}
static void invalid_private_limits(void)
{
    const struct taau_live_io io={NULL,nopen,nclose,nstat,nioctl};
    const uint32_t bad[]={0,31,33,8224,UINT32_MAX};
    for(size_t i=0;i<sizeof bad/sizeof bad[0];++i){
        struct taau_live *c=(struct taau_live *)(uintptr_t)1;
        CHECK(taau_live_create_with_io_limit(&c,"/dev/mailbox-model",IW,IH,OW,OH,&io,bad[i])==-1);
        CHECK(!c&&errno==EINVAL);
    }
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
    unsigned char request[8192]={0},reply[8192];
    taau_bulk_mb_put(request,0,TAAU_BULK_MAILBOX_REQUEST);taau_bulk_mb_put(request,1,0x20001);
    taau_bulk_mb_put(request,2,0xabcdef01);taau_bulk_mb_put(request,3,0x12345678);taau_bulk_mb_put(request,4,1);
    /* Independently calculated using Python zlib.crc32 over this whole packet. */
    CHECK(taau_bulk_mb_crc(request)==UINT32_C(0xb4e653df));
    memcpy(reply,request,sizeof reply);taau_bulk_mb_put(reply,0,TAAU_BULK_MAILBOX_REPLY);taau_bulk_mb_put(reply,6,TAAU_BULK_MB_DONE);taau_bulk_mb_seal(reply);
    CHECK(taau_bulk_mb_valid_reply(reply,sizeof reply));CHECK(!taau_bulk_mb_valid_reply(reply,sizeof reply-1));
    for(unsigned i=0;i<8192;++i){reply[i]^=1;CHECK(!taau_bulk_mb_valid_reply(reply,sizeof reply));reply[i]^=1;}
    reply[1000]=1;taau_bulk_mb_seal(reply);CHECK(!taau_bulk_mb_valid_reply(reply,sizeof reply));reply[1000]=0;
    taau_bulk_mb_put(reply,15,1);taau_bulk_mb_seal(reply);CHECK(!taau_bulk_mb_valid_reply(reply,sizeof reply));
    taau_bulk_mb_put(reply,15,0);taau_bulk_mb_put(reply,1,0x10001);taau_bulk_mb_seal(reply);CHECK(!taau_bulk_mb_valid_reply(reply,sizeof reply));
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
    CHECK(strstr(log,"\"tx_snapshot_bytes\":8192"));
    CHECK(strstr(log,"\"rx_snapshot_bytes\":8192"));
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
    const uint32_t bad[][4]={{0,5,0,10},{7,0,14,0},{7,5,17,13},
        {640,360,1600,900},{640,360,1920,1080},{320,180,640,360},
        {1280,720,1280,720},{640,359,1280,720},{640,360,1280,721},
        {2049,1,4098,2},{1,4097,2,8194},{2048,2048,4096,4096}};
    struct model *m=calloc(1,sizeof *m);CHECK(m);
    for(size_t i=0;i<sizeof bad/sizeof bad[0];++i){
        struct taau_live *out=(struct taau_live *)(uintptr_t)1;
        CHECK(create(m,&out,bad[i][0],bad[i][1],bad[i][2],bad[i][3])==-1);
        CHECK(out==NULL&&errno==EINVAL&&m->io_opens==0&&m->io_calls==0);
    }
    free(m);
}
int main(void)
{
    CHECK(!unsetenv("GROAD_TANG_NATIVE_DIAGNOSTICS"));
    CHECK(!unsetenv("GROAD_TANG_PROFILE"));CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));
    {
        struct model *m=calloc(1,sizeof *m);CHECK(m);struct taau_live *c=NULL;
        CHECK(!setenv("GROAD_TANG_HW_PROFILE","1",1));
        CHECK(create(m,&c,IW,IH,OW,OH)==-1&&errno==ENOTSUP);
        CHECK(!c&&!m->io_opens&&!m->io_calls);
        CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));free(m);
    }
    codec();invalid_private_limits();unsupported_geometry();
    const unsigned waits[]={0,1,8,9,10,16};
    for(size_t i=0;i<sizeof waits/sizeof waits[0];++i)bounded_poll_policy(waits[i]);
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
    /* A valid CRC does not claim arithmetic parity: that requires a real
     * whole-frame hardware comparison, beyond this transport peer. */
    puts("Bulk v2 mailbox peer PASS; no CPU upscaler or hardware execution.");printf("%u checks\n",checks);return 0;
}
