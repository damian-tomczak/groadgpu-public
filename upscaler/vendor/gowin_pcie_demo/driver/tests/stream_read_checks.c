/* Actual production stream handler with deterministic fake MMIO/time/DMA. */
#define main retained_native_checks_main
#include "native_dma_checks.c"
#undef main
#include "../gowin_dma_status.h"
#include "../gowin_stream_read.h"

#define U64_MAX UINT64_MAX
#define U32_MAX UINT32_MAX
#define current NULL
#define msecs_to_jiffies(value) (value)
#define clamp_t(type,value,minimum,maximum) ((type)(value)<(minimum)?(minimum): \
    (type)(value)>(maximum)?(maximum):(type)(value))
#define wait_event_interruptible_timeout(queue,condition,time) \
    ((void)(queue),(void)(time),(condition)?1L:0L)
struct file { void *private_data; };
static u64 atomic64_read(u64 *value) { return *value; }
static void atomic64_set(u64 *value,u64 number) { *value=number; }
static int pci_read_config_dword(void *device,u32 offset,u32 *value)
{ (void)device;(void)offset;*value=0;return 0; }
static int request_buffer(struct gowin_data *d,struct gowin_iotcl_param *p)
{ (void)d;(void)p;assert(0);return -EINVAL; }
static int release_buffer(struct gowin_data *d,int index)
{ (void)d;(void)index;assert(0);return -EINVAL; }
static long frame_export_ioctl(struct gowin_data *d,void *p)
{ (void)d;(void)p;assert(0);return -EINVAL; }
static int frame_begin_locked(struct gowin_data *d,const struct gowin_frame_begin *p)
{ (void)d;(void)p;assert(0);return -EINVAL; }
static int frame_end_locked(struct gowin_data *d,const struct gowin_frame_end *p)
{ (void)d;(void)p;assert(0);return -EINVAL; }

enum scenario { GOOD,PARTIAL,NEVER,STALE_HEADER,BAD_CRC,BAD_LENGTH,BAD_RESERVED,
    DEVICE_ERROR,FLUSH_FAILED,SIGNAL,CANCEL,REMOVE,CONCURRENT,BACKWARD };
static enum scenario scenario;
static unsigned sleeps,checks;
static struct gowin_data *active_device;
static struct gowin_native_dma_stream_read submitted_request;
static unsigned char control_memory[16384],completion[128];
static struct gowin_frame_buffer active_frame;
#define CHECK(value) do { ++checks;assert(value); } while (0)
static void usleep_range(unsigned long low,unsigned long high);

/* These functions are extracted verbatim from the maintained driver. */
#include "stream_driver_functions.h"

_Static_assert(sizeof(struct gowin_native_dma_stream_read)==128,"stream ABI size");
_Static_assert(offsetof(struct gowin_native_dma_stream_read,expected_header)==32,"header offset");
_Static_assert(offsetof(struct gowin_native_dma_stream_read,payload_crc)==96,"CRC offset");
_Static_assert(offsetof(struct gowin_native_dma_stream_read,elapsed_ns)==104,"elapsed alignment");
_Static_assert(_IOC_SIZE(GOWIN_NATIVE_DMA_STREAM_READ)==128,"ioctl size");
_Static_assert(_IOC_SIZE(GOWIN_NATIVE_DMA_STREAM_CAPS)==16,"separate capability ABI");

static void put(unsigned char *p,unsigned word,u32 value)
{
    p+=word*4;
    for (unsigned i=0;i<4;++i) p[i]=(unsigned char)(value>>(i*8));
}
static u32 oracle_crc(const unsigned char *p,unsigned count,unsigned excluded)
{
    u32 result=UINT32_MAX;
    for (unsigned i=0;i<count;++i) {
        result^=i<64 && i/4!=excluded?p[i]:0;
        for (unsigned j=0;j<8;++j)
            result=(result&1)?(result>>1)^UINT32_C(0xedb88320):result>>1;
    }
    return ~result;
}
static void seal_header(struct gowin_native_dma_stream_read *p)
{ put(p->expected_header,14,oracle_crc(p->expected_header,3072,14)); }
static struct gowin_native_dma_stream_read stream_request(void)
{
    struct gowin_native_dma_stream_read p={.version=1,.slot=0,.frame_id=UINT64_C(0x1234567800000001),
        .bytes=GOWIN_FRAME_CONTENT_BYTES,.timeout_ms=1};
    put(p.expected_header,0,0x36524d54);
    put(p.expected_header,1,0x6000c);
    put(p.expected_header,2,0x11223344);
    put(p.expected_header,4,7);
    put(p.expected_header,6,2);
    put(p.expected_header,8,0x4000040);
    put(p.expected_header,10,p.bytes);
    put(p.expected_header,11,0x4000040);
    put(p.expected_header,12,(u32)p.frame_id);
    put(p.expected_header,13,(u32)(p.frame_id>>32));
    seal_header(&p);
    return p;
}
static void make_completion(const struct gowin_native_dma_stream_read *p)
{
    memcpy(completion,p->expected_header,64);
    memset(completion+64,0,64);
    put(completion+64,0,0x36534654);
    put(completion+64,2,p->bytes);
    put(completion+64,3,0x89abcdef);
    if (scenario==STALE_HEADER) completion[8]^=1;
    if (scenario==BAD_LENGTH) put(completion+64,2,p->bytes-32);
    if (scenario==BAD_RESERVED) put(completion+64,7,1);
    if (scenario==DEVICE_ERROR) put(completion+64,1,3);
    put(completion+64,15,oracle_crc(completion+64,64,15));
    if (scenario==BAD_CRC) completion[127]^=1;
}
static void published(struct gowin_data *d,u32 offset,u32 value)
{
    (void)value;
    CHECK(d->stream_busy && active_frame.covered==0);
    if (offset==0x200 && access_count==3)
        for (unsigned i=0;i<sizeof(control_memory);++i)
            CHECK(control_memory[i]==(i>=1024 && i<1152?0x96:0x5a));
    if (offset==0x20c && value==17 && scenario==FLUSH_FAILED)
        c2h_status=UINT32_MAX;
}
static struct gowin_data stream_setup(enum scenario mode)
{
    struct gowin_data d=setup();
    scenario=mode;sleeps=0;clock_ns=1000000;pending_signal=false;
    memset(control_memory,0x5a,sizeof control_memory);
    d.buffers[1]=(struct dma_context){control_memory,UINT64_C(0x678900000),sizeof control_memory,NULL};
    d.buffers[2]=(struct dma_context){(void *)1,UINT64_C(0x200000000),GOWIN_FRAME_CONTENT_BYTES+5120,NULL};
    active_frame=(struct gowin_frame_buffer){.generation=7,.active_frame=UINT64_C(0x1234567800000001),
        .content_y=1,.active=true,.driver_reference=true};
    d.buffers[2].frame=&active_frame;
    write_hook=published;
    return d;
}
static void usleep_range(unsigned long low,unsigned long high)
{
    struct gowin_data *d=active_device;
    CHECK(d && !d->mutex && d->stream_busy && !active_frame.covered);
    CHECK(low==50 && high==100);
    ++sleeps;
    clock_ns+=100000;
    if (scenario==SIGNAL) { pending_signal=true;return; }
    if (scenario==BACKWARD) { clock_ns=999999;return; }
    if (scenario==CANCEL) {
        struct file file={d};
        CHECK(device_ioctl(&file,GOWIN_ABORT,0)==-EIO);
        return;
    }
    if (scenario==REMOVE) {
        mutex_lock(&d->mutex);
        (void)quiesce(d,true,"remove");d->removed=true;
        mutex_unlock(&d->mutex);
        mmio_available=false;
        return;
    }
    if (scenario==CONCURRENT) {
        struct file file={d};
        struct gowin_native_dma_status status={.version=1};
        struct gowin_frame_begin begin={.version=1,.frame_id=99};
        struct gowin_iotcl_param reg={.bar_idx=0,.bar_type=2,.bar_offset=0};
        struct gowin_native_dma_caps caps={0};
        const unsigned accesses_before=access_count;
        CHECK(native_dma_ioctl(d,GOWIN_NATIVE_DMA_STATUS_PAIR,&status)==-EBUSY);
        CHECK(native_dma_ioctl(d,GOWIN_NATIVE_DMA_CAPS,&caps)==0 && caps.features==3);
        CHECK(native_dma_ioctl(d,GOWIN_NATIVE_DMA_STREAM_CAPS,&caps)==0 && caps.features==4);
        CHECK(frame_ioctl(d,GOWIN_FRAME_BEGIN,&begin)==-EBUSY);
        CHECK(device_ioctl(&file,GOWIN_BAR_WRITE_DWORD,(unsigned long)&reg)==-EBUSY);
        CHECK(device_ioctl(&file,GOWIN_NATIVE_DMA_STREAM_READ,(unsigned long)&submitted_request)==-EBUSY);
        CHECK(d->stream_busy && access_count==accesses_before);
    }
    if (scenario==NEVER) return;
    memcpy(control_memory+1024,completion,scenario==PARTIAL && sleeps==1?64:128);
}
static void invalid_inputs(void)
{
    struct gowin_data d=stream_setup(GOOD);
    active_frame.allocation=&d.buffers[2];active_device=&d;
    struct gowin_native_dma_stream_read p=stream_request(),bad;
#define BAD(field,value) do { bad=p;bad.field=(value);CHECK(stream_read_ioctl(&d,&bad)==-EINVAL);CHECK(!access_count && !quarantine_count && !d.stream_busy); } while (0)
    BAD(version,0);BAD(slot,2);BAD(frame_id,0);BAD(offset,32);BAD(bytes,0);
    BAD(bytes,GOWIN_FRAME_CONTENT_BYTES-32);BAD(timeout_ms,0);BAD(timeout_ms,10001);
    BAD(flags,1);BAD(payload_crc,1);BAD(fence_polls,1);BAD(elapsed_ns,1);BAD(reserved[3],1);
#undef BAD
    const unsigned words[]={0,1,2,4,6,7,8,9,10,11,12,13,15};
    for (unsigned i=0;i<ARRAY_SIZE(words);++i) {
        bad=p;
        put(bad.expected_header,words[i],words[i]==2 || words[i]==4?0:
            gowin_stream_word(bad.expected_header,words[i])^1);
        seal_header(&bad);
        CHECK(stream_read_ioctl(&d,&bad)==-EINVAL && !access_count);
    }
    bad=p;bad.expected_header[56]^=1;
    CHECK(stream_read_ioctl(&d,&bad)==-EINVAL && !access_count);
    bad=p;put(bad.expected_header,14,oracle_crc(bad.expected_header,8192,14));
    CHECK(stream_read_ioctl(&d,&bad)==-EINVAL && !access_count);
    fail_copy_from=true;
    CHECK(stream_read_ioctl(&d,&p)==-EFAULT && !access_count);
    fail_copy_from=false;
    active_frame.covered=32;
    CHECK(stream_read_ioctl(&d,&p)==-EINVAL && !access_count);
    active_frame.covered=0;active_frame.generation=6;
    CHECK(stream_read_ioctl(&d,&p)==-EINVAL && !access_count);
    active_frame.generation=7;d.buffers[2].dma=UINT64_MAX-1023;
    CHECK(stream_read_ioctl(&d,&p)==-EINVAL && !access_count);
}
static void transfer_case(enum scenario mode,int expected,bool copy_failure)
{
    struct gowin_data d=stream_setup(mode);
    active_frame.allocation=&d.buffers[2];active_device=&d;
    struct gowin_native_dma_stream_read p=stream_request();
    submitted_request=p;make_completion(&p);
    /* A previously valid identical record must be destroyed by poisoning. */
    memcpy(control_memory+1024,completion,128);
    fail_copy_to=copy_failure;
    CHECK(stream_read_ioctl(&d,&p)==expected);
    CHECK(!d.stream_busy && !d.mutex && access_count==11);
    for (unsigned i=0;i<sizeof(control_memory);++i)
        if (i<1024 || i>=1152) CHECK(control_memory[i]==0x5a);
    CHECK(!accesses[0].write && !accesses[1].write && !accesses[10].write);
    CHECK(accesses[2].offset==0x200 && accesses[2].value==5120);
    CHECK(accesses[3].value==2 && accesses[4].value==GOWIN_FRAME_CONTENT_BYTES/4 && accesses[5].value==16);
    CHECK(accesses[6].value==0x78900400 && accesses[7].value==6 && accesses[8].value==32 && accesses[9].value==17);
    if (!expected) {
        CHECK(!d.quarantined && !quarantine_count && active_frame.covered==GOWIN_FRAME_CONTENT_BYTES);
        CHECK(p.payload_crc==0x89abcdef && p.fence_polls==(mode==PARTIAL?3u:2u));
        CHECK(p.elapsed_ns==(mode==PARTIAL?200000u:100000u));
    } else {
        CHECK(d.quarantined && quarantine_count==1 && !active_frame.active && !active_frame.covered);
        CHECK(p.payload_crc==0 && p.fence_polls==0);
    }
}
int main(void)
{
    invalid_inputs();
    transfer_case(GOOD,0,false);transfer_case(PARTIAL,0,false);transfer_case(CONCURRENT,0,false);
    transfer_case(NEVER,-ETIMEDOUT,false);transfer_case(STALE_HEADER,-ETIMEDOUT,false);
    transfer_case(BAD_CRC,-ETIMEDOUT,false);transfer_case(BAD_LENGTH,-EPROTO,false);
    transfer_case(BAD_RESERVED,-EPROTO,false);transfer_case(DEVICE_ERROR,-EIO,false);
    transfer_case(FLUSH_FAILED,-EIO,false);transfer_case(SIGNAL,-EINTR,false);
    transfer_case(CANCEL,-EIO,false);transfer_case(REMOVE,-ENODEV,false);
    transfer_case(BACKWARD,-EIO,false);transfer_case(GOOD,-EFAULT,true);
    printf("{\"result\":\"pass\",\"checks\":%u,\"hardware_executed\":false,"
           "\"scope\":\"Actual extracted stream/ioctl functions; fake MMIO, time, coherent completion and cancellation\"}\n",checks);
    return 0;
}
