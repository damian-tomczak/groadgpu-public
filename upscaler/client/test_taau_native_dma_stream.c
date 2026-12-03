/* Exercise the actual low-level stream wrapper using the existing DMA peer. */
#include "stream_frame_peer.c"
#include "../vendor/gowin_pcie_demo/driver/gowin_stream_read.h"

_Static_assert(sizeof(struct taau_native_dma_profile)==72,"v6 profile tail layout");
_Static_assert(offsetof(struct taau_native_dma_profile,stream_reads)==48,"v6 profile base retained");

static bool advertise_stream=true;
static unsigned stream_calls,mutation,cap_defect,stream_cap_queries;
static int stream_ioctl(void *opaque,int fd,unsigned long opcode,void *argument)
{
    struct frame_model *m=opaque;
    if (opcode == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS ||
        opcode == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)argument)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if (opcode==GOWIN_NATIVE_DMA_CAPS) {
        const int rc=frame_ioctl(opaque,fd,opcode,argument);
        if (!rc && cap_defect==7)
            ((struct gowin_native_dma_caps *)argument)->features|=GOWIN_NATIVE_DMA_F_STREAM_READ;
        return rc;
    }
    if (opcode==GOWIN_NATIVE_DMA_STREAM_CAPS) {
        struct gowin_native_dma_caps *p=argument;
        ++m->ioctl_calls;++stream_cap_queries;
        for (unsigned i=0;i<32;++i) CHECK(((unsigned char *)argument)[i]==0);
        if (!advertise_stream || cap_defect==7) { errno=ENOTTY;return -1; }
        if (cap_defect==1) { errno=EIO;return -1; }
        *p=(struct gowin_native_dma_caps){.version=1,.features=GOWIN_NATIVE_DMA_F_STREAM_READ,
            .max_bytes=GOWIN_FRAME_CONTENT_BYTES};
        if (cap_defect==2) p->version=2;
        if (cap_defect==3) p->reserved=1;
        if (cap_defect==4) p->max_bytes=3072;
        if (cap_defect==5) p->features=0;
        if (cap_defect==6) p->features|=8;
        return 0;
    }
    if (opcode!=GOWIN_NATIVE_DMA_STREAM_READ) return frame_ioctl(opaque,fd,opcode,argument);
    struct gowin_native_dma_stream_read *p=argument;
    ++m->ioctl_calls;++stream_calls;
    CHECK(fd==7 && gowin_stream_request_valid(p));
    if (mutation==1 || mutation==2 || mutation==3) {
        errno=mutation==1?EINTR:mutation==2?ETIMEDOUT:EFAULT;
        return -1;
    }
    /* Only the simulated device changes its coherent control destination.
     * The exported readonly pixel mapping is deliberately left untouched. */
    memcpy(m->peer.dma[1]+1024,p->expected_header,64);
    memset(m->peer.dma[1]+1088,0x3c,64);
    p->payload_crc=UINT32_C(0x89abcdef);p->fence_polls=2;p->elapsed_ns=100000;
    switch (mutation) {
    case 4:++p->version;break;
    case 5:++p->slot;break;
    case 6:++p->frame_id;break;
    case 7:p->offset=32;break;
    case 8:p->bytes-=32;break;
    case 9:++p->timeout_ms;break;
    case 10:p->flags=1;break;
    case 11:p->expected_header[8]^=1;break;
    case 12:p->fence_polls=0;break;
    case 13:p->elapsed_ns=(uint64_t)p->timeout_ms*1000000u+1u;break;
    case 14:p->reserved[3]=1;break;
    case 15:m->peer.dma[1][16383]^=1;break;
    case 16:m->peer.dma[0][0]^=1;break;
    case 17:m->peer.now+=INT64_C(2000000000);break;
    case 18:--m->peer.now;break;
    default:break;
    }
    m->covered=GOWIN_FRAME_CONTENT_BYTES;m->raw_stage=3;
    return 0;
}
static void make_header(unsigned char header[64],uint64_t id)
{
    unsigned char packet[3072]={0};
    taau_mb_put(packet,0,0x36524d54);
    taau_mb_put(packet,1,0x6000c);
    taau_mb_put(packet,2,17);
    taau_mb_put(packet,4,23);
    taau_mb_put(packet,6,2);
    taau_mb_put(packet,8,0x4000040);
    taau_mb_put(packet,10,GOWIN_FRAME_CONTENT_BYTES);
    taau_mb_put(packet,11,0x4000040);
    taau_mb_put(packet,12,(uint32_t)id);
    taau_mb_put(packet,13,(uint32_t)(id>>32));
    taau_mb_put(packet,14,taau_mb_crc(packet));
    memcpy(header,packet,64);
}
static struct frame_model *open_stream(struct taau_native_dma **dma,bool supported)
{
    struct frame_model *m=calloc(1,sizeof *m);
    CHECK(m);
    batch_mode=true;advertise_stream=supported;stream_calls=mutation=cap_defect=stream_cap_queries=0;
    m->peer.now=1000000;
    m->io=(struct taau_native_dma_io){m,nopen,frame_close,nstat,stream_ioctl,
                                    frame_map,frame_unmap,frame_now,frame_pause};
    CHECK(!taau_native_dma_open_with_io(dma,"/dev/mailbox-model",2000,&m->io));
    CHECK(taau_native_dma_stream_supported(*dma)==(supported?1:0));
    CHECK(stream_cap_queries==1);
    struct taau_native_frame frame;
    CHECK(!taau_native_dma_export_frame(*dma,0,721,1,&frame));
    unsigned char request[TAAU_MAILBOX_BYTES]={0};
    taau_mb_put(request,0,TAAU_MAILBOX_REQUEST);
    taau_mb_put(request,1,TAAU_MAILBOX_VERSION<<16|TAAU_MB_OPEN);
    taau_mb_put(request,2,17);taau_mb_put(request,4,1);taau_mb_seal(request);
    CHECK(!taau_native_dma_echo(*dma,request,sizeof request));
    CHECK(!taau_native_dma_begin_frame(*dma,0,1));
    return m;
}
static void success_and_invalid_inputs(void)
{
    struct taau_native_dma *dma=NULL;
    struct frame_model *m=open_stream(&dma,true);
    unsigned char header[64];make_header(header,1);
    uint32_t crc=0x55555555;
    const unsigned before=m->ioctl_calls;
    CHECK(taau_native_dma_receive_stream(dma,1,1,0,GOWIN_FRAME_CONTENT_BYTES,header,&crc)==-1 && errno==EINVAL);
    CHECK(taau_native_dma_receive_stream(dma,0,2,0,GOWIN_FRAME_CONTENT_BYTES,header,&crc)==-1 && errno==EINVAL);
    CHECK(taau_native_dma_receive_stream(dma,0,1,32,GOWIN_FRAME_CONTENT_BYTES,header,&crc)==-1 && errno==EINVAL);
    CHECK(taau_native_dma_receive_stream(dma,0,1,0,32,header,&crc)==-1 && errno==EINVAL);
    CHECK(taau_native_dma_receive_stream(dma,0,1,0,GOWIN_FRAME_CONTENT_BYTES,header,NULL)==-1 && errno==EINVAL);
    header[8]^=1;
    CHECK(taau_native_dma_receive_stream(dma,0,1,0,GOWIN_FRAME_CONTENT_BYTES,header,&crc)==-1 && errno==EINVAL);
    header[8]^=1;
    CHECK(m->ioctl_calls==before && crc==0x55555555 && !stream_calls);
    taau_native_dma_profile_begin(dma);
    CHECK(!taau_native_dma_receive_stream(dma,0,1,0,GOWIN_FRAME_CONTENT_BYTES,header,&crc));
    struct taau_native_dma_profile profile;
    taau_native_dma_profile_end(dma,&profile);
    CHECK(profile.ioctls==1 && profile.stream_reads==1 && profile.stream_fence_polls==2 &&
          profile.stream_wait_ns==100000 && !profile.overflow);
    CHECK(stream_calls==1 && m->ioctl_calls==before+1 && crc==0x89abcdef);
    for (size_t i=0;i<m->sizes[0];++i) CHECK(m->frames[0][i]==0x7a);
    CHECK(!taau_native_dma_end_frame(dma,0,1,0));
    CHECK(!taau_native_dma_close(dma) && !m->peer.abort && m->peer.quiesce==1);
    frame_model_destroy(m);
}
static void failures(void)
{
    for (unsigned defect=1;defect<=20;++defect) {
        struct taau_native_dma *dma=NULL;
        struct frame_model *m=open_stream(&dma,true);
        unsigned char header[64];make_header(header,1);
        uint32_t crc=0x55555555;
        mutation=defect;
        if (defect==19) m->peer.dma[0][0]^=1;
        if (defect==20) m->peer.dma[1][0]^=1;
        const unsigned before=m->ioctl_calls;
        taau_native_dma_profile_begin(dma);
        const int error=defect==1?EINTR:defect==2 || defect==17?ETIMEDOUT:
            defect==3?EFAULT:defect>=15 && defect!=18?EILSEQ:defect==18?EIO:EPROTO;
        CHECK(taau_native_dma_receive_stream(dma,0,1,0,GOWIN_FRAME_CONTENT_BYTES,header,&crc)==-1 && errno==error);
        CHECK(crc==0x55555555 && m->peer.abort==1 && stream_calls==(defect>=19?0u:1u));
        CHECK(m->ioctl_calls==before+(defect>=19?1u:2u));
        struct taau_native_dma_profile profile;
        taau_native_dma_profile_end(dma,&profile);
        CHECK(profile.stream_reads==(defect>=19?0u:1u) && !profile.stream_fence_polls &&
              !profile.stream_wait_ns);
        const unsigned after=m->ioctl_calls;
        CHECK(taau_native_dma_receive_stream(dma,0,1,0,GOWIN_FRAME_CONTENT_BYTES,header,&crc)==-1 && errno==error);
        CHECK(m->ioctl_calls==after && m->peer.abort==1);
        CHECK(taau_native_dma_close(dma)==-1 && errno==error && !m->peer.quiesce);
        frame_model_destroy(m);
    }
}
static void capability_errors(void)
{
    for (unsigned defect=1;defect<=7;++defect) {
        struct frame_model *m=calloc(1,sizeof *m);
        struct taau_native_dma *dma=NULL;
        CHECK(m);
        batch_mode=true;advertise_stream=true;cap_defect=defect;stream_cap_queries=0;
        m->io=(struct taau_native_dma_io){m,nopen,frame_close,nstat,stream_ioctl,
                                        frame_map,frame_unmap,frame_now,frame_pause};
        const int rc=taau_native_dma_open_with_io(&dma,"/dev/mailbox-model",2000,&m->io);
        if (defect==6 || defect==7) {
            CHECK(!rc && taau_native_dma_stream_supported(dma)==(defect==6?1:0));
            CHECK(!m->peer.submits);
            CHECK(!taau_native_dma_close(dma));
        } else {
            CHECK(rc==-1 && errno==(defect==1?EIO:EPROTO) && !dma);
            CHECK(!m->register_reads && !m->register_writes && !m->peer.submits);
        }
        CHECK(stream_cap_queries==1 && !m->peer.abort);
        frame_model_destroy(m);
    }
}
static void unsupported(void)
{
    struct taau_native_dma *dma=NULL;
    struct frame_model *m=open_stream(&dma,false);
    unsigned char header[64];make_header(header,1);
    uint32_t crc=0;
    const unsigned before=m->ioctl_calls;
    CHECK(taau_native_dma_receive_stream(dma,0,1,0,GOWIN_FRAME_CONTENT_BYTES,header,&crc)==-1 && errno==ENOTSUP);
    CHECK(m->ioctl_calls==before && !stream_calls && !m->peer.abort);
    CHECK(taau_native_dma_abort(dma,ECANCELED)==-1);
    CHECK(taau_native_dma_close(dma)==-1 && errno==ECANCELED);
    frame_model_destroy(m);
}
int main(void)
{
    success_and_invalid_inputs();failures();unsupported();capability_errors();
    printf("{\"result\":\"pass\",\"checks\":%u,\"hardware_executed\":false,"
           "\"scope\":\"Actual low-level stream API with injected ioctl and readonly pixel mappings\"}\n",checks);
    return 0;
}
