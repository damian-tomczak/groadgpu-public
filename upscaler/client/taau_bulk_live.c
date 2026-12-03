/* SPDX-License-Identifier: GPL-2.0 */
#define _POSIX_C_SOURCE 200809L
#include "taau_bulk_live_test.h"
#include "taau_bulk_mailbox.h"
#include "taau_live_test.h"
#include "../driver/taau_frame_validate.h"
#include "../include/taau_transport.h"
#include "../include/taau_geometry.h"
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include <time.h>

#define MEMORY_BYTES UINT32_C(0x40000000)
#define PACKET_TIMEOUT_MS 2000u
#define COMMAND_TIMEOUT_NS INT64_C(30000000000)
#define MAX_POLLS 30000u
struct native_client {
    struct taau_native_dma *dma;
    const struct taau_native_dma_io *test_io;
    unsigned refs;
    bool opened, session, configured, owned, fault, have_frame;
    uint64_t nonce, sequence, last_frame, owned_frame;
    uint32_t xfer_sequence, frame_sequence, next_bank;
    struct taau_frame_config config;
};
static int64_t now(struct native_client *c)
{
    if(c->test_io)return c->test_io->now_ns(c->test_io->opaque);
    struct timespec t;
    if(clock_gettime(CLOCK_MONOTONIC,&t))return -1;
    return (int64_t)t.tv_sec*INT64_C(1000000000)+t.tv_nsec;
}
static int pause_poll(struct native_client *c, unsigned op, unsigned poll)
{
    /* Only completed, fully checked C2H polls reach here. Avoid a scheduler
     * delay after the first eight WAIT results; never resend H2C. EXEC keeps
     * its original1ms backoff and both monotonic deadlines stay unchanged. */
    if(op!=TAAU_BULK_MB_EXEC&&poll<8u)return 0;
    if(c->test_io)return c->test_io->pause(c->test_io->opaque);
    struct timespec t={0,op==TAAU_BULK_MB_EXEC?1000000:100000};return nanosleep(&t,NULL);
}
static int failure(struct native_client *c,int error)
{
    c->fault=true;
    return taau_native_dma_abort(c->dma,error?error:EIO);
}
static void unref(struct native_client *c) { if(!--c->refs)free(c); }
static bool echo_wait(const unsigned char *request,const unsigned char *bytes,size_t n)
{
    if(n!=TAAU_BULK_MAILBOX_BYTES)return false;
    for(size_t i=0;i<n;++i)if(bytes[i]!=(unsigned char)(request[i]^0xffu))return false;
    return true;
}
static int complete_packet(void *p,const unsigned char *bytes,size_t n)
{ return taau_bulk_mb_valid_reply(bytes,n)||echo_wait(p,bytes,n); }
static bool same_command(struct native_client *c,const unsigned char *p,unsigned opcode)
{
    return taau_bulk_mb_get(p,1)==(TAAU_BULK_MAILBOX_VERSION<<16|opcode) &&
        taau_bulk_mb_get(p,2)==(uint32_t)c->nonce && taau_bulk_mb_get(p,3)==(uint32_t)(c->nonce>>32) &&
        taau_bulk_mb_get(p,4)==(uint32_t)c->sequence && taau_bulk_mb_get(p,5)==(uint32_t)(c->sequence>>32);
}
static int command(struct native_client *c,unsigned op,uint32_t offset,
                   uint32_t arg0,const void *payload,uint32_t count,
                   unsigned char *response)
{
    if(c->fault){errno=EIO;return -1;}
    if(c->sequence==UINT64_MAX || count>TAAU_BULK_MAILBOX_PAYLOAD || (count&&!payload))
        return failure(c,EOVERFLOW);
    unsigned char request[TAAU_BULK_MAILBOX_BYTES]={0};
    ++c->sequence;
    taau_bulk_mb_put(request,0,TAAU_BULK_MAILBOX_REQUEST);
    taau_bulk_mb_put(request,1,TAAU_BULK_MAILBOX_VERSION<<16|op);
    taau_bulk_mb_put(request,2,(uint32_t)c->nonce);taau_bulk_mb_put(request,3,(uint32_t)(c->nonce>>32));
    taau_bulk_mb_put(request,4,(uint32_t)c->sequence);taau_bulk_mb_put(request,5,(uint32_t)(c->sequence>>32));
    taau_bulk_mb_put(request,7,count);taau_bulk_mb_put(request,8,offset);taau_bulk_mb_put(request,10,arg0);
    if(count)memcpy(request+TAAU_BULK_MAILBOX_HEADER,payload,count);
    taau_bulk_mb_seal(request);
    taau_native_dma_diagnostic_command(c->dma, op, c->nonce, c->sequence);
    const int64_t start=now(c);
    const int64_t budget=op==TAAU_BULK_MB_EXEC?COMMAND_TIMEOUT_NS:INT64_C(2000000000);
    if(start<0||start>INT64_MAX-budget)return failure(c,EIO);
    if(taau_native_dma_echo(c->dma,request,sizeof request)){c->fault=true;return -1;}
    for(unsigned poll=0;poll<MAX_POLLS;++poll){
        const int64_t before=now(c);
        if(before<start)return failure(c,EIO);
        if(before>=start+budget)return failure(c,ETIMEDOUT);
        /* The exact current-request complement is an explicit WAIT packet;
         * it is never a mailbox completion. A coherent BUSY/previous-sequence
         * packet likewise completes THIS C2H without accepting the command.
         * Explicitly issue another poll; never wait for an immutable DMA
         * buffer to turn into a different reply, and never resend H2C. */
        if(taau_native_dma_receive(c->dma,response,TAAU_BULK_MAILBOX_BYTES,complete_packet,request)){
            c->fault=true;return -1;
        }
        /* Label the already-returned CPU packet before any command deadline
         * failure. This observes existing bytes and changes no admission. */
        const bool waited=echo_wait(request,response,TAAU_BULK_MAILBOX_BYTES);
        const bool matching=same_command(c,response,op);
        const uint32_t observed_status=taau_bulk_mb_get(response,6);
        taau_native_dma_diagnostic_reply(c->dma,waited?TAAU_NATIVE_REPLY_ECHO_WAIT:
            !matching?TAAU_NATIVE_REPLY_UNMATCHED:
            observed_status==TAAU_BULK_MB_BUSY?TAAU_NATIVE_REPLY_BUSY:
            observed_status==TAAU_BULK_MB_DONE?TAAU_NATIVE_REPLY_DONE:
            observed_status==TAAU_BULK_MB_ERROR?TAAU_NATIVE_REPLY_ERROR:TAAU_NATIVE_REPLY_UNKNOWN);
        const int64_t after=now(c);
        if(after<start)return failure(c,EIO);
        if(after>=start+budget)return failure(c,ETIMEDOUT);
        if(!echo_wait(request,response,TAAU_BULK_MAILBOX_BYTES)&&same_command(c,response,op)){
            const uint32_t status=taau_bulk_mb_get(response,6);
            if(taau_bulk_mb_get(response,8)!=offset||taau_bulk_mb_get(response,9)||
               taau_bulk_mb_get(response,11)||taau_bulk_mb_get(response,12)||taau_bulk_mb_get(response,13))
                return failure(c,EPROTO);
            if(status==TAAU_BULK_MB_DONE)return 0;
            if(status==TAAU_BULK_MB_ERROR)return failure(c,EIO);
            if(status!=TAAU_BULK_MB_BUSY||taau_bulk_mb_get(response,7))return failure(c,EPROTO);
        }
        if(pause_poll(c,op,poll))return failure(c,errno);
    }
    return failure(c,ETIMEDOUT);
}
static int empty_reply(struct native_client *c,const unsigned char *p,uint32_t arg0)
{
    if(taau_bulk_mb_get(p,7)||taau_bulk_mb_get(p,10)!=arg0)return failure(c,EPROTO);
    return 0;
}
static int client_open(void *v,const char *path,int flags)
{
    struct native_client *c=v;
    if(flags!=(O_RDWR|O_CLOEXEC)||c->opened){errno=EINVAL;return -1;}
    int rc=c->test_io?taau_native_dma_open_with_io(&c->dma,path,PACKET_TIMEOUT_MS,c->test_io):
                        taau_native_dma_open(&c->dma,path,PACKET_TIMEOUT_MS);
    if(rc)return -1;
    unsigned char reply[TAAU_BULK_MAILBOX_BYTES];
    if(command(c,TAAU_BULK_MB_OPEN,0,0,NULL,0,reply)||empty_reply(c,reply,0)){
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
        unsigned char reply[TAAU_BULK_MAILBOX_BYTES];
        if(c->owned||command(c,TAAU_BULK_MB_CLOSE,0,0,NULL,0,reply)||empty_reply(c,reply,0)){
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
    struct native_client *c=v;unsigned char reply[TAAU_BULK_MAILBOX_BYTES],payload[112]={0};
    if(fd!=1||!c->opened||!argument){errno=EBADF;return -1;}
    if(c->fault){errno=EIO;return -1;}
    if(opcode==TAAU_FRAME_CONFIG){
        const struct taau_frame_config *p=argument;
        if(c->configured||!taau_frame_config_valid(p,MEMORY_BYTES)){errno=EINVAL;return -1;}
        taau_bulk_mb_put(payload,0,p->abi_version);
        for(unsigned i=0;i<6;++i){taau_bulk_mb_put(payload,2+i*3,p->banks[i].base);taau_bulk_mb_put(payload,3+i*3,p->banks[i].stride);taau_bulk_mb_put(payload,4+i*3,p->banks[i].capacity);}
        if(command(c,TAAU_BULK_MB_CONFIG,0,0,payload,80,reply)||empty_reply(c,reply,0))return -1;
        c->config=*p;c->configured=true;return 0;
    }
    if(!c->configured){errno=EINVAL;return -1;}
    if(opcode==TAAU_TRANSPORT_XFER){
        struct taau_transport_xfer *p=argument;
        if(p->abi_version!=TAAU_TRANSPORT_ABI_VERSION||p->direction>1||p->sequence||p->tag||p->reserved||
           !p->user_ptr||p->bytes<32||p->bytes>8192u||(p->bytes&31u)||(p->ddr_offset&31u)||
           p->ddr_offset>=MEMORY_BYTES||p->bytes>MEMORY_BYTES-p->ddr_offset||c->xfer_sequence==UINT32_MAX||
           (p->direction==TAAU_TRANSPORT_H2C&&!taau_frame_write_allowed(&c->config,c->owned,c->next_bank,p->ddr_offset,p->bytes,MEMORY_BYTES))){errno=EINVAL;return -1;}
        unsigned char downloaded[8192u];
        unsigned char *user=(unsigned char *)(uintptr_t)p->user_ptr;
        for(uint32_t pos=0;pos<p->bytes;){
            const uint32_t n=p->bytes-pos>TAAU_BULK_MAILBOX_PAYLOAD?TAAU_BULK_MAILBOX_PAYLOAD:p->bytes-pos;
            const bool write=p->direction==TAAU_TRANSPORT_H2C;
            if(command(c,write?TAAU_BULK_MB_WRITE:TAAU_BULK_MB_READ,p->ddr_offset+pos,write?0:n,
                write?user+pos:NULL,write?n:0,reply))return -1;
            if(write){if(empty_reply(c,reply,n))return -1;}
            else {
                if(taau_bulk_mb_get(reply,7)!=n||taau_bulk_mb_get(reply,10))return failure(c,EPROTO);
                memcpy(downloaded+pos,reply+TAAU_BULK_MAILBOX_HEADER,n);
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
        for(unsigned i=0;i<21;++i)taau_bulk_mb_put(payload,i,words[i]);
        if(command(c,TAAU_BULK_MB_EXEC,0,0,payload,112,reply))return -1;
        const struct taau_frame_bank *bank=&c->config.banks[4+c->next_bank];
        const unsigned char *r=reply+TAAU_BULK_MAILBOX_HEADER;
        if(taau_bulk_mb_get(reply,7)!=24||taau_bulk_mb_get(reply,10)||
           taau_bulk_mb_get(r,0)!=c->frame_sequence+1u||taau_bulk_mb_get(r,1)!=bank->base||
           taau_bulk_mb_get(r,2)!=bank->stride||taau_bulk_mb_get(r,3)!=bank->capacity||
           taau_bulk_mb_get(r,4)!=p->frame.output_width*p->frame.output_height||taau_bulk_mb_get(r,5)!=c->next_bank)
            return failure(c,EPROTO);
        p->sequence=++c->frame_sequence;p->output_base=bank->base;p->output_stride=bank->stride;
        p->output_bytes=bank->capacity;p->pixels=taau_bulk_mb_get(r,4);p->bank_flags=c->next_bank;
        c->owned=true;c->owned_frame=p->frame.frame_id;return 0;
    }
    if(opcode==TAAU_FRAME_RELEASE){
        const struct taau_frame_release *p=argument;
        if(!c->owned||p->abi_version!=TAAU_FRAME_TRANSPORT_VERSION||p->sequence!=c->frame_sequence||p->frame_id!=c->owned_frame){errno=EINVAL;return -1;}
        taau_bulk_mb_put(payload,0,p->abi_version);taau_bulk_mb_put(payload,1,p->sequence);
        taau_bulk_mb_put(payload,2,(uint32_t)p->frame_id);taau_bulk_mb_put(payload,3,(uint32_t)(p->frame_id>>32));
        if(command(c,TAAU_BULK_MB_RELEASE,0,0,payload,16,reply)||empty_reply(c,reply,0))return -1;
        c->owned=false;c->last_frame=c->owned_frame;c->have_frame=true;c->next_bank^=1u;return 0;
    }
    errno=ENOTTY;return -1;
}
int taau_bulk_live_create_with_io(struct taau_live **out,const char *path,
    uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh,const struct taau_native_dma_io *io,uint64_t nonce)
{
    if(out)*out=NULL;
    if(!out||!nonce||!taau_geometry_supported(iw,ih,ow,oh)){errno=EINVAL;return -1;}
    struct native_client *c=calloc(1,sizeof *c);if(!c)return -1;
    c->refs=1;c->nonce=nonce;c->test_io=io;c->next_bank=1;
    const struct taau_live_io backend={c,client_open,client_close,client_stat,client_ioctl};
    const int rc=taau_live_create_with_io_limit(out,path,iw,ih,ow,oh,&backend,
                                              TAAU_BULK_MAILBOX_PAYLOAD);
    const int saved=errno;unref(c);errno=saved;return rc;
}
int taau_bulk_live_create(struct taau_live **out,const char *path,uint32_t iw,uint32_t ih,uint32_t ow,uint32_t oh)
{
    uint64_t nonce;
    if(out)*out=NULL;
    if(!out||!taau_geometry_supported(iw,ih,ow,oh)){errno=EINVAL;return -1;}
    const ssize_t n=getrandom(&nonce,sizeof nonce,0);
    if(n!=(ssize_t)sizeof nonce||!nonce){if(n>=0)errno=EIO;return -1;}
    return taau_bulk_live_create_with_io(out,path,iw,ih,ow,oh,NULL,nonce);
}
