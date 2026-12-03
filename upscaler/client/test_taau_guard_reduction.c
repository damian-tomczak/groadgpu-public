/* White-box CPU guard tests include the exact selected implementation. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#ifndef GUARD_TEST_DMA_SOURCE
#define GUARD_TEST_DMA_SOURCE "taau_native_dma.c"
#endif
#include GUARD_TEST_DMA_SOURCE

static unsigned test_checks;
#define CHECK(value) do { ++test_checks; if (!(value)) { \
    fprintf(stderr,"check failed at line %u\n",(unsigned)__LINE__);exit(1); \
} } while (0)

struct guard_fixture {
    struct taau_native_dma device;
    _Alignas(64) unsigned char storage[2][ALLOCATION+64u];
};

static void prepare(struct taau_native_dma *d,unsigned char *source,
                    unsigned char *target,size_t bytes)
{
    memset(d,0,sizeof *d);
    d->mapping[0]=source;
    d->mapping[1]=target;
    for(size_t i=0;i<ALLOCATION;++i)
        d->source[i]=(unsigned char)((i*37u)^(i>>7)^0x5au);
    memcpy(source,d->source,ALLOCATION);
    memset(target,0x96,ALLOCATION);
    for(size_t i=0;i<bytes;++i)target[OFFSET+i]=(unsigned char)(i*13u+7u);
}

static bool reference_guards(const struct taau_native_dma *d,size_t bytes)
{
    if(memcmp(d->mapping[0],d->source,ALLOCATION))return false;
    for(size_t i=0;i<ALLOCATION;++i)
        if((i<OFFSET || i>=OFFSET+bytes) && d->mapping[1][i]!=0x96u)return false;
    return true;
}

static void check_guards(struct taau_native_dma *d,size_t bytes,bool expected)
{
    struct taau_native_dma before;
    unsigned char mapping_before[2][ALLOCATION];
    memcpy(&before,d,sizeof before);
    memcpy(mapping_before[0],d->mapping[0],ALLOCATION);
    memcpy(mapping_before[1],d->mapping[1],ALLOCATION);
    CHECK(reference_guards(d,bytes)==expected);
    errno=EDOM;
    CHECK(guards(d,bytes)==expected);
    CHECK(errno==EDOM);
    CHECK(!memcmp(&before,d,sizeof before));
    CHECK(!memcmp(mapping_before[0],d->mapping[0],ALLOCATION));
    CHECK(!memcmp(mapping_before[1],d->mapping[1],ALLOCATION));
}

static void one_flip(struct taau_native_dma *d,size_t bytes,unsigned channel,
                     size_t position,unsigned char mask)
{
    d->mapping[channel][position]^=mask;
    check_guards(d,bytes,false);
    d->mapping[channel][position]^=mask;
}

static void paired_flip(struct taau_native_dma *d,size_t bytes,
                        unsigned first_channel,size_t first,
                        unsigned second_channel,size_t second,unsigned char mask)
{
    d->mapping[first_channel][first]^=mask;
    d->mapping[second_channel][second]^=mask;
    check_guards(d,bytes,false);
    d->mapping[first_channel][first]^=mask;
    d->mapping[second_channel][second]^=mask;
}

static void bits_and_lanes(struct guard_fixture *f,size_t bytes)
{
    struct taau_native_dma *d=&f->device;
    prepare(d,f->storage[0],f->storage[1],bytes);
    check_guards(d,bytes,true);
    const size_t source_vectors[]={0,OFFSET,ALLOCATION-16u};
    const size_t target_vectors[]={0,OFFSET-16u,OFFSET+bytes,ALLOCATION-16u};
    for(unsigned lane=0;lane<16u;++lane){
        for(unsigned bit=0;bit<8u;++bit){
            const unsigned char mask=(unsigned char)(1u<<bit);
            for(size_t i=0;i<sizeof source_vectors/sizeof source_vectors[0];++i)
                one_flip(d,bytes,0,source_vectors[i]+lane,mask);
            for(size_t i=0;i<sizeof target_vectors/sizeof target_vectors[0];++i)
                one_flip(d,bytes,1,target_vectors[i]+lane,mask);
            /* Equal differences in distinct vectors must accumulate. */
            paired_flip(d,bytes,0,64u+lane,0,80u+lane,mask);
            paired_flip(d,bytes,1,lane,1,16u+lane,mask);
            paired_flip(d,bytes,0,64u+lane,1,lane,mask);
            paired_flip(d,bytes,1,lane,1,OFFSET+bytes+lane,mask);
        }
    }
    check_guards(d,bytes,true);
    if(bytes){
        /* The whole target payload is excluded from allocation guards. */
        for(size_t i=0;i<bytes;++i)d->mapping[1][OFFSET+i]^=0xffu;
        check_guards(d,bytes,true);
        one_flip(d,bytes,0,OFFSET+bytes/2u,0x01u);
    }
}

static void every_vector(struct guard_fixture *f)
{
    const size_t bytes=3072u;
    struct taau_native_dma *d=&f->device;
    prepare(d,f->storage[0],f->storage[1],bytes);
    for(size_t vector=0;vector<ALLOCATION;vector+=16u){
        const unsigned lane=(unsigned)(vector/16u)&15u;
        const unsigned char mask=(unsigned char)(1u<<((vector/16u)&7u));
        one_flip(d,bytes,0,vector+lane,mask);
        if(vector<OFFSET || vector>=OFFSET+bytes)
            one_flip(d,bytes,1,vector+lane,mask);
    }
}

static void alignments(struct guard_fixture *f,size_t bytes)
{
    const unsigned offsets[]={0,1,4,7,8,15,16,32,63};
    for(size_t a=0;a<sizeof offsets/sizeof offsets[0];++a){
        for(size_t b=0;b<sizeof offsets/sizeof offsets[0];++b){
            struct taau_native_dma *d=&f->device;
            prepare(d,f->storage[0]+offsets[a],f->storage[1]+offsets[b],bytes);
            check_guards(d,bytes,true);
            one_flip(d,bytes,0,ALLOCATION-1u,0x01u);
            one_flip(d,bytes,1,ALLOCATION-1u,0x40u);
        }
    }
}

static void exact_heap_ends(size_t bytes)
{
    const unsigned offsets[]={0,1,4,7,8,15};
    for(size_t i=0;i<sizeof offsets/sizeof offsets[0];++i){
        const unsigned offset=offsets[i];
        unsigned char *source=(unsigned char *)malloc(ALLOCATION+offset);
        unsigned char *target=(unsigned char *)malloc(ALLOCATION+offset);
        struct taau_native_dma *d=(struct taau_native_dma *)calloc(1,sizeof *d);
        CHECK(source && target && d);
        prepare(d,source+offset,target+offset,bytes);
        check_guards(d,bytes,true);
        one_flip(d,bytes,0,ALLOCATION-1u,0x04u);
        one_flip(d,bytes,1,ALLOCATION-1u,0x20u);
        free(source);free(target);free(d);
    }
}

static void protected_pages(size_t bytes)
{
    const long page_long=sysconf(_SC_PAGESIZE);
    CHECK(page_long>0);
    const size_t page=(size_t)page_long;
    CHECK(ALLOCATION%page==0 && page>=4096u);
    const size_t allocation=ALLOCATION+2u*page;
    unsigned char *maps[2];
    for(unsigned channel=0;channel<2u;++channel){
        maps[channel]=(unsigned char *)mmap(NULL,allocation,PROT_NONE,
            MAP_PRIVATE|MAP_ANONYMOUS,-1,0);
        CHECK(maps[channel]!=MAP_FAILED);
        CHECK(!mprotect(maps[channel]+page,ALLOCATION,PROT_READ|PROT_WRITE));
    }
    struct taau_native_dma *d=(struct taau_native_dma *)calloc(1,sizeof *d);
    CHECK(d);
    prepare(d,maps[0]+page,maps[1]+page,bytes);
    struct taau_native_dma before;
    memcpy(&before,d,sizeof before);
    for(unsigned channel=0;channel<2u;++channel)
        CHECK(!mprotect(maps[channel]+page,ALLOCATION,PROT_READ));
    if(bytes==8192u && page==4096u)
        CHECK(!mprotect(d->mapping[1]+page,page,PROT_NONE));
    errno=EDOM;
    CHECK(guards(d,bytes));
    CHECK(errno==EDOM && !memcmp(&before,d,sizeof before));
    for(unsigned channel=0;channel<2u;++channel)CHECK(!munmap(maps[channel],allocation));
    free(d);
}

static uint64_t guard_clock(void)
{
    struct timespec time;
    CHECK(!clock_gettime(CLOCK_MONOTONIC,&time));
    return (uint64_t)time.tv_sec*UINT64_C(1000000000)+(uint64_t)time.tv_nsec;
}

static void benchmark(struct guard_fixture *f,unsigned calls)
{
    const size_t bytes=3072u;
    prepare(&f->device,f->storage[0],f->storage[1],bytes);
    volatile unsigned sink=0;
    const uint64_t start=guard_clock();
    for(unsigned i=0;i<calls;++i)sink+=(unsigned)guards(&f->device,bytes);
    const uint64_t stop=guard_clock();
    CHECK(stop>=start && sink==calls);
    printf("{\"calls\":%u,\"elapsed_ns\":%" PRIu64 ",\"sink\":%u,"
           "\"protected_bytes_per_call\":%u,\"hardware_executed\":false}\n",
           calls,stop-start,sink,ALLOCATION*2u-(unsigned)bytes);
}

int main(int argc,char **argv)
{
    struct guard_fixture *fixture=NULL;
    CHECK(!posix_memalign((void **)&fixture,64u,sizeof *fixture));
    if(argc==3 && !strcmp(argv[1],"--benchmark")){
        char *end=NULL;
        const unsigned long calls=strtoul(argv[2],&end,10);
        CHECK(end && !*end && calls && calls<=100000u);
        benchmark(fixture,(unsigned)calls);
    }else{
        CHECK(argc==1);
        const size_t lengths[]={0,32,64,96,128,1024,3072,8192};
        for(size_t i=0;i<sizeof lengths/sizeof lengths[0];++i){
            bits_and_lanes(fixture,lengths[i]);
            alignments(fixture,lengths[i]);
            exact_heap_ends(lengths[i]);
            protected_pages(lengths[i]);
        }
        every_vector(fixture);
        printf("{\"result\":\"pass\",\"checks\":%u,\"hardware_executed\":false}\n",test_checks);
    }
    free(fixture);
    return 0;
}
