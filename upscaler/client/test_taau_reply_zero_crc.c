/* Independent CPU-only zero-payload reply validation regression. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "taau_native_mailbox.h"
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

static unsigned checks;
static uint32_t random_state=UINT32_C(0x729413ad);
#define CHECK(value) do { ++checks; if (!(value)) { \
    fprintf(stderr,"check failed at line %u\n",(unsigned)__LINE__);exit(1); \
} } while (0)

static uint32_t next_random(void)
{
    random_state^=random_state<<13;
    random_state^=random_state>>17;
    random_state^=random_state<<5;
    return random_state;
}

/* Polynomial oracle has no production lookup tables or CRC helpers. */
static uint32_t reference_byte(uint32_t state,unsigned char byte)
{
    state^=byte;
    for(unsigned bit=0;bit<8u;++bit)
        state=(state>>1)^((state&1u)?UINT32_C(0xedb88320):0u);
    return state;
}

static uint32_t reference_zero_payload(uint32_t state)
{
    for(unsigned byte=0;byte<TAAU_MAILBOX_PAYLOAD;++byte)
        state=reference_byte(state,0);
    return state;
}

static uint32_t reference_crc(const unsigned char *packet)
{
    uint32_t state=UINT32_MAX;
    for(size_t i=0;i<TAAU_MAILBOX_BYTES;++i)
        state=reference_byte(state,i>=56u && i<60u?0:packet[i]);
    return state^UINT32_MAX;
}

static int reference_valid(const unsigned char *p,size_t bytes)
{
    if(bytes!=TAAU_MAILBOX_BYTES || taau_mb_get(p,0)!=TAAU_MAILBOX_REPLY ||
       (taau_mb_get(p,1)>>16)!=TAAU_MAILBOX_VERSION || taau_mb_get(p,15) ||
       taau_mb_get(p,7)>TAAU_MAILBOX_PAYLOAD)return 0;
    if(taau_mb_get(p,14)!=reference_crc(p))return 0;
    for(size_t i=TAAU_MAILBOX_HEADER+taau_mb_get(p,7);i<bytes;++i)
        if(p[i])return 0;
    return 1;
}

static void check_reply(const unsigned char *packet)
{
    unsigned char before[TAAU_MAILBOX_BYTES];
    memcpy(before,packet,sizeof before);
    const int expected=reference_valid(packet,sizeof before);
    errno=EDOM;
    CHECK(taau_mb_valid_reply(packet,sizeof before)==expected);
    CHECK(errno==EDOM);
    CHECK(!memcmp(before,packet,sizeof before));
    if(!taau_mb_get(packet,7))
        CHECK(taau_mb_zero_payload_crc(packet)==reference_crc(packet));
}

static void make_reply(unsigned char *packet,unsigned payload)
{
    memset(packet,0,TAAU_MAILBOX_BYTES);
    for(unsigned word=0;word<15u;++word)taau_mb_put(packet,word,next_random());
    taau_mb_put(packet,0,TAAU_MAILBOX_REPLY);
    taau_mb_put(packet,1,TAAU_MAILBOX_VERSION<<16|TAAU_MB_WRITE);
    taau_mb_put(packet,6,TAAU_MB_DONE);
    taau_mb_put(packet,7,payload);
    for(unsigned i=0;i<payload;++i)
        packet[TAAU_MAILBOX_HEADER+i]=(unsigned char)next_random();
    taau_mb_put(packet,14,reference_crc(packet));
}

static void raw_state_vectors(int print_vectors)
{
    /* Single-nibble inputs select every one of the 128 table entries. */
    uint32_t states[8u*16u+32u+514u];
    unsigned count=0;
    for(unsigned position=0;position<8u;++position)
        for(unsigned nibble=0;nibble<16u;++nibble)
            states[count++]=(uint32_t)nibble<<(4u*position);
    for(unsigned bit=0;bit<32u;++bit)states[count++]=UINT32_C(1)<<bit;
    states[count++]=0;
    states[count++]=UINT32_MAX;
    for(unsigned i=0;i<512u;++i)states[count++]=next_random();
    CHECK(count==sizeof states/sizeof states[0]);
    for(unsigned i=0;i<count;++i){
        const uint32_t actual=taau_mb_crc_append_zero_payload(states[i]);
        CHECK(actual==reference_zero_payload(states[i]));
        if(print_vectors)
            printf("{\"state\":%" PRIu32 ",\"zero_bytes\":%u,\"actual\":%" PRIu32 "}\n",
                   states[i],TAAU_MAILBOX_PAYLOAD,actual);
    }
}

static void alignment_and_headers(void)
{
    unsigned char storage[TAAU_MAILBOX_BYTES+64u];
    for(unsigned alignment=0;alignment<64u;++alignment){
        unsigned char *packet=storage+alignment;
        for(unsigned iteration=0;iteration<8u;++iteration){
            make_reply(packet,0);
            CHECK(taau_mb_valid_reply(packet,TAAU_MAILBOX_BYTES));
            check_reply(packet);
        }
    }
    unsigned char packet[TAAU_MAILBOX_BYTES];
    make_reply(packet,0);
    for(unsigned byte=0;byte<TAAU_MAILBOX_HEADER;++byte){
        for(unsigned bit=0;bit<8u;++bit){
            unsigned char changed[TAAU_MAILBOX_BYTES];
            memcpy(changed,packet,sizeof changed);
            changed[byte]^=(unsigned char)(1u<<bit);
            CHECK(!taau_mb_valid_reply(changed,sizeof changed));
            check_reply(changed);
            /* Resealed metadata keeps exactly the original admission rules. */
            taau_mb_put(changed,14,reference_crc(changed));
            check_reply(changed);
        }
    }
    const unsigned statuses[]={TAAU_MB_BUSY,TAAU_MB_DONE,TAAU_MB_ERROR,0,UINT32_MAX};
    for(unsigned i=0;i<sizeof statuses/sizeof statuses[0];++i){
        taau_mb_put(packet,6,statuses[i]);
        taau_mb_seal(packet);
        CHECK(taau_mb_valid_reply(packet,sizeof packet));
        check_reply(packet);
    }
}

static void padding_and_payloads(void)
{
    unsigned char packet[TAAU_MAILBOX_BYTES];
    make_reply(packet,0);
    for(unsigned byte=0;byte<TAAU_MAILBOX_PAYLOAD;++byte){
        packet[TAAU_MAILBOX_HEADER+byte]=0x80u;
        CHECK(!taau_mb_valid_reply(packet,sizeof packet));
        taau_mb_seal(packet);
        CHECK(!taau_mb_valid_reply(packet,sizeof packet));
        packet[TAAU_MAILBOX_HEADER+byte]=0;
        taau_mb_seal(packet);
        CHECK(taau_mb_valid_reply(packet,sizeof packet));
    }
    const unsigned lengths[]={1,31,32,63,64,127,255,960,
        TAAU_MAILBOX_PAYLOAD-1u,TAAU_MAILBOX_PAYLOAD};
    for(unsigned i=0;i<sizeof lengths/sizeof lengths[0];++i){
        const unsigned length=lengths[i];
        make_reply(packet,length);
        CHECK(taau_mb_valid_reply(packet,sizeof packet));
        check_reply(packet);
        packet[TAAU_MAILBOX_HEADER+length-1u]^=0x40u;
        CHECK(!taau_mb_valid_reply(packet,sizeof packet));
        taau_mb_put(packet,14,reference_crc(packet));
        CHECK(taau_mb_valid_reply(packet,sizeof packet));
        check_reply(packet);
        if(length<TAAU_MAILBOX_PAYLOAD){
            packet[TAAU_MAILBOX_HEADER+length]=0x01u;
            taau_mb_put(packet,14,reference_crc(packet));
            CHECK(!taau_mb_valid_reply(packet,sizeof packet));
            check_reply(packet);
        }
    }
}

static void wait_and_lengths(void)
{
    unsigned char request[TAAU_MAILBOX_BYTES],wait[TAAU_MAILBOX_BYTES];
    make_reply(request,32u);
    taau_mb_put(request,0,TAAU_MAILBOX_REQUEST);
    taau_mb_seal(request);
    for(size_t i=0;i<sizeof request;++i)wait[i]=(unsigned char)(request[i]^0xffu);
    CHECK(!taau_mb_valid_reply(wait,sizeof wait));
    check_reply(wait);
    CHECK(!taau_mb_valid_reply(request,sizeof request));
    CHECK(!taau_mb_valid_reply(NULL,0));
    CHECK(!taau_mb_valid_reply(NULL,TAAU_MAILBOX_BYTES-1u));
    CHECK(!taau_mb_valid_reply(NULL,TAAU_MAILBOX_BYTES+1u));
    CHECK(!taau_mb_valid_reply(NULL,SIZE_MAX));
}

static void guard_pages(void)
{
    const long page_long=sysconf(_SC_PAGESIZE);
    CHECK(page_long>0);
    const size_t page=(size_t)page_long;
    const size_t span=((TAAU_MAILBOX_BYTES+page-1u)/page)*page;
    const size_t mapping_bytes=span+2u*page;
    unsigned char *mapping=(unsigned char *)mmap(NULL,mapping_bytes,PROT_NONE,
        MAP_PRIVATE|MAP_ANONYMOUS,-1,0);
    CHECK(mapping!=MAP_FAILED);
    CHECK(!mprotect(mapping+page,span,PROT_READ|PROT_WRITE));
    for(unsigned boundary=0;boundary<2u;++boundary){
        unsigned char *packet=boundary?mapping+page+span-TAAU_MAILBOX_BYTES:mapping+page;
        for(unsigned payload=0;payload<=1u;++payload){
            make_reply(packet,payload);
            CHECK(!mprotect(mapping+page,span,PROT_READ));
            check_reply(packet);
            CHECK(taau_mb_valid_reply(packet,TAAU_MAILBOX_BYTES));
            CHECK(!mprotect(mapping+page,span,PROT_READ|PROT_WRITE));
        }
    }
    CHECK(!taau_mb_valid_reply(mapping,TAAU_MAILBOX_BYTES-1u));
    CHECK(!munmap(mapping,mapping_bytes));
}

int main(int argc,char **argv)
{
    const int vectors=argc==2 && !strcmp(argv[1],"--vectors");
    CHECK(argc==1 || vectors);
    raw_state_vectors(vectors);
    if(vectors)return 0;
    alignment_and_headers();
    padding_and_payloads();
    wait_and_lengths();
    guard_pages();
    printf("{\"result\":\"pass\",\"wire_version\":%u,\"packet_bytes\":%u,"
           "\"checks\":%u,\"raw_vectors\":674,\"table_entries\":128,"
           "\"hardware_executed\":false}\n",TAAU_MAILBOX_VERSION,TAAU_MAILBOX_BYTES,checks);
    return 0;
}
