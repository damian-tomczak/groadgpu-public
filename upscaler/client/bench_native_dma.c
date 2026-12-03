/* Public-API CPU-only peer benchmark. No system/device callbacks are used. */
#define _POSIX_C_SOURCE 200809L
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
#include <time.h>
struct peer {
    _Alignas(64) unsigned char data[2][16448];
    unsigned char reply[1024];
    uint32_t descriptor[2][4];
    unsigned alignment,selected,reads,writes,aborts,quiesces,releases,pauses;
    bool h2c;
    int64_t now;
    uint64_t trace;
};
static void need(bool ok){if(!ok){fprintf(stderr,"CPU peer failed errno%d\n",errno);exit(1);}}
static void event(struct peer *p,uint64_t op,uint64_t a,uint64_t b)
{p->trace=(p->trace^op)*UINT64_C(1099511628211);p->trace=(p->trace^a)*UINT64_C(1099511628211);p->trace=(p->trace^b)*UINT64_C(1099511628211);}
static unsigned char *mapping(struct peer *p,unsigned i){return p->data[i]+p->alignment;}
static int model_open(void *v,const char *s,int flags)
{struct peer*p=v;need(!strcmp(s,"/dev/CPU-MODEL-ONLY")&&flags==(O_RDWR|O_CLOEXEC));event(p,1,0,0);return 71;}
static int model_close(void*v,int fd){struct peer*p=v;need(fd==71);event(p,2,0,0);return 0;}
static int model_stat(void*v,int fd,struct stat*s)
{struct peer*p=v;need(fd==71);memset(s,0,sizeof*s);s->st_mode=S_IFCHR;event(p,3,0,0);return 0;}
static int model_ioctl(void*v,int fd,unsigned long op,void*arg)
{
    struct peer*p=v;struct gowin_iotcl_param*b=arg;need(fd==71);
    if (op == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) need(((const unsigned char *)arg)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if(op==GOWIN_NATIVE_DMA_CAPS){errno=ENOTTY;return -1;}
    if(op==GOWIN_QUIESCE){++p->quiesces;event(p,op,0,0);return 0;}
    if(op==GOWIN_ABORT){++p->aborts;event(p,op,0,0);return 0;}
    need(b!=NULL);
    if(op==GOWIN_CONFIG_READ_DWORD){
        event(p,op,b->cfg_where,0);
        b->cfg_dword=b->cfg_where==0?0x110022c2u:b->cfg_where==0x80?0x10u:0x2900u;return 0;
    }
    if(op==GOWIN_REQUEST_DMA_MEM){
        need(b->dma_idx>=0&&b->dma_idx<2&&b->dma_size==16384);
        event(p,op,(unsigned)b->dma_idx,b->dma_size);
        b->dma_handle=UINT64_C(0x100000000)+(uint64_t)(unsigned)b->dma_idx*16384u;b->dma_addr=NULL;return 0;
    }
    if(op==GOWIN_SWITCH_BAR_OR_MEM){p->selected=(unsigned)b->index;need(p->selected<2);event(p,op,p->selected,0);return 0;}
    if(op==GOWIN_RELEASE_DMA_MEM){++p->releases;event(p,op,(unsigned)b->dma_idx,0);return 0;}
    need(op==GOWIN_BAR_READ_DWORD||op==GOWIN_BAR_WRITE_DWORD);
    event(p,op,b->bar_offset,op==GOWIN_BAR_WRITE_DWORD?b->bar_dword:0);
    if(op==GOWIN_BAR_READ_DWORD){++p->reads;b->bar_dword=b->bar_offset==0?3u:0xc0000000u;return 0;}
    ++p->writes;if(b->bar_offset<0x100)return 0;
    unsigned ch=b->bar_offset>=0x200,index=(b->bar_offset-(ch?0x200u:0x100u))/4u;
    need(index<4);p->descriptor[ch][index]=b->bar_dword;
    if(index==3){
        if(!ch)p->h2c=true;
        else{
            size_t bytes=(size_t)p->descriptor[ch][2]*4u;need(bytes&&bytes<=1024);
            if(p->h2c)for(size_t i=0;i<bytes;++i)mapping(p,1)[1024+i]=(unsigned char)(mapping(p,0)[1024+i]^0xffu);
            else memcpy(mapping(p,1)+1024,p->reply,bytes);
            p->h2c=false;
        }
    }
    return 0;
}
static void *model_map(void*v,size_t n,int fd)
{struct peer*p=v;need(n==16384&&fd==71);event(p,4,p->selected,n);return mapping(p,p->selected);}
static int model_unmap(void*v,void*s,size_t n)
{struct peer*p=v;need(n==16384&&(s==mapping(p,0)||s==mapping(p,1)));event(p,5,s==mapping(p,1),n);return 0;}
static int64_t model_now(void*v){return((struct peer*)v)->now;}
static int model_pause(void*v){struct peer*p=v;++p->pauses;p->now+=1000000;return 0;}
static int accept(void*v,const unsigned char*bytes,size_t n)
{return memcmp(bytes,((struct peer*)v)->reply,n)?0:1;}
static uint64_t ns(void){struct timespec t;need(!clock_gettime(CLOCK_MONOTONIC_RAW,&t));return(uint64_t)t.tv_sec*1000000000u+(uint64_t)t.tv_nsec;}
int main(int argc,char**argv)
{
    need(argc==4);unsigned bytes=(unsigned)strtoul(argv[1],NULL,10);
    unsigned alignment=(unsigned)strtoul(argv[2],NULL,10),iterations=(unsigned)strtoul(argv[3],NULL,10);
    need(bytes>=32&&bytes<=1024&&!(bytes&31)&&alignment<8&&iterations&&iterations<=100000);
    need(!unsetenv("GROAD_TANG_NATIVE_DIAGNOSTICS"));
    struct peer p={.alignment=alignment,.trace=UINT64_C(1469598103934665603)};
    const struct taau_native_dma_io io={&p,model_open,model_close,model_stat,model_ioctl,model_map,model_unmap,model_now,model_pause};
    struct taau_native_dma*d=NULL;need(!taau_native_dma_open_with_io(&d,"/dev/CPU-MODEL-ONLY",2,&io));
    unsigned char request[1024],out[1024];uint64_t checksum=0;
    for(unsigned i=0;i<1024;++i){request[i]=(unsigned char)(i*37u+5u);p.reply[i]=(unsigned char)(i*13u+42u);}
    uint64_t start=ns();
    for(unsigned i=0;i<iterations;++i){
        need(!taau_native_dma_echo(d,request,bytes));
        need(!taau_native_dma_receive(d,out,bytes,accept,&p));need(!memcmp(out,p.reply,bytes));
        for(unsigned j=0;j<bytes;++j)checksum+=out[j];
    }
    uint64_t elapsed=ns()-start;need(!taau_native_dma_close(d));
    need(!p.aborts&&!p.pauses&&p.quiesces==1&&p.releases==2);
    printf("{\"result\":\"pass\",\"hardware_executed\":false,\"bytes\":%u,\"alignment\":%u,"
        "\"iterations\":%u,\"elapsed_ns\":%"PRIu64",\"ns_per_echo_receive_pair\":%.3f,"
        "\"BAR_reads\":%u,\"BAR_writes\":%u,\"pauses\":%u,\"aborts\":%u,"
        "\"quiesces\":%u,\"releases\":%u,\"ordered_IO_hash\":\"%016"PRIx64"\",\"checksum\":%"PRIu64"}\n",
        bytes,alignment,iterations,elapsed,(double)elapsed/(double)iterations,p.reads,p.writes,
        p.pauses,p.aborts,p.quiesces,p.releases,p.trace,checksum);
    return 0;
}
