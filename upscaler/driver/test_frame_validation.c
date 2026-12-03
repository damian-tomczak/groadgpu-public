/* SPDX-License-Identifier: GPL-2.0 */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "taau_frame_validate.h"
static unsigned checks;
#define CHECK(x) do { ++checks; assert(x); } while (0)
static struct taau_frame_config config(void)
{
    struct taau_frame_config c={.abi_version=1,.banks={
        {0x400000,2560,0x100000},{0x600000,2560,0x100000},{0x800000,10240,0x800000},
        {0x1100000,10240,0x800000},{0x1a00000,5120,0x400000},{0x1f00000,5120,0x400000}}};
    return c;
}
static struct taau_frame_exec frame(void)
{
    struct taau_frame_exec e={.abi_version=1,.frame={
        .flags=46,.frame_id=UINT64_C(0x1234567800000064),.previous_frame_id=UINT64_C(0xdeadbeef00000063),
        .input_width=TAAU_INPUT_WIDTH,.input_height=TAAU_INPUT_HEIGHT,
        .output_width=TAAU_OUTPUT_WIDTH,.output_height=TAAU_OUTPUT_HEIGHT,
        .jitter_x=1234,.jitter_y=-2345,.previous_jitter_x=-4567,.previous_jitter_y=5678,
        .history_weight=224,.depth_threshold=16384,.color_base=0x1000,.color_stride=2560,
        .motion_base=0x100000,.motion_stride=2560,.reactive_base=0x200000,.reactive_stride=640}};
    return e;
}
int main(void)
{
    struct taau_frame_config c=config(), bad;
    struct taau_frame_exec e=frame(), x;
    const __u32 memory=64u*1024u*1024u;
    __u32 words[21];
    const __u32 expected[21]={46,0x64,0x12345678,0x63,0xdeadbeef,640,360,1280,720,
        1234,(uint32_t)-2345,(uint32_t)-4567,5678,224,16384,0x1000,2560,0x100000,2560,0x200000,640};
    CHECK(taau_frame_config_valid(&c,memory));CHECK(taau_frame_exec_valid(&e,&c,memory,0,0));
    taau_frame_pack(words,&e.frame);
    for(unsigned i=0;i<21;i++)CHECK(words[i]==expected[i]);
    for(unsigned i=0;i<6;i++) {
        for(unsigned bit=0;bit<5;bit++) {
            bad=c;bad.banks[i].base^=1u<<bit;CHECK(!taau_frame_config_valid(&bad,memory));
            bad=c;bad.banks[i].capacity^=1u<<bit;CHECK(!taau_frame_config_valid(&bad,memory));
        }
        for(unsigned bit=0;bit<3;bit++) {
            bad=c;bad.banks[i].stride^=1u<<bit;CHECK(!taau_frame_config_valid(&bad,memory));
        }
        bad=c;bad.banks[i].stride=0;CHECK(!taau_frame_config_valid(&bad,memory));
        bad=c;bad.banks[i].capacity=0;CHECK(!taau_frame_config_valid(&bad,memory));
        bad=c;bad.banks[i].base=0xffffffe0;CHECK(!taau_frame_config_valid(&bad,memory));
        bad=c;bad.banks[i].capacity=0xffffffe0;CHECK(!taau_frame_config_valid(&bad,memory));
        bad=c;bad.banks[i].stride=bad.banks[i].capacity+8;CHECK(!taau_frame_config_valid(&bad,memory));
        for(unsigned j=0;j<i;j++) {
            bad=c;bad.banks[i].base=c.banks[j].base;CHECK(!taau_frame_config_valid(&bad,memory));
        }
    }
    bad=c;bad.banks[5].base=memory-bad.banks[5].capacity;CHECK(taau_frame_config_valid(&bad,memory));
    bad.banks[5].base+=32;CHECK(!taau_frame_config_valid(&bad,memory));
    bad=c;bad.abi_version=2;CHECK(!taau_frame_config_valid(&bad,memory));
    bad=c;bad.reserved=1;CHECK(!taau_frame_config_valid(&bad,memory));
    CHECK(!taau_frame_config_valid(&c,0));
    for(unsigned which=0;which<39;which++) {
        x=e;
        switch(which) {
        case 0:x.frame.flags|=64;break;
        case 1:x.frame.input_width=0;break;
        case 2:x.frame.input_height=8193;break;
        case 3:x.frame.output_width=0x10011;break;
        case 4:x.frame.input_width=8192;x.frame.input_height=1024;break;
        case 5:x.frame.jitter_x=65537;break;
        case 6:x.frame.jitter_y=-65537;break;
        case 7:x.frame.previous_jitter_x=65537;break;
        case 8:x.frame.previous_jitter_y=-65537;break;
        case 9:x.frame.history_weight=257;break;
        case 10:x.frame.flags|=TAAU_FRAME_FLAG_STATIC;break;
        case 11:x.frame.flags&=~TAAU_FRAME_FLAG_DEPTH;break;
        case 12:x.frame.flags&=~TAAU_FRAME_FLAG_MOTION;x.frame.motion_base=x.frame.motion_stride=0;break;
        case 13:x.frame.color_base+=4;break;
        case 14:x.frame.color_stride=28;break;
        case 15:x.frame.color_stride=24;break;
        case 16:x.frame.color_base=0xfffffff8;break;
        case 17:x.frame.color_base=c.banks[0].base+128;break;
        case 18:x.frame.flags&=~TAAU_FRAME_FLAG_REACTIVE;break;
        case 19:x.frame.flags=52;x.frame.reactive_base=x.frame.reactive_stride=0;break;
        case 20:x.frame.output_height=65;break;
        case 21:x.frame.color_stride=0xfffffff8;break;
        case 22:x.frame.reactive_base=c.banks[5].base+c.banks[5].capacity-8;break;
        case 23:x.frame.reserved=1;break;
        case 24:x.reserved=1;break;
        case 25:x.abi_version=2;break;
        case 26:x.sequence=1;break;
        case 27:x.output_base=1;break;
        case 28:x.output_stride=1;break;
        case 29:x.output_bytes=1;break;
        case 30:x.pixels=1;break;
        case 31:x.bank_flags=1;break;
        case 32:x.frame.input_height=0;break;
        case 33:x.frame.output_height=0;break;
        case 34:x.frame.output_width=0;break;
        case 35:x.frame.output_width=8192;x.frame.output_height=1024;break;
        case 36:x.frame.motion_stride=0;break;
        case 37:x.frame.reactive_stride=0;break;
        case 38:x.frame.input_width=UINT32_MAX;x.frame.input_height=UINT32_MAX;break;
        }
        CHECK(!taau_frame_exec_valid(&x,&c,memory,0,0));
    }
    for(unsigned bit=6;bit<32;bit++) {
        x=e;x.frame.flags^=1u<<bit;CHECK(!taau_frame_exec_valid(&x,&c,memory,0,0));
    }
    x=e;x.frame.jitter_x=-65536;x.frame.jitter_y=65536;
    x.frame.previous_jitter_x=65536;x.frame.previous_jitter_y=-65536;x.frame.history_weight=256;
    CHECK(taau_frame_exec_valid(&x,&c,memory,0,0));
    x.frame.history_weight=0;x.frame.depth_threshold=UINT32_MAX;CHECK(taau_frame_exec_valid(&x,&c,memory,0,0));
    x=e;x.frame.flags=52;x.frame.motion_base=x.frame.motion_stride=x.frame.reactive_base=x.frame.reactive_stride=0;
    CHECK(taau_frame_exec_valid(&x,&c,memory,0,0));
    x.frame.flags=0;CHECK(taau_frame_exec_valid(&x,&c,memory,0,0));
    CHECK(taau_frame_exec_valid(&e,&c,memory,1,e.frame.frame_id-1));
    CHECK(!taau_frame_exec_valid(&e,&c,memory,1,e.frame.frame_id));
    CHECK(!taau_frame_exec_valid(&e,&c,memory,1,e.frame.frame_id+1));
    x=e;x.frame.frame_id=UINT64_MAX;CHECK(taau_frame_exec_valid(&x,&c,memory,1,UINT64_MAX-1));
    x.frame.frame_id=0;CHECK(!taau_frame_exec_valid(&x,&c,memory,1,UINT64_MAX));
    CHECK(taau_frame_exec_valid(&x,&c,memory,0,0));
    {
        struct taau_frame_config large={.abi_version=1,.banks={
            {0x02000000,32768,0x01000000},{0x03000000,32768,0x01000000},
            {0x04000000,65536,0x02000000},{0x06000000,65536,0x02000000},
            {0x08000000,32768,0x01000000},{0x09000000,32768,0x01000000}}};
        x=e;x.frame.flags=52;x.frame.input_width=x.frame.output_width=8192;
        x.frame.input_height=x.frame.output_height=512;x.frame.color_base=0;x.frame.color_stride=32768;
        x.frame.motion_base=x.frame.motion_stride=x.frame.reactive_base=x.frame.reactive_stride=0;
        CHECK(!taau_frame_exec_valid(&x,&large,0x10000000,0,0));
        x.frame.input_height=513;CHECK(!taau_frame_exec_valid(&x,&large,0x10000000,0,0));
        x.frame.input_width=x.frame.output_width=512;x.frame.input_height=x.frame.output_height=8192;
        x.frame.color_stride=2048;
        for(unsigned i=0;i<6;i++)large.banks[i].stride=(i==2||i==3)?4096:2048;
        CHECK(!taau_frame_exec_valid(&x,&large,0x10000000,0,0));
    }
    /* Only HD survives even when all buffers could hold another geometry. */
    for(unsigned field=0;field<4;field++) {
        for(unsigned which=0;which<3;which++) {
            x=e;
            __u32 *dimensions[4]={&x.frame.input_width,&x.frame.input_height,
                                 &x.frame.output_width,&x.frame.output_height};
            *dimensions[field]+=which==0?1u:(which==1?(__u32)-1:65536u);
            CHECK(!taau_frame_exec_valid(&x,&c,memory,0,0));
        }
    }
    x=e;x.frame.output_width=1600;x.frame.output_height=900;
    CHECK(!taau_frame_exec_valid(&x,&c,memory,0,0));
    // Exact adjacency is permitted, any overlap of protected capacity is not.
    for(unsigned next=0;next<2;next++)for(unsigned retained=0;retained<2;retained++) {
        for(unsigned b=0;b<6;b++) {
            int allowed=b<2&&(!retained||b==next);
            CHECK(taau_frame_write_allowed(&c,retained,next,c.banks[b].base,32,memory)==allowed);
            CHECK(taau_frame_write_allowed(&c,retained,next,c.banks[b].base-16,32,memory)==allowed);
            CHECK(taau_frame_write_allowed(&c,retained,next,c.banks[b].base+c.banks[b].capacity-16,32,memory)==allowed);
            CHECK(taau_frame_write_allowed(&c,retained,next,c.banks[b].base-32,32,memory));
            CHECK(taau_frame_write_allowed(&c,retained,next,c.banks[b].base+c.banks[b].capacity,32,memory));
        }
    }
    CHECK(taau_frame_write_allowed(&c,1,1,memory-32,32,memory));
    CHECK(!taau_frame_write_allowed(&c,1,1,memory-32,33,memory));
    CHECK(!taau_frame_write_allowed(&c,1,1,0xffffffe0,64,memory));
    CHECK(!taau_frame_write_allowed(&c,1,1,0,0,memory));
    CHECK(!taau_frame_write_allowed(&c,1,2,0,32,memory));
    printf("PASS frame validation checks=%u\n",checks);
    return 0;
}
