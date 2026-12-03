/* SPDX-License-Identifier: GPL-2.0 */
#define _DEFAULT_SOURCE
#include <stdint.h>
struct frame_model;
static int stream_test_ioctl(void *,int,unsigned long,void *);
static void stream_peer_reply(struct frame_model *);
enum stream_defect {
    STREAM_GOOD, STREAM_TIMEOUT, STREAM_INTERRUPTED, STREAM_WRONG_CRC,
    STREAM_LAST_BYTE, STREAM_PARTIAL, STREAM_BAD_METADATA,
    STREAM_KERNEL_UNSUPPORTED, STREAM_FIRMWARE_UNSUPPORTED
};
static enum stream_defect stream_defect;
static unsigned stream_calls;
#ifdef TAAU_NATIVE_MEMORY_PROBE
#define stream_open_capability probe_peer_capability
#include "stream_probe_peer.c"
#else
static uint32_t stream_open_capability;
#include "memory_probe_frame_peer.c"
#endif

static uint32_t stream_source_address(const struct frame_model *m)
{
#ifdef TAAU_NATIVE_MEMORY_PROBE
    (void)m;
    return TAAU_MEMORY_PROBE_DATA_BASE;
#else
    return m->peer.banks[4u+m->peer.next_bank][0];
#endif
}

static void stream_peer_reply(struct frame_model *m)
{
    struct model *peer=&m->peer;
    const unsigned char *request=peer->request;
    CHECK(peer->session && peer->configured && peer->owned);
    CHECK(taau_mb_get(request,0)==TAAU_MAILBOX_REQUEST);
    CHECK(taau_mb_get(request,1)==(TAAU_MAILBOX_VERSION<<16|TAAU_MB_READ_STREAM));
    CHECK(wide(request,2)==peer->nonce && wide(request,4)==peer->sequence+1u);
    CHECK(!taau_mb_get(request,7) && !taau_mb_get(request,9));
    const uint32_t address=stream_source_address(m);
    CHECK(taau_mb_get(request,8)==address);
    CHECK(taau_mb_get(request,10)==GOWIN_FRAME_CONTENT_BYTES);
    CHECK(taau_mb_get(request,14)==taau_mb_crc(request));
    peer->sequence=wide(request,4);
    memset(peer->reply,0,sizeof peer->reply);
    memcpy(peer->reply,request,64);
    taau_mb_put(peer->reply,0,TAAU_MAILBOX_REPLY);
    taau_mb_put(peer->reply,6,TAAU_MB_DONE);
    taau_mb_put(peer->reply,11,address);
    taau_mb_put(peer->reply,12,(uint32_t)peer->frame_id);
    taau_mb_put(peer->reply,13,(uint32_t)(peer->frame_id>>32));
    if (stream_defect==STREAM_BAD_METADATA) taau_mb_put(peer->reply,12,0);
    taau_mb_seal(peer->reply);
}

static int stream_test_ioctl(void *opaque,int fd,unsigned long opcode,void *argument)
{
    struct frame_model *m=opaque;
    if (opcode == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS ||
        opcode == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)argument)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if (opcode==GOWIN_NATIVE_DMA_STREAM_CAPS) {
        struct gowin_native_dma_caps *p=argument;
        CHECK(!p->version && !p->features && !p->max_bytes && !p->reserved);
        if (stream_defect==STREAM_KERNEL_UNSUPPORTED) { errno=ENOTTY;return -1; }
        *p=(struct gowin_native_dma_caps){GOWIN_NATIVE_DMA_VERSION,
            GOWIN_NATIVE_DMA_F_STREAM_READ,GOWIN_FRAME_CONTENT_BYTES,0};
        return 0;
    }
    if (opcode!=GOWIN_NATIVE_DMA_STREAM_READ) {
#ifdef TAAU_NATIVE_MEMORY_PROBE
        return probe_ioctl(opaque,fd,opcode,argument);
#else
        return frame_ioctl(opaque,fd,opcode,argument);
#endif
    }
    struct gowin_native_dma_stream_read *p=argument;
    ++stream_calls;
    CHECK(m->active && p->version==GOWIN_NATIVE_DMA_VERSION && p->slot==m->active_slot);
    CHECK(p->frame_id==m->last_frames[p->slot] && p->frame_id==m->peer.frame_id);
    CHECK(!p->offset && p->bytes==GOWIN_FRAME_CONTENT_BYTES && p->timeout_ms==2000u);
    CHECK(!p->flags && !p->payload_crc && !p->fence_polls && !p->elapsed_ns);
    CHECK(!memcmp(p->expected_header,m->peer.reply,64));
    for (unsigned i=0;i<4u;++i) CHECK(!p->reserved[i]);
    if (stream_defect==STREAM_TIMEOUT || stream_defect==STREAM_INTERRUPTED) {
        errno=stream_defect==STREAM_TIMEOUT?ETIMEDOUT:EINTR;
        return -1;
    }
    unsigned char *source=m->peer.memory+stream_source_address(m);
    const size_t first=(size_t)m->content_y[p->slot]*GOWIN_FRAME_STRIDE;
    frame_protection(m,p->slot,first,p->bytes,PROT_READ|PROT_WRITE);
    size_t copied=stream_defect==STREAM_PARTIAL?p->bytes/2u:p->bytes;
    memcpy(m->frames[p->slot]+first,source,copied);
    if (stream_defect==STREAM_LAST_BYTE) m->frames[p->slot][first+p->bytes-1u]^=1u;
    frame_protection(m,p->slot,first,p->bytes,PROT_READ);
    uint32_t crc=UINT32_MAX;
    for (size_t i=0;i<p->bytes;++i) crc=taau_mb_crc_step(crc,source[i]);
    p->payload_crc=crc^UINT32_MAX;
    if (stream_defect==STREAM_WRONG_CRC) p->payload_crc^=1u;
    p->fence_polls=3;
    p->elapsed_ns=UINT64_C(500000);
    m->covered=p->bytes;
    m->raw_stage=3;
    return 0;
}

#ifdef TAAU_NATIVE_MEMORY_PROBE
static void stream_success(void)
{
    struct taau_native_memory_probe *probe=NULL;
    stream_defect=STREAM_GOOD;stream_calls=0;
    struct frame_model *m=new_probe(&probe,true);
    for (unsigned iteration=1;iteration<=2u;++iteration) {
        unsigned char *expected=seed_window(m,probe,iteration+71u);
        CHECK(!taau_native_memory_probe_lease(probe,UINT64_C(0x100000000)+iteration));
        struct taau_native_memory_probe_stats stats;
        CHECK(!taau_native_memory_probe_read_all(probe,&stats));
        CHECK(stats.stream_commands==1u && !stats.range_commands && !stats.raw_read_commands);
        CHECK(stats.reply_chunks==1u && stats.output_bytes==TAAU_MEMORY_PROBE_DATA_BYTES);
        CHECK(stats.dma.ioctls<100u && !stats.dma.overflow && !stats.exec_commands);
        CHECK(stats.dma.stream_reads==1u && stats.dma.stream_fence_polls==3u);
        CHECK(stats.dma.stream_wait_ns==UINT64_C(500000));
        CHECK(m->ends==iteration && !m->active && stream_calls==iteration);
        struct taau_native_memory_probe_view view;
        CHECK(!taau_native_memory_probe_mapping(probe,&view));
        CHECK(view.bytes==TAAU_MEMORY_PROBE_DATA_BYTES);
        for (size_t i=0;i<view.bytes;++i) CHECK(view.pixels[i]==expected[64u+i]);
        CHECK(!taau_native_memory_probe_release(probe));
        free(expected);
    }
    CHECK(!taau_native_memory_probe_close(probe));
    CHECK(!m->peer.abort && !m->peer.executes);
    frame_model_destroy(m);
}

static void stream_failure(enum stream_defect defect,int error)
{
    struct taau_native_memory_probe *probe=NULL;
    stream_defect=STREAM_GOOD;stream_calls=0;
    struct frame_model *m=new_probe(&probe,true);
    unsigned char *expected=seed_window(m,probe,93);
    CHECK(!taau_native_memory_probe_lease(probe,UINT64_C(0x100000001)));
    stream_defect=defect;
    struct taau_native_memory_probe_stats stats;
    CHECK(taau_native_memory_probe_read_all(probe,&stats)==-1 && errno==error);
    CHECK(!m->ends && m->peer.abort==1u);
    const unsigned attempts=stream_calls, submissions=m->peer.submits;
    CHECK(taau_native_memory_probe_read_all(probe,&stats)==-1 && errno==error);
    CHECK(stream_calls==attempts && m->peer.submits==submissions);
    CHECK(taau_native_memory_probe_close(probe)==-1 && errno==error);
    free(expected);frame_model_destroy(m);
}

static void unsupported_capability(enum stream_defect defect)
{
    struct frame_model *m=calloc(1,sizeof *m);
    CHECK(m);
    batch_mode=true;stream_defect=defect;stream_calls=0;
    probe_peer_capability=defect==STREAM_FIRMWARE_UNSUPPORTED?7u:15u;
    m->io=(struct taau_native_dma_io){m,nopen,frame_close,nstat,stream_test_ioctl,
                                    frame_map,frame_unmap,frame_now,frame_pause};
    struct taau_native_memory_probe *probe=NULL;
    CHECK(taau_native_memory_probe_create_with_io(&probe,"/dev/mailbox-model",&m->io,77)==-1);
    CHECK(errno==ENOTSUP && !probe && !stream_calls);
    if (defect==STREAM_KERNEL_UNSUPPORTED) CHECK(!m->peer.submits);
    CHECK(!m->peer.executes);
    frame_model_destroy(m);
}

int main(void)
{
    CHECK(TAAU_MAILBOX_VERSION==6u && TAAU_MEMORY_PROBE_OPEN_CAPABILITY==15u);
    stream_success();
    stream_failure(STREAM_TIMEOUT,ETIMEDOUT);
    stream_failure(STREAM_INTERRUPTED,EINTR);
    stream_failure(STREAM_WRONG_CRC,EILSEQ);
    stream_failure(STREAM_LAST_BYTE,EILSEQ);
    stream_failure(STREAM_PARTIAL,EILSEQ);
    stream_failure(STREAM_BAD_METADATA,EPROTO);
    unsupported_capability(STREAM_KERNEL_UNSUPPORTED);
    unsupported_capability(STREAM_FIRMWARE_UNSUPPORTED);
#else
static int create_present_client(struct frame_model *m, struct taau_live **client)
{
    batch_mode=true;
    stream_calls=0;
    m->io=(struct taau_native_dma_io){m,nopen,frame_close,nstat,stream_test_ioctl,
                                    frame_map,frame_unmap,frame_now,frame_pause};
    return taau_native_live_create_present_with_io(client,"/dev/mailbox-model",
        745u,25u,&m->io,UINT64_C(0x12345678abcdef01));
}

static void stream_present(void)
{
    struct frame_model *m=calloc(1,sizeof *m);
    unsigned char *source=calloc(1,IW*IH*4u);
    struct taau_live *client=NULL;
    CHECK(m && source);
    stream_open_capability=11u;
    stream_defect=STREAM_GOOD;
    CHECK(!create_present_client(m,&client));
    const unsigned slots[]={0,1,0};
    for (unsigned i=0;i<3u;++i) {
        const uint64_t frame_id=UINT64_C(0x100000000)+i+1u;
        for (size_t byte = 0; byte < IW * IH * 4u; ++byte)
            source[byte] = (unsigned char)((byte * 23u) ^ (byte >> 7) ^ (i * 41u));
        struct taau_present_buffer buffer;
        CHECK(!taau_live_present_buffer(client,slots[i],&buffer));
        CHECK(buffer.map==m->frames[slots[i]] && buffer.content_y==25u);
        CHECK(!taau_live_process_present(client,source,IW*4u,slots[i],frame_id));
        CHECK(m->peer.source_stride == IW * 4u);
        CHECK(!memcmp(m->peer.memory + m->peer.source_base, source, IW * IH * 4u));
        verify_surface(m,slots[i],frame_id);
        CHECK(m->peer.executes==i+1u && m->peer.releases==i+1u);
        CHECK(stream_calls==i+1u && m->ends==i+1u && !m->active);
    }
    CHECK(!m->raw_commands && !m->range_commands && !m->peer.abort);
    taau_live_destroy(client);
    CHECK(m->peer.quiesce==1u && m->peer.closes==1u && !m->peer.abort);
    for (unsigned slot=0;slot<2u;++slot)
        CHECK(m->frame_closes[slot]==1u && m->frame_unmaps[slot]==1u);
    free(source);
    frame_model_destroy(m);
}

static void stream_present_failure(void)
{
    struct frame_model *m=calloc(1,sizeof *m);
    unsigned char *source=calloc(1,IW*IH*4u);
    struct taau_live *client=NULL;
    CHECK(m && source);
    stream_open_capability=11u;
    stream_defect=STREAM_LAST_BYTE;
    CHECK(!create_present_client(m,&client));
    CHECK(taau_live_process_present(client,source,IW*4u,0,1u)==-1 && errno==EILSEQ);
    CHECK(stream_calls==1u && !m->ends && !m->peer.releases && m->peer.abort==1u);
    const unsigned submissions=m->peer.submits;
    CHECK(taau_live_process_present(client,source,IW*4u,1,2u)==-1);
    CHECK(stream_calls==1u && m->peer.submits==submissions);
    taau_live_destroy(client);
    CHECK(m->peer.abort==1u);
    free(source);
    frame_model_destroy(m);
}

static void reject_diagnostic_firmware(void)
{
    struct frame_model *m=calloc(1,sizeof *m);
    struct taau_live *client=NULL;
    CHECK(m);
    stream_open_capability=15u;
    stream_defect=STREAM_GOOD;
    CHECK(create_present_client(m,&client)==-1 && errno==EPROTO);
    CHECK(!client && !stream_calls && !m->peer.executes && !m->peer.configured);
    frame_model_destroy(m);
}


int main(void)
{
    CHECK(TAAU_MAILBOX_VERSION==6u);
    stream_present();
    stream_present_failure();
    reject_diagnostic_firmware();
#endif
    printf("{\"result\":\"pass\",\"checks\":%u,\"hardware_executed\":false,"
           "\"whole_frame_bytes\":3686400,\"stream_ioctls_per_frame\":1}\n",checks);
    return 0;
}
