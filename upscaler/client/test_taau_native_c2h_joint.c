/* SPDX-License-Identifier: GPL-2.0 */
/* Reuse the independently scheduled card RAM, descriptor and C2H peer. */
#ifndef C2H_MODEL_SOURCE
#define C2H_MODEL_SOURCE "test_taau_native_dma_ordering.c"
#endif
#ifndef C2H_DMA_SOURCE
#define C2H_DMA_SOURCE "taau_native_dma.c"
#endif
#define main retained_ordering_main
#include C2H_MODEL_SOURCE
#undef main
#undef _POSIX_C_SOURCE
#include C2H_DMA_SOURCE
#include "taau_native_mailbox.h"
#include <stddef.h>

#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
#define JOINT_STREAM_BUILD 1
_Static_assert(sizeof(struct taau_native_dma_profile) == 72u, "Public profile ABI changed");
#else
#define JOINT_STREAM_BUILD 0
_Static_assert(sizeof(struct taau_native_dma_profile) == 48u, "Legacy profile ABI changed");
#endif
_Static_assert(sizeof(struct gowin_native_dma_caps) == 16u, "Caps ABI changed");
_Static_assert(sizeof(struct gowin_native_dma_c2h_submit_status) == 56u, "Joint ABI changed");
_Static_assert(offsetof(struct gowin_native_dma_c2h_submit_status, status) == 32u, "Status offset");
_Static_assert(offsetof(struct gowin_native_dma_c2h_submit_status, remaining_ns) == 48u, "Budget offset");
_Static_assert(_IOC_NR(GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) == 0x2eu, "Caps number");
_Static_assert(_IOC_NR(GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS) == 0x2fu, "Joint number");

enum caps_fault { CAPS_VALID, CAPS_UNSUPPORTED, CAPS_IO_ERROR, CAPS_VERSION,
    CAPS_FEATURE_MISSING, CAPS_FEATURE_EXTRA, CAPS_LIMIT, CAPS_RESERVED, CAPS_BASE_MISSING };
enum joint_fault { JOINT_GOOD, JOINT_BUSY, JOINT_INCOMPLETE, JOINT_STILL_BUSY, JOINT_LATE_LAST,
    JOINT_SOURCE_GUARD, JOINT_PREFIX_GUARD, JOINT_SUFFIX_GUARD, JOINT_BAD_CRC,
    JOINT_MUTATED_OUTPUT, JOINT_H2C_ALL_ONES, JOINT_C2H_ALL_ONES,
    JOINT_COPY_ERROR, JOINT_SIGNAL, JOINT_UNSUPPORTED_AFTER_SUBMIT,
    JOINT_IO_ERROR, JOINT_TIMEOUT, JOINT_CLOCK_BACKWARD,
    JOINT_CLOCK_NEGATIVE, JOINT_CLOCK_DEADLINE, JOINT_HOT_IO_ERROR,
    JOINT_HOT_ALL_ONES, JOINT_HOT_MUTATED, JOINT_HOT_GUARD,
    JOINT_HOT_CLOCK_BACKWARD, JOINT_HOT_CLOCK_DEADLINE };

struct joint_model {
    struct model base;
    enum caps_fault caps_fault;
    enum joint_fault fault;
    unsigned queries, joint_calls, pairs, accepts, pauses, first_pause_pairs, output_field;
    unsigned clocks;
    int64_t start_clock, injected_clock;
    bool inject_clock, restore_last, delayed_h2c;
    unsigned char saved_last;
};

static int pair(struct joint_model *joint, int fd, struct gowin_native_dma_status *result)
{
    CHECK(result->version == 1u && !result->h2c_status && !result->c2h_status && !result->reserved);
    struct gowin_iotcl_param word = {.bar_idx=0, .bar_type=2, .bar_offset=0x114};
    if (model_register_ioctl(&joint->base, fd, GOWIN_BAR_READ_DWORD, &word)) return -1;
    result->h2c_status = word.bar_dword;
    word.bar_offset = 0x214;
    if (model_register_ioctl(&joint->base, fd, GOWIN_BAR_READ_DWORD, &word)) return -1;
    result->c2h_status = word.bar_dword;
    return 0;
}

static void mutate_output(struct gowin_native_dma_c2h_submit_status *result, unsigned field)
{
    switch (field) {
    case 0: ++result->submit.version; break;
    case 1: result->submit.channel = 0; break;
    case 2: result->submit.address ^= 32u; break;
    case 3: result->submit.bytes -= 32u; break;
    case 4: result->submit.tag ^= 1u; break;
    case 5: result->submit.status = 1; break;
    case 6: result->submit.flags = 1; break;
    case 7: ++result->status.version; break;
    case 8: result->status.reserved = 1; break;
    case 9: --result->remaining_ns; break;
    default: CHECK(false);
    }
}

static int joint_ioctl(void *opaque, int fd, unsigned long command, void *argument)
{
    struct joint_model *joint = opaque;
    struct model *base = &joint->base;
    if (command == GOWIN_NATIVE_DMA_CAPS) {
        ++base->ioctl_calls;
        struct gowin_native_dma_caps *caps = argument;
        CHECK(!caps->version && !caps->features && !caps->max_bytes && !caps->reserved);
        *caps = (struct gowin_native_dma_caps){1,
            joint->caps_fault == CAPS_BASE_MISSING ? GOWIN_NATIVE_DMA_F_SUBMIT :
                GOWIN_NATIVE_DMA_F_SUBMIT | GOWIN_NATIVE_DMA_F_STATUS_PAIR,
            GOWIN_NATIVE_DMA_MAX_BYTES, 0};
        return 0;
    }
    if (command == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        ++base->ioctl_calls;
        ++joint->queries;
        for (unsigned i=0; i<32u; ++i) CHECK(!((unsigned char *)argument)[i]);
        if (joint->caps_fault == CAPS_UNSUPPORTED || joint->caps_fault == CAPS_IO_ERROR) {
            errno = joint->caps_fault == CAPS_UNSUPPORTED ? ENOTTY : EIO;
            return -1;
        }
        struct gowin_native_dma_caps *caps = argument;
        *caps = (struct gowin_native_dma_caps){1, GOWIN_NATIVE_DMA_F_C2H_SUBMIT_STATUS, 3072, 0};
        if (joint->caps_fault == CAPS_VERSION) ++caps->version;
        if (joint->caps_fault == CAPS_FEATURE_MISSING) caps->features = 0;
        if (joint->caps_fault == CAPS_FEATURE_EXTRA) caps->features |= GOWIN_NATIVE_DMA_F_SUBMIT;
        if (joint->caps_fault == CAPS_LIMIT) caps->max_bytes = 32;
        if (joint->caps_fault == CAPS_RESERVED) caps->reserved = 1;
        return 0;
    }
    if (command == GOWIN_NATIVE_DMA_STATUS_PAIR) {
        ++base->ioctl_calls;
        ++joint->pairs;
        if (joint->joint_calls && joint->pairs==1u && joint->fault==JOINT_HOT_IO_ERROR) {
            errno=EIO;
            return -1;
        }
        const int ret=pair(joint, fd, argument);
        if (ret) return ret;
        struct gowin_native_dma_status *result=argument;
        if (!joint->joint_calls && joint->pairs==1u && joint->fault==JOINT_BUSY)
            result->c2h_status=UINT32_C(0x40000000);
        if (joint->joint_calls && joint->pairs==1u) {
            if (joint->fault==JOINT_HOT_ALL_ONES) result->c2h_status=UINT32_MAX;
            if (joint->fault==JOINT_HOT_MUTATED) ++result->version;
            if (joint->fault==JOINT_HOT_GUARD) base->host[1][OFFSET-1u]^=1u;
            if (joint->fault==JOINT_HOT_CLOCK_BACKWARD || joint->fault==JOINT_HOT_CLOCK_DEADLINE) {
                joint->inject_clock=true;
                joint->injected_clock=joint->fault==JOINT_HOT_CLOCK_BACKWARD ?
                    joint->start_clock-1 : base->now+INT64_C(10000000);
            }
        }
        return 0;
    }
    if (command != GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS)
        return model_ioctl(base, fd, command, argument);

    ++base->ioctl_calls;
    ++joint->joint_calls;
    struct gowin_native_dma_c2h_submit_status *result = argument;
    const struct gowin_native_dma_submit *submit = &result->submit;
    CHECK(submit->version == 1u && submit->channel == 1u);
    CHECK(submit->address == base->dma[1] + OFFSET && submit->tag >= 16u && submit->tag <= 31u);
    CHECK(submit->bytes >= 32u && submit->bytes <= 3072u && !(submit->bytes & 31u));
    CHECK(!submit->flags && !submit->status && result->status.version == 1u);
    CHECK(!result->status.reserved && !result->status.h2c_status && !result->status.c2h_status);
    CHECK(result->remaining_ns && result->remaining_ns <= GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_MAX_NS);
    const int64_t deadline = base->now + (int64_t)result->remaining_ns;
    const uint32_t values[] = {(uint32_t)submit->address, (uint32_t)(submit->address >> 32),
                               submit->bytes / 4u, submit->tag};
    for (unsigned i=0; i<4u; ++i) {
        struct gowin_iotcl_param word = {.bar_idx=0, .bar_type=2,
            .bar_offset=0x200u+i*4u, .bar_dword=values[i]};
        CHECK(!model_register_ioctl(base, fd, GOWIN_BAR_WRITE_DWORD, &word));
    }
    if (joint->fault == JOINT_INCOMPLETE) base->c2h_at = base->now + 5*TICK_NS;
    if (joint->fault == JOINT_STILL_BUSY) base->c2h_at = base->now + 20*TICK_NS;
    CHECK(!pair(joint, fd, &result->status));
    if (joint->fault == JOINT_BUSY || joint->fault >= JOINT_HOT_IO_ERROR)
        result->status.c2h_status = UINT32_C(0x40000000);
    if (joint->fault == JOINT_INCOMPLETE) result->status.c2h_status = IDLE;
    const size_t last = OFFSET + submit->bytes - 1u;
    if (joint->fault == JOINT_LATE_LAST) {
        joint->saved_last = base->host[1][last];
        base->host[1][last] ^= 1u;
        joint->restore_last = true;
    }
    if (joint->fault == JOINT_SOURCE_GUARD) base->host[0][0] ^= 1u;
    if (joint->fault == JOINT_PREFIX_GUARD) base->host[1][OFFSET-1u] ^= 1u;
    if (joint->fault == JOINT_SUFFIX_GUARD) base->host[1][OFFSET+submit->bytes] ^= 1u;
    if (joint->fault == JOINT_BAD_CRC) base->host[1][last] ^= 1u;
    if (joint->fault == JOINT_MUTATED_OUTPUT) mutate_output(result, joint->output_field);
    if (joint->fault == JOINT_H2C_ALL_ONES) result->status.h2c_status = UINT32_MAX;
    if (joint->fault == JOINT_C2H_ALL_ONES) result->status.c2h_status = UINT32_MAX;
    if (joint->fault == JOINT_CLOCK_BACKWARD || joint->fault == JOINT_CLOCK_NEGATIVE ||
        joint->fault == JOINT_CLOCK_DEADLINE) {
        joint->inject_clock = true;
        joint->injected_clock = joint->fault == JOINT_CLOCK_BACKWARD ? joint->start_clock-1 :
            joint->fault == JOINT_CLOCK_NEGATIVE ? INT64_MIN : deadline;
    }
    const int error = joint->fault == JOINT_COPY_ERROR ? EFAULT :
        joint->fault == JOINT_SIGNAL ? EINTR : joint->fault == JOINT_UNSUPPORTED_AFTER_SUBMIT ? ENOTTY :
        joint->fault == JOINT_IO_ERROR ? EIO : joint->fault == JOINT_TIMEOUT ? ETIMEDOUT : 0;
    if (error) { errno=error; return -1; }
    return 0;
}

static int64_t joint_now(void *opaque)
{
    struct joint_model *joint = opaque;
    if (joint->inject_clock) {
        joint->inject_clock = false;
        return joint->injected_clock;
    }
    const int64_t result = model_now(&joint->base);
    if (!joint->clocks++) joint->start_clock = result;
    return result;
}

static int joint_pause(void *opaque)
{
    struct joint_model *joint = opaque;
    if (!joint->pauses) joint->first_pause_pairs=joint->pairs;
    ++joint->pauses;
    const int result = model_pause(&joint->base);
    if (joint->restore_last) {
        const size_t last = OFFSET + joint->base.descriptor[1][2]*4u - 1u;
        joint->base.host[1][last] = joint->saved_last;
        joint->restore_last = false;
    }
    return result;
}

static int open_joint(struct joint_model *joint, struct taau_native_dma **dma)
{
    joint->base.batch = true;
    joint->base.immediate = !joint->delayed_h2c;
    joint->base.tail_ns = 40;
    joint->base.ordered_flush = true;
    joint->base.native_max_bytes = 3072;
    joint->base.dma[0] = UINT64_C(0x100000000);
    joint->base.dma[1] = UINT64_C(0x100004000);
    const struct taau_native_dma_io io = {joint, model_open, model_close, model_stat,
        joint_ioctl, model_map, model_unmap, joint_now, joint_pause};
    return taau_native_dma_open_with_io(dma, "/dev/model-independent-native", 10, &io);
}

struct acceptance {
    const unsigned char *expected;
    size_t bytes;
    unsigned calls;
    bool crc;
};
static int accept_joint(void *opaque, const unsigned char *packet, size_t bytes)
{
    struct acceptance *accept = opaque;
    ++accept->calls;
    CHECK(bytes == accept->bytes);
    if (accept->crc && !taau_mb_valid_reply(packet, bytes)) return 0;
    return !memcmp(accept->expected, packet, bytes);
}

static void packet(unsigned char *bytes, size_t count, bool crc)
{
    for (size_t i=0; i<count; ++i) bytes[i]=(unsigned char)(i*11u+9u);
    if (crc) {
        memset(bytes, 0, 64);
        taau_mb_put(bytes, 0, TAAU_MAILBOX_REPLY);
        taau_mb_put(bytes, 1, TAAU_MAILBOX_VERSION<<16|TAAU_MB_WRITE);
        taau_mb_put(bytes, 2, 1);
        taau_mb_put(bytes, 4, 2);
        taau_mb_put(bytes, 6, TAAU_MB_DONE);
        taau_mb_put(bytes, 7, TAAU_MAILBOX_PAYLOAD);
        taau_mb_seal(bytes);
    }
}

static void transfer_case(size_t bytes, enum joint_fault fault, unsigned field, bool echo, bool unsupported)
{
    struct joint_model joint = {.fault=fault, .output_field=field,
                                .caps_fault=unsupported?CAPS_UNSUPPORTED:CAPS_VALID};
    struct taau_native_dma *dma = NULL;
    CHECK(!open_joint(&joint, &dma));
    const bool eligible = JOINT_STREAM_BUILD && !unsupported && bytes<=3072u;
    CHECK(dma->c2h_submit_status == (JOINT_STREAM_BUILD && !unsupported));
    unsigned char expected[TAAU_NATIVE_DMA_MAX_BYTES], output[TAAU_NATIVE_DMA_MAX_BYTES];
    const bool crc = bytes == TAAU_MAILBOX_BYTES && !echo;
    packet(expected, bytes, crc);
    for (size_t i=0; i<bytes; ++i) joint.base.card[OFFSET+i]=(unsigned char)(expected[i]^255u);
    memset(output, 0x37, sizeof output);
    struct acceptance accept = {expected, bytes, 0, crc};
    taau_native_dma_profile_begin(dma);
    const int result = echo ? taau_native_dma_echo(dma, expected, bytes) :
        taau_native_dma_receive(dma, output, bytes, accept_joint, &accept);
    const int error = errno;
    struct taau_native_dma_profile profile;
    taau_native_dma_profile_end(dma, &profile);
    const bool success = fault==JOINT_GOOD || fault==JOINT_BUSY || fault==JOINT_STILL_BUSY ||
                         fault==JOINT_INCOMPLETE || fault==JOINT_LATE_LAST;
    CHECK(joint.base.doorbells[0]==(echo?1u:0u) && joint.base.doorbells[1]==1u);
    CHECK(joint.joint_calls==(eligible?1u:0u));
    if (success) {
        CHECK(result==0 && !dma->fault);
        if (!echo) CHECK(!memcmp(output,expected,bytes));
        CHECK(!joint.base.aborts && !joint.base.early_c2h);
        if (fault==JOINT_BUSY || fault==JOINT_INCOMPLETE) {
            CHECK(joint.pairs==(eligible?1u:2u) && joint.pauses==(eligible?0u:1u));
            CHECK(accept.calls==2u);
        }
        if (fault==JOINT_STILL_BUSY || fault==JOINT_LATE_LAST) {
            CHECK(joint.pauses>=1u && joint.pairs>=2u && accept.calls>=3u);
            CHECK(joint.first_pause_pairs==1u);
        }
        if (fault==JOINT_GOOD && !echo && bytes<=3072u) {
            CHECK(profile.ioctls==(eligible?1u:2u));
            CHECK(profile.descriptor_submits==1u && profile.status_pairs==(eligible?0u:1u));
        }
        CHECK(!taau_native_dma_close(dma));
        CHECK(joint.base.quiesces==1u && joint.base.releases==2u);
    } else {
        const int expected_error = fault==JOINT_SOURCE_GUARD || fault==JOINT_PREFIX_GUARD ||
            fault==JOINT_SUFFIX_GUARD || fault==JOINT_HOT_GUARD ? EOVERFLOW :
            fault==JOINT_MUTATED_OUTPUT || fault==JOINT_HOT_MUTATED ? EPROTO :
            fault==JOINT_COPY_ERROR ? EFAULT :
            fault==JOINT_SIGNAL ? EINTR : fault==JOINT_UNSUPPORTED_AFTER_SUBMIT ? ENOTTY :
            fault==JOINT_BAD_CRC || fault==JOINT_TIMEOUT || fault==JOINT_CLOCK_DEADLINE ||
            fault==JOINT_HOT_CLOCK_DEADLINE ? ETIMEDOUT : EIO;
        CHECK(result==-1 && error==expected_error && joint.base.aborts==1u);
        if (fault>=JOINT_HOT_IO_ERROR) CHECK(joint.pairs==1u && !joint.pauses);
        for (size_t i=0; i<sizeof output; ++i) CHECK(output[i]==0x37);
        const unsigned calls=joint.base.ioctl_calls;
        CHECK(taau_native_dma_receive(dma,output,bytes,accept_joint,&accept)==-1 && errno==expected_error);
        CHECK(joint.base.ioctl_calls==calls && joint.base.doorbells[1]==1u);
        CHECK(taau_native_dma_close(dma)==-1 && errno==expected_error);
        CHECK(joint.base.aborts==1u && !joint.base.quiesces && !joint.base.releases);
    }
    CHECK(joint.base.maps==2u && joint.base.unmaps==2u && joint.base.closes==1u);
    CHECK(!joint.base.post_abort_reads);
}

static void ordered_echo(void)
{
    struct joint_model joint = {.delayed_h2c=true};
    joint.base.inject=POSTED_ACCEPTANCE;
    struct taau_native_dma *dma=NULL;
    CHECK(!open_joint(&joint,&dma));
    unsigned char request[3072];
    packet(request,sizeof request,false);
    CHECK(!taau_native_dma_echo(dma,request,sizeof request));
    CHECK(joint.base.doorbells[0]==1u && joint.base.doorbells[1]==1u);
    CHECK(joint.base.pre_c2h_idle_reads>=2u && !joint.base.early_c2h);
    CHECK(joint.base.ordered_acceptance_flushes==1u && joint.base.ram_written);
    CHECK(joint.joint_calls==(JOINT_STREAM_BUILD?1u:0u));
    CHECK(!taau_native_dma_close(dma));
}

static void invalid_transfers(void)
{
    struct joint_model joint = {0};
    struct taau_native_dma *dma=NULL;
    CHECK(!open_joint(&joint,&dma));
    unsigned char output[32]={0},expected[32]={0};
    struct acceptance accept={expected,sizeof expected,0,false};
    const size_t invalid[]={0,1,31,33,TAAU_NATIVE_DMA_MAX_BYTES+1u};
    const unsigned calls=joint.base.ioctl_calls;
    for (size_t i=0; i<sizeof invalid/sizeof invalid[0]; ++i) {
        CHECK(taau_native_dma_receive(dma,output,invalid[i],accept_joint,&accept)==-1 && errno==EINVAL);
        CHECK(taau_native_dma_echo(dma,expected,invalid[i])==-1 && errno==EINVAL);
    }
    CHECK(!joint.joint_calls && joint.base.ioctl_calls==calls && !dma->fault);
    CHECK(!taau_native_dma_close(dma));
}

static void discovery_case(enum caps_fault fault)
{
    struct joint_model joint = {.caps_fault=fault};
    struct taau_native_dma *dma = NULL;
    const int result=open_joint(&joint,&dma);
    CHECK(joint.queries==(JOINT_STREAM_BUILD?1u:0u));
    const bool valid = !JOINT_STREAM_BUILD || fault==CAPS_VALID || fault==CAPS_UNSUPPORTED;
    if (valid) {
        CHECK(result==0 && dma);
        CHECK(dma->c2h_submit_status==(JOINT_STREAM_BUILD && fault==CAPS_VALID));
        CHECK(!taau_native_dma_close(dma));
    } else {
        CHECK(result==-1 && !dma && errno==(fault==CAPS_IO_ERROR?EIO:EPROTO));
        CHECK(!joint.base.maps && !joint.base.doorbells[0] && !joint.base.doorbells[1]);
    }
    CHECK(joint.base.closes==1u && !joint.base.aborts && !joint.joint_calls);
}

static void pre_submit_clock(bool deadline)
{
    struct joint_model joint = {0};
    struct taau_native_dma *dma=NULL;
    CHECK(!open_joint(&joint,&dma));
    const int64_t start=joint.base.now;
    joint.inject_clock=true;
    joint.injected_clock=deadline?start+1:start-1;
    uint32_t h2c=0,c2h=0;
    CHECK(submit_c2h_status(dma,3072,start,start+1,&h2c,&c2h)==-1);
    CHECK(errno==(deadline?ETIMEDOUT:EIO));
    CHECK(!joint.joint_calls && !joint.base.doorbells[1] && !joint.base.aborts);
    CHECK(taau_native_dma_close(dma)==-1);
    CHECK(joint.base.quiesces==1u && joint.base.releases==2u);
}

int main(void)
{
    for (unsigned fault=CAPS_VALID; fault<=CAPS_BASE_MISSING; ++fault)
        discovery_case((enum caps_fault)fault);
    const size_t sizes[]={32,64,96,1024,3072,8192};
    for (size_t i=0; i<sizeof sizes/sizeof sizes[0]; ++i) {
        transfer_case(sizes[i],JOINT_GOOD,0,false,false);
        transfer_case(sizes[i],JOINT_GOOD,0,false,true);
        transfer_case(sizes[i],JOINT_GOOD,0,true,false);
    }
    ordered_echo(); invalid_transfers();
    transfer_case(3072,JOINT_BUSY,0,false,true);
    if (JOINT_STREAM_BUILD) {
        for (unsigned fault=JOINT_BUSY; fault<=JOINT_HOT_CLOCK_DEADLINE; ++fault) {
            if (fault==JOINT_MUTATED_OUTPUT) {
                for (unsigned field=0; field<10u; ++field)
                    transfer_case(3072,(enum joint_fault)fault,field,false,false);
            } else transfer_case(3072,(enum joint_fault)fault,0,false,false);
        }
        pre_submit_clock(false); pre_submit_clock(true);
    }
    printf("{\"result\":\"pass\",\"checks\":%u,\"stream_build\":%s,\"hardware_executed\":false}\n",
           checks,JOINT_STREAM_BUILD?"true":"false");
    return 0;
}
