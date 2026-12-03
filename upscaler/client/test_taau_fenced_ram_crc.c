/* SPDX-License-Identifier: GPL-2.0 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
/* Simulate an x86 CPU without PCLMUL while compiling the actual header. */
#ifdef CRC_FORCE_NO_PCLMUL
#define __builtin_cpu_supports(feature) 0
#endif
#include "taau_payload_crc.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

#ifdef __cplusplus
extern "C" {
#endif
uint32_t test_fenced_crc(uint32_t state, volatile const unsigned char *bytes, size_t count)
{
    return taau_payload_crc_update_fenced_ram(state, bytes, count);
}

uint32_t test_byte_crc(uint32_t state, volatile const unsigned char *bytes, size_t count)
{
    return taau_payload_crc_update(state, bytes, count);
}
#ifdef __cplusplus
}
#endif

#ifndef CRC_SHARED_LIBRARY
static unsigned checks;
static unsigned guard_cases;
static unsigned full_frame_cases;
#define CHECK(condition) do { \
    ++checks; \
    if (!(condition)) { \
        fprintf(stderr, "line%d: %s\n", __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

static uint32_t bitwise(uint32_t state, const unsigned char *bytes, size_t count)
{
    for (size_t i = 0; i < count; ++i) {
        state ^= bytes[i];
        for (unsigned bit = 0; bit < 8u; ++bit)
            state = (state >> 1) ^ ((state & 1u) ? UINT32_C(0xedb88320) : 0u);
    }
    return state;
}

static void compare(uint32_t state, const unsigned char *bytes, size_t count)
{
    const uint32_t expected = bitwise(state, bytes, count);
    CHECK(test_fenced_crc(state, bytes, count) == expected);
    CHECK(test_byte_crc(state, bytes, count) == expected);
}

static void fill(unsigned char *bytes, size_t count)
{
    for (size_t i = 0; i < count; ++i)
        bytes[i] = (unsigned char)((i * 23u) ^ (i >> 7) ^ (i >> 17));
}

static void alignment_and_states(void)
{
    unsigned char *bytes = NULL;
    CHECK(posix_memalign((void **)&bytes, 64u, 8192u + 64u) == 0);
    fill(bytes, 8192u + 64u);
    for (size_t alignment = 0; alignment < 16u; ++alignment) {
        for (size_t count = 0; count <= 129u; ++count) {
            compare(0, bytes + alignment, count);
            compare(UINT32_MAX, bytes + alignment, count);
            compare(UINT32_C(0x1a23bce7), bytes + alignment, count);
            for (unsigned bit = 0; bit < 32u; ++bit)
                compare(UINT32_C(1) << bit, bytes + alignment, count);
        }
        const size_t boundaries[] = {255, 256, 257, 3007, 3008, 3009,
                                     3071, 3072, 3073, 4095, 4096, 4097, 8191};
        for (size_t i = 0; i < sizeof boundaries / sizeof boundaries[0]; ++i)
            compare(UINT32_C(0x5b4a3918), bytes + alignment, boundaries[i]);
        const size_t chunks[] = {1, 7, 8, 9, 15, 16, 31, 32, 63, 64, 257};
        for (size_t i = 0; i < sizeof chunks / sizeof chunks[0]; ++i) {
            uint32_t state = UINT32_C(0x78a912ef);
            for (size_t position = 0; position < 4097u;) {
                size_t part = chunks[i];
                if (part > 4097u - position)
                    part = 4097u - position;
                state = test_fenced_crc(state, bytes + alignment + position, part);
                position += part;
            }
            CHECK(state == bitwise(UINT32_C(0x78a912ef), bytes + alignment, 4097u));
        }
    }
    free(bytes);
}

static void guarded_ends(void)
{
    const long page_long = sysconf(_SC_PAGESIZE);
    CHECK(page_long > 0);
    const size_t page = (size_t)page_long;
    unsigned char *mapping = (unsigned char *)mmap(NULL, page * 3u, PROT_NONE,
        MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    CHECK(mapping != MAP_FAILED);
    unsigned char *bytes = mapping + page;
    CHECK(mprotect(bytes, page, PROT_READ | PROT_WRITE) == 0);
    fill(bytes, page);
    for (size_t count = 0; count <= 129u; ++count) {
        compare(UINT32_C(0x91234567), bytes, count);
        compare(UINT32_C(0x71234569), bytes + page - count, count);
        guard_cases += 2u;
    }
    compare(UINT32_C(0x12345678), mapping, 0);
    CHECK(munmap(mapping, page * 3u) == 0);
}

static void full_frames(void)
{
    const size_t count = 1280u * 720u * 4u;
    unsigned char *bytes = NULL;
    CHECK(posix_memalign((void **)&bytes, 64u, count + 64u) == 0);
    fill(bytes, count + 64u);
    const size_t alignments[] = {0, 1, 7, 15};
    const uint32_t states[] = {0, UINT32_MAX, UINT32_C(0x91234567)};
    for (size_t a = 0; a < sizeof alignments / sizeof alignments[0]; ++a) {
        for (size_t s = 0; s < sizeof states / sizeof states[0]; ++s) {
            compare(states[s], bytes + alignments[a], count);
            ++full_frame_cases;
        }
    }
    free(bytes);
}

int main(void)
{
    compare(UINT32_C(0xabcdef12), NULL, 0);
    alignment_and_states();
    guarded_ends();
    full_frames();
#ifdef CRC_FORCE_NO_PCLMUL
    const char *forced_cpu_gate = "true";
#else
    const char *forced_cpu_gate = "false";
#endif
    printf("{\"result\":\"pass\",\"checks\":%u,\"guard_page_cases\":%u,"
           "\"full_frame_cases\":%u,\"CPU_feature_gate_forced_false\":%s,"
           "\"hardware_executed\":false}\n",
           checks, guard_cases, full_frame_cases, forced_cpu_gate);
    return 0;
}
#endif
