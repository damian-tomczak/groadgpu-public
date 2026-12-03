/* SPDX-License-Identifier: GPL-2.0 */
#define _GNU_SOURCE
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#define TAAU_NATIVE_DMABUF 1
#define TAAU_NATIVE_READ_STREAM 1
#include "taau_native_mailbox.h"
#include "taau_payload_crc.h"

uint32_t payload_crc_actual(uint32_t state, volatile const unsigned char *bytes, size_t count)
{
    return taau_payload_crc_update(state, bytes, count);
}

uint32_t payload_crc_serial(uint32_t state, volatile const unsigned char *bytes, size_t count)
{
    for (size_t i = 0; i < count; ++i)
        state = taau_mb_crc_step(state, bytes[i]);
    return state;
}

#ifndef CRC_SHARED_LIBRARY
/* Independent bit-at-a-time oracle, without the production lookup table. */
static uint32_t crc_reference(uint32_t state, const unsigned char *bytes, size_t count)
{
    for (size_t i = 0; i < count; ++i) {
        state ^= bytes[i];
        for (unsigned bit = 0; bit < 8; ++bit)
            state = (state >> 1) ^ ((state & 1u) ? UINT32_C(0xedb88320) : 0u);
    }
    return state;
}

static uint32_t random_state = UINT32_C(0x43ba7659);
static uint32_t next_random(void)
{
    random_state ^= random_state << 13;
    random_state ^= random_state >> 17;
    random_state ^= random_state << 5;
    return random_state;
}

typedef uint32_t (*crc_function)(uint32_t, volatile const unsigned char *, size_t);
static const crc_function algorithms[] = {payload_crc_serial, payload_crc_actual};
static const char *const names[] = {"serial", "actual-payload-header"};
static uint64_t checks;

static void compare(uint32_t state, const unsigned char *data, size_t bytes)
{
    const uint32_t expected = crc_reference(state, data, bytes);
    for (unsigned algorithm = 0; algorithm < 2; ++algorithm) {
        if (algorithms[algorithm](state, data, bytes) != expected) {
            fprintf(stderr, "CRC mismatch algorithm=%s bytes=%zu state=%08x\n", names[algorithm], bytes, state);
            exit(1);
        }
        ++checks;
    }
}

static void correctness(unsigned char *data, size_t bytes)
{
    static const unsigned char known[] = "123456789";
    if ((crc_reference(UINT32_MAX, known, 9) ^ UINT32_MAX) != UINT32_C(0xcbf43926))
        abort();
    compare(UINT32_MAX, known, 9);
    for (unsigned algorithm = 0; algorithm < 2; ++algorithm) {
        if (algorithms[algorithm](UINT32_C(0xaabbccdd), NULL, 0) != UINT32_C(0xaabbccdd))
            abort();
        ++checks;
    }
    const uint32_t states[] = {0, UINT32_MAX, UINT32_C(0x9a32bb16)};
    for (size_t offset = 0; offset < 64; ++offset)
        for (size_t length = 0; length <= 256; ++length)
            for (unsigned state = 0; state < 3; ++state)
                compare(states[state], data + offset, length);
    for (unsigned trial = 0; trial < 1000; ++trial) {
        const size_t offset = next_random() & 63u;
        const size_t length = next_random() & 8191u;
        const size_t split = length ? next_random() % length : 0;
        const uint32_t state = next_random();
        const uint32_t expected = crc_reference(state, data + offset, length);
        compare(state, data + offset, length);
        for (unsigned algorithm = 0; algorithm < 2; ++algorithm) {
            uint32_t value = algorithms[algorithm](state, data + offset, split);
            value = algorithms[algorithm](value, data + offset + split, length - split);
            if (value != expected)
                abort();
            ++checks;
        }
    }
    for (size_t offset = 0; offset < 8; ++offset)
        compare(UINT32_MAX, data + offset, bytes);
    const long page = sysconf(_SC_PAGESIZE);
    if (page < 4096)
        abort();
    unsigned char *mapping = mmap(NULL, (size_t)page * 3u, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (mapping == MAP_FAILED || mprotect(mapping + page, (size_t)page, PROT_READ | PROT_WRITE))
        abort();
    unsigned char *middle = mapping + page;
    memcpy(middle, data, (size_t)page);
    if (mprotect(middle, (size_t)page, PROT_READ))
        abort();
    for (size_t length = 0; length <= 256; ++length)
        compare(next_random(), middle + page - length, length);
    for (size_t length = 3000; length <= 3079; ++length)
        compare(next_random(), middle + page - length, length);
    compare(UINT32_MAX, middle, (size_t)page);
    if (munmap(mapping, (size_t)page * 3u))
        abort();
    printf("{\"result\":\"correctness-pass\",\"checks\":%llu,\"software_only\":true,\"hardware_executed\":false}\n", (unsigned long long)checks);
}

int main(void)
{
    const size_t bytes = 3686400;
    unsigned char *data = malloc(bytes + 8192);
    if (!data)
        return 1;
    for (size_t i = 0; i < bytes + 8192; ++i)
        data[i] = (unsigned char)((i * 23u) ^ (i >> 7) ^ (i >> 17));
    correctness(data, bytes);
    free(data);
    return 0;
}
#endif
