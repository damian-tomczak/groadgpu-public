/* SPDX-License-Identifier: GPL-2.0 */
/* The runner expands the preserved v5 semantic peer with a larger ordinary
 * RAM array and the explicitly specified diagnostic lease/capability. Its
 * native descriptor, page-split, CRC and HEADER/DATA/FENCE peer is unchanged. */
#define _DEFAULT_SOURCE
#include "taau_native_memory_probe.h"
#include <linux/dma-buf.h>
struct frame_model;
static void probe_peer_lease(struct frame_model *);
static uint32_t probe_peer_capability=TAAU_MEMORY_PROBE_OPEN_CAPABILITY;
#include "memory_probe_frame_peer.c"

enum lease_defect { LEASE_GOOD, LEASE_BAD_SEQUENCE, LEASE_BAD_CRC };
static enum lease_defect lease_defect;
static unsigned leases, sync_starts, sync_ends;
static bool fail_sync_start, fail_sync_end, fail_quiesce;

static void probe_peer_lease(struct frame_model *m)
{
    struct model *peer=&m->peer;
    const unsigned char *request=peer->request;
    CHECK(taau_mb_get(request,0)==TAAU_MAILBOX_REQUEST &&
          taau_mb_get(request,14)==taau_mb_crc(request) && !taau_mb_get(request,15));
    CHECK(peer->session && peer->configured && !peer->owned);
    CHECK(taau_mb_get(request,1)==(TAAU_MAILBOX_VERSION<<16|11u));
    CHECK(wide(request,2)==peer->nonce && wide(request,4)==peer->sequence+1u);
    CHECK(taau_mb_get(request,7)==16u && !taau_mb_get(request,8) && !taau_mb_get(request,10));
    const unsigned char *payload=request+64;
    CHECK(taau_mb_get(payload,0)==1u && !taau_mb_get(payload,3));
    const uint64_t id=wide(payload,1);
    CHECK(id && id>peer->frame_id);
    peer->sequence=wide(request,4);
    peer->frame_id=id;
    peer->owned=true;
    ++peer->frame_sequence;
    ++leases;
    memcpy(peer->reply,request,64);
    memset(peer->reply+64,0,TAAU_MAILBOX_PAYLOAD);
    taau_mb_put(peer->reply,0,TAAU_MAILBOX_REPLY);
    taau_mb_put(peer->reply,6,TAAU_MB_DONE);
    taau_mb_put(peer->reply,7,0);
    taau_mb_put(peer->reply,10,peer->frame_sequence+(lease_defect==LEASE_BAD_SEQUENCE?1u:0u));
    taau_mb_seal(peer->reply);
    if (lease_defect==LEASE_BAD_CRC) taau_mb_put(peer->reply,14,taau_mb_get(peer->reply,14)^1u);
}

static int probe_ioctl(void *opaque, int fd, unsigned long opcode, void *argument)
{
    struct frame_model *m=opaque;
    if (opcode==DMA_BUF_IOCTL_SYNC) {
        const struct dma_buf_sync *sync=argument;
        CHECK(fd==100 && m->ends && !m->active);
        CHECK(sync->flags==DMA_BUF_SYNC_READ || sync->flags==(DMA_BUF_SYNC_READ|DMA_BUF_SYNC_END));
        if (sync->flags&DMA_BUF_SYNC_END) {
            ++sync_ends;
            if (fail_sync_end) { errno=EIO; return -1; }
        } else {
            ++sync_starts;
            if (fail_sync_start) { errno=EIO; return -1; }
        }
        return 0;
    }
    if (opcode==GOWIN_QUIESCE && fail_quiesce) { errno=EBUSY; return -1; }
    return frame_ioctl(m,fd,opcode,argument);
}

static struct frame_model *new_probe(struct taau_native_memory_probe **probe, bool batch)
{
    struct frame_model *m=calloc(1,sizeof *m);
    CHECK(m);
    batch_mode=batch;
    probe_peer_capability=7u;
    lease_defect=LEASE_GOOD;
    leases=sync_starts=sync_ends=0;
    fail_sync_start=fail_sync_end=fail_quiesce=false;
    m->io=(struct taau_native_dma_io){m,nopen,frame_close,nstat,probe_ioctl,
                                    frame_map,frame_unmap,frame_now,frame_pause};
    CHECK(!taau_native_memory_probe_create_with_io(probe,"/dev/mailbox-model",&m->io,
                                                  UINT64_C(0x8264553311227788)));
    CHECK(m->peer.opens==1u && m->peer.configured && !m->peer.executes && !m->peer.owned);
    return m;
}

static unsigned char pattern_byte(size_t offset, unsigned seed)
{
    uint32_t value=(uint32_t)offset ^ (UINT32_C(0x9e3779b9)*(seed+1u));
    value^=value>>16;
    value*=UINT32_C(0x7feb352d);
    value^=value>>15;
    return (unsigned char)(value^(value>>8));
}

static unsigned char *seed_window(struct frame_model *m, struct taau_native_memory_probe *probe, unsigned seed)
{
    unsigned char *expected=malloc(TAAU_MEMORY_PROBE_WINDOW_BYTES);
    CHECK(expected);
    for (size_t i=0;i<TAAU_MEMORY_PROBE_WINDOW_BYTES;++i) expected[i]=pattern_byte(i,seed);
    CHECK(!taau_native_memory_probe_write(probe,0,expected,TAAU_MEMORY_PROBE_WINDOW_BYTES));
    CHECK(!memcmp(m->peer.memory+TAAU_MEMORY_PROBE_WINDOW_BASE,expected,TAAU_MEMORY_PROBE_WINDOW_BYTES));
    CHECK(m->peer.max_write<=3008u && m->peer.max_write>=2048u);
    unsigned char guards[64];
    CHECK(!taau_native_memory_probe_read_small(probe,0,guards,sizeof guards));
    CHECK(!memcmp(guards,expected,sizeof guards));
    CHECK(!taau_native_memory_probe_read_small(probe,64u+TAAU_MEMORY_PROBE_DATA_BYTES,guards,sizeof guards));
    CHECK(!memcmp(guards,expected+64u+TAAU_MEMORY_PROBE_DATA_BYTES,sizeof guards));
    return expected;
}

static void verify_stats(const struct taau_native_memory_probe_stats *stats)
{
    CHECK(stats->range_commands==59u && stats->reply_chunks==1226u);
    CHECK(stats->output_bytes==TAAU_MEMORY_PROBE_DATA_BYTES);
    CHECK(!stats->raw_read_commands && !stats->exec_commands);
    CHECK(stats->mailbox_polls>=1226u && stats->dma.ioctls && !stats->dma.overflow);
}

static void probe_success(bool batch)
{
    struct taau_native_memory_probe *probe=NULL;
    struct frame_model *m=new_probe(&probe,batch);
    for (unsigned frame=1;frame<=2u;++frame) {
        unsigned char *expected=seed_window(m,probe,frame);
        CHECK(!taau_native_memory_probe_lease(probe,UINT64_C(0x100000000)+frame));
        const unsigned submissions=m->peer.submits;
        CHECK(taau_native_memory_probe_write(probe,0,expected,64)==-1 && errno==EBUSY);
        CHECK(m->peer.submits==submissions);
        struct taau_native_memory_probe_stats stats;
        CHECK(!taau_native_memory_probe_read_all(probe,&stats));
        verify_stats(&stats);
        CHECK(m->raw_data==frame*2106u && m->raw_fences==frame*1226u && m->ends==frame);
        CHECK(m->range_commands==frame*59u && !m->peer.executes && !m->peer.profile_queries);
        struct taau_native_memory_probe_view view;
        CHECK(!taau_native_memory_probe_mapping(probe,&view));
        CHECK(view.pixels==m->frames[0] && view.bytes==TAAU_MEMORY_PROBE_DATA_BYTES);
        for (size_t i=0;i<view.bytes;++i) CHECK(view.pixels[i]==expected[64u+i]);
        CHECK(!taau_native_memory_probe_mapping(probe,&view) && sync_starts==frame);
        CHECK(!taau_native_memory_probe_release(probe) && sync_ends==frame);
        const unsigned after_release=m->peer.submits;
        CHECK(taau_native_memory_probe_lease(probe,UINT64_C(0x100000000)+frame)==-1 && errno==EINVAL);
        CHECK(m->peer.submits==after_release);
        free(expected);
    }
    CHECK(!taau_native_memory_probe_close(probe));
    CHECK(m->peer.quiesce==1u && !m->peer.abort && m->peer.closes==1u && leases==2u);
    frame_model_destroy(m);
}

static void invalid_arguments(void)
{
    struct taau_native_memory_probe *probe=NULL;
    CHECK(taau_native_memory_probe_create(NULL,"/dev/no-device")==-1 && errno==EINVAL);
    CHECK(taau_native_memory_probe_create(&probe,"")==-1 && errno==EINVAL && !probe);
    struct frame_model *m=new_probe(&probe,false);
    unsigned char bytes[64]={0};
    const unsigned submissions=m->peer.submits;
    CHECK(taau_native_memory_probe_write(probe,0,NULL,64)==-1 && errno==EINVAL);
    CHECK(taau_native_memory_probe_write(probe,1,bytes,32)==-1 && errno==EINVAL);
    CHECK(taau_native_memory_probe_write(probe,0,bytes,SIZE_MAX)==-1 && errno==EINVAL);
    CHECK(taau_native_memory_probe_write(probe,UINT32_MAX,bytes,32)==-1 && errno==EINVAL);
    CHECK(taau_native_memory_probe_read_small(probe,0,bytes,0)==-1 && errno==EINVAL);
    CHECK(taau_native_memory_probe_read_small(probe,4096u-32u,bytes,64)==-1 && errno==EINVAL);
    CHECK(taau_native_memory_probe_read_small(probe,TAAU_MEMORY_PROBE_WINDOW_BYTES-32u,bytes,64)==-1 && errno==EINVAL);
    CHECK(taau_native_memory_probe_lease(probe,0)==-1 && errno==EINVAL);
    struct taau_native_memory_probe_stats stats;
    struct taau_native_memory_probe_view view;
    CHECK(taau_native_memory_probe_read_all(probe,&stats)==-1 && errno==EBUSY);
    CHECK(taau_native_memory_probe_mapping(probe,&view)==-1 && errno==EBUSY);
    CHECK(m->peer.submits==submissions);
    CHECK(!taau_native_memory_probe_close(probe));
    frame_model_destroy(m);
}

static void lease_failure(enum lease_defect defect, int error)
{
    struct taau_native_memory_probe *probe=NULL;
    struct frame_model *m=new_probe(&probe,false);
    lease_defect=defect;
    CHECK(taau_native_memory_probe_lease(probe,1)==-1 && errno==error);
    const unsigned submissions=m->peer.submits;
    CHECK(taau_native_memory_probe_lease(probe,2)==-1 && errno==error);
    CHECK(m->peer.submits==submissions && m->peer.abort==1u);
    CHECK(taau_native_memory_probe_close(probe)==-1 && errno==error);
    CHECK(!m->range_commands && !m->peer.executes && !m->peer.quiesce);
    frame_model_destroy(m);
}

static void read_failure(enum frame_defect defect, unsigned mutation, int error)
{
    struct taau_native_memory_probe *probe=NULL;
    struct frame_model *m=new_probe(&probe,true);
    unsigned char *expected=seed_window(m,probe,13);
    CHECK(!taau_native_memory_probe_lease(probe,1));
    m->defect=defect;
    m->range_mutation=mutation;
    struct taau_native_memory_probe_stats stats;
    CHECK(taau_native_memory_probe_read_all(probe,&stats)==-1 && errno==error);
    CHECK(!m->ends && m->peer.abort==1u && !m->peer.executes);
    if (mutation) CHECK(stats.range_commands==1u && stats.reply_chunks==1u && stats.output_bytes==3008u);
    const unsigned submissions=m->peer.submits;
    CHECK(taau_native_memory_probe_read_all(probe,&stats)==-1 && errno==error);
    CHECK(taau_native_memory_probe_release(probe)==-1 && errno==error);
    CHECK(m->peer.submits==submissions);
    CHECK(taau_native_memory_probe_close(probe)==-1 && errno==error);
    CHECK(m->peer.abort==1u && !m->peer.quiesce);
    free(expected);
    frame_model_destroy(m);
}

static void capability_failures(void)
{
    for (unsigned capability=0;capability<=3u;++capability) {
        struct taau_native_memory_probe *probe=NULL;
        struct frame_model *m=calloc(1,sizeof *m);
        CHECK(m);
        probe_peer_capability=capability;
        batch_mode=false;
        m->io=(struct taau_native_dma_io){m,nopen,frame_close,nstat,probe_ioctl,
                                        frame_map,frame_unmap,frame_now,frame_pause};
        CHECK(taau_native_memory_probe_create_with_io(&probe,"/dev/mailbox-model",&m->io,1)==-1);
        CHECK(!probe && errno==ENOTSUP && m->peer.submits==1u && !m->peer.configured);
        CHECK(!m->peer.executes && !m->range_commands && m->peer.abort==1u);
        frame_model_destroy(m);
    }
}

static void close_and_sync_failures(unsigned failure)
{
    struct taau_native_memory_probe *probe=NULL;
    struct frame_model *m=new_probe(&probe,true);
    unsigned char *expected=seed_window(m,probe,7);
    CHECK(!taau_native_memory_probe_lease(probe,1));
    struct taau_native_memory_probe_stats stats;
    CHECK(!taau_native_memory_probe_read_all(probe,&stats));
    fail_sync_start=failure==1u;
    struct taau_native_memory_probe_view view;
    const int mapped=taau_native_memory_probe_mapping(probe,&view);
    if (failure==1u) CHECK(mapped==-1 && errno==EIO && !view.pixels);
    else CHECK(!mapped);
    fail_sync_end=failure==2u;
    fail_quiesce=failure==3u;
    if (failure) CHECK(taau_native_memory_probe_close(probe)==-1 && errno==(failure==3u?EBUSY:EIO));
    else {
        CHECK(!taau_native_memory_probe_close(probe));
        CHECK(sync_starts==1u && sync_ends==1u && m->peer.releases==1u && m->peer.closes==1u);
    }
    free(expected);
    frame_model_destroy(m);
}

static void external_abort(void)
{
    struct taau_native_memory_probe *probe=NULL;
    struct frame_model *m=new_probe(&probe,true);
    unsigned char *expected=seed_window(m,probe,19);
    CHECK(!taau_native_memory_probe_lease(probe,1));
    struct taau_native_memory_probe_stats stats;
    CHECK(!taau_native_memory_probe_read_all(probe,&stats));
    struct taau_native_memory_probe_view view;
    CHECK(!taau_native_memory_probe_mapping(probe,&view));
    const unsigned submissions=m->peer.submits;
    CHECK(taau_native_memory_probe_abort(probe,-1)==-1 && errno==EINVAL && !m->peer.abort);
    CHECK(taau_native_memory_probe_abort(probe,EILSEQ)==-1 && errno==EILSEQ && m->peer.abort==1u);
    CHECK(taau_native_memory_probe_abort(probe,EIO)==-1 && errno==EILSEQ && m->peer.abort==1u);
    CHECK(taau_native_memory_probe_release(probe)==-1 && errno==EILSEQ);
    CHECK(m->peer.submits==submissions && !m->peer.releases && !m->peer.closes);
    CHECK(taau_native_memory_probe_close(probe)==-1 && errno==EILSEQ);
    CHECK(sync_starts==1u && sync_ends==1u && m->peer.abort==1u);
    CHECK(m->peer.submits==submissions && !m->peer.releases && !m->peer.closes && !m->peer.quiesce);
    free(expected);
    frame_model_destroy(m);
}

int main(void)
{
    invalid_arguments();
    capability_failures();
    probe_success(false);
    probe_success(true);
    lease_failure(LEASE_BAD_SEQUENCE,EPROTO);
    lease_failure(LEASE_BAD_CRC,ETIMEDOUT);
    read_failure(FRAME_BAD_PIXEL_CRC,0,EILSEQ);
    read_failure(FRAME_BEGIN_FAIL,0,EBUSY);
    read_failure(FRAME_END_FAIL,0,EIO);
    read_failure(FRAME_STALE_HEADER,0,EPROTO);
    read_failure(FRAME_STALE_FENCE,0,ETIMEDOUT);
    read_failure(FRAME_PARTIAL_DMA,0,EILSEQ);
    read_failure(FRAME_PARTIAL_SECOND_DATA,0,EILSEQ);
    read_failure(FRAME_SECOND_DOORBELL_EINTR,0,EINTR);
    read_failure(FRAME_RESET_DURING_SECOND_DATA,0,EIO);
    for (unsigned mutation=1;mutation<=5u;++mutation) read_failure(FRAME_OK,mutation,EPROTO);
    for (unsigned failure=0;failure<=3u;++failure) close_and_sync_failures(failure);
    external_abort();
    printf("{\"result\":\"pass\",\"checks\":%u,\"hardware_executed\":false,"
           "\"range_commands_per_read\":59,\"reply_chunks_per_read\":1226,\"exec_commands\":0}\n",checks);
    return 0;
}
