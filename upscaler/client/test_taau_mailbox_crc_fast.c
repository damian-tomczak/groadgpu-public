/* Independent mailbox CRC regression and CPU-only packet benchmark. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#ifdef CRC_FORCE_NO_PCLMUL
#define __builtin_cpu_supports(feature) 0
#endif
#ifdef TEST_PAYLOAD_FIRST
#include "taau_payload_crc.h"
#include "taau_native_mailbox.h"
#else
#include "taau_native_mailbox.h"
#include "taau_payload_crc.h"
#endif
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static unsigned checks;
static uint32_t digest;
static uint32_t random_state = UINT32_C(0x1294a331);
#define CHECK(value) do { ++checks; if (!(value)) { \
    fprintf(stderr, "check failed at line %u\n", (unsigned)__LINE__); exit(1); } } while (0)

/* Retained polynomial oracle uses no production lookup tables or helpers. */
static uint32_t reference_byte(uint32_t state, unsigned char byte)
{
    state ^= byte;
    for (unsigned bit = 0; bit < 8u; ++bit)
        state = (state >> 1) ^ ((state & 1u) ? UINT32_C(0xedb88320) : 0u);
    return state;
}

static uint32_t reference_crc(const unsigned char *packet)
{
    uint32_t state = UINT32_MAX;
    for (size_t index = 0; index < TAAU_MAILBOX_BYTES; ++index)
        state = reference_byte(state, index >= 56u && index < 60u ? 0u : packet[index]);
    return state ^ UINT32_MAX;
}

static uint32_t reference_update(uint32_t state, const unsigned char *bytes, size_t count)
{
    for (size_t index = 0; index < count; ++index)
        state = reference_byte(state, bytes[index]);
    return state;
}

static uint32_t cached_update(uint32_t state, const unsigned char *bytes, size_t count)
{
#ifdef TEST_HAVE_CACHED_CRC_UPDATE
    return taau_payload_crc_update_cached(state, bytes, count);
#else
    return taau_payload_crc_update(state, bytes, count);
#endif
}

static unsigned char random_byte(void)
{
    random_state ^= random_state << 13;
    random_state ^= random_state >> 17;
    random_state ^= random_state << 5;
    return (unsigned char)random_state;
}

static void check_update(const unsigned char *bytes, size_t count, uint32_t state)
{
    const uint32_t expected = reference_update(state, bytes, count);
    CHECK(cached_update(state, bytes, count) == expected);
    CHECK(taau_payload_crc_update(state, bytes, count) == expected);
    const size_t split = count / 2u;
    const uint32_t prefix = cached_update(state, bytes, split);
    CHECK(cached_update(prefix, bytes + split, count - split) == expected);
    digest = (digest << 1 | digest >> 31) ^ expected;
}

static void cached_memory(void)
{
    unsigned char storage[8192u + 64u];
    for (size_t index = 0; index < sizeof storage; ++index)
        storage[index] = random_byte();
    for (unsigned alignment = 0; alignment < 64u; ++alignment) {
        const unsigned char *bytes = storage + alignment;
        const uint32_t states[] = {0, UINT32_MAX, UINT32_C(0x12345678),
                                   random_state ^ (uint32_t)alignment};
        for (unsigned state_index = 0; state_index < sizeof states / sizeof states[0]; ++state_index) {
            for (size_t count = 0; count <= 65u; ++count)
                check_update(bytes, count, states[state_index]);
            const size_t lengths[] = {127, 128, 255, 256, 511, 512};
            for (unsigned length_index = 0; length_index < sizeof lengths / sizeof lengths[0]; ++length_index)
                check_update(bytes, lengths[length_index], states[state_index]);
            if ((alignment & 7u) == 0u || alignment == 63u) {
                const size_t large[] = {959, 960, 1023, 1024, 3007, 3008, 3071, 3072, 8191, 8192};
                for (unsigned length_index = 0; length_index < sizeof large / sizeof large[0]; ++length_index)
                    check_update(bytes, large[length_index], states[state_index]);
            }
        }
    }
    CHECK(cached_update(UINT32_C(0x12345678), NULL, 0) == UINT32_C(0x12345678));
}

static void cached_guard_pages(void)
{
    const long page_long = sysconf(_SC_PAGESIZE);
    CHECK(page_long > 0);
    const size_t page = (size_t)page_long;
    const size_t usable = ((8192u + page - 1u) / page) * page;
    const size_t allocation = usable + 2u * page;
    unsigned char *mapping = (unsigned char *)mmap(NULL, allocation, PROT_NONE,
                                                  MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    CHECK(mapping != MAP_FAILED);
    CHECK(!mprotect(mapping + page, usable, PROT_READ | PROT_WRITE));
    for (size_t index = 0; index < usable; ++index)
        mapping[page + index] = random_byte();
    const size_t lengths[] = {0, 1, 2, 3, 4, 7, 8, 9, 15, 16, 17, 31, 32,
                              33, 63, 64, 65, 959, 960, 1023, 1024,
                              3007, 3008, 3071, 3072, 8191, 8192};
    for (unsigned boundary = 0; boundary < 2u; ++boundary) {
        for (unsigned index = 0; index < sizeof lengths / sizeof lengths[0]; ++index) {
            const size_t count = lengths[index];
            const unsigned char *bytes = boundary ? mapping + page + usable - count : mapping + page;
            check_update(bytes, count, UINT32_MAX);
            check_update(bytes, count, UINT32_C(0x19283746));
        }
    }
    CHECK(!munmap(mapping, allocation));
}

static void crc_vectors(void)
{
    unsigned char storage[1024u + 64u];
    for (size_t index = 0; index < sizeof storage; ++index)
        storage[index] = random_byte();
    const unsigned lengths[] = {0, 1, 3, 4, 7, 8, 9, 15, 16, 17, 63, 64, 65, 255, 1024};
    const uint32_t states[] = {0, UINT32_MAX, UINT32_C(0x12345678), UINT32_C(0xa5f0192c)};
    for (unsigned alignment = 0; alignment < 64u; ++alignment) {
        const unsigned char *bytes = storage + alignment;
        for (unsigned length_index = 0; length_index < sizeof lengths / sizeof lengths[0]; ++length_index) {
            const unsigned count = lengths[length_index];
            for (unsigned state_index = 0; state_index < sizeof states / sizeof states[0]; ++state_index) {
                const uint32_t state = states[state_index];
                printf("{\"initial_state\":%" PRIu32 ",\"count\":%u,\"alignment\":%u,"
                       "\"cached\":%" PRIu32 ",\"volatile\":%" PRIu32 ",\"data_hex\":\"",
                       state, count, alignment, cached_update(state, bytes, count),
                       taau_payload_crc_update(state, bytes, count));
                for (unsigned index = 0; index < count; ++index)
                    printf("%02x", (unsigned)bytes[index]);
                puts("\"}");
            }
        }
    }
}

static uint32_t check_crc(const unsigned char *packet)
{
    unsigned char before[TAAU_MAILBOX_BYTES];
    memcpy(before, packet, sizeof before);
    const uint32_t expected = reference_crc(packet);
    const uint32_t actual = taau_mb_crc(packet);
    CHECK(actual == expected);
    CHECK(!memcmp(before, packet, sizeof before));
    digest = (digest << 1 | digest >> 31) ^ actual;
    return expected;
}

static void seal_reference(unsigned char *packet)
{
    taau_mb_put(packet, 14, reference_crc(packet));
}

static void reply_packet(unsigned char *packet, unsigned payload)
{
    memset(packet, 0, TAAU_MAILBOX_BYTES);
    taau_mb_put(packet, 0, TAAU_MAILBOX_REPLY);
    taau_mb_put(packet, 1, TAAU_MAILBOX_VERSION << 16 | TAAU_MB_WRITE);
    taau_mb_put(packet, 2, UINT32_C(0x12345678));
    taau_mb_put(packet, 3, UINT32_C(0x9abcdef0));
    taau_mb_put(packet, 4, 1u);
    taau_mb_put(packet, 6, TAAU_MB_DONE);
    taau_mb_put(packet, 7, payload);
    for (unsigned index = 0; index < payload; ++index)
        packet[TAAU_MAILBOX_HEADER + index] = random_byte();
    seal_reference(packet);
}

static void random_and_alignment(void)
{
    unsigned char storage[TAAU_MAILBOX_BYTES + 64u];
    for (unsigned alignment = 0; alignment < 64u; ++alignment) {
        unsigned char *packet = storage + alignment;
        for (unsigned index = 0; index < TAAU_MAILBOX_BYTES; ++index)
            packet[index] = random_byte();
        const uint32_t expected = check_crc(packet);
        taau_mb_seal(packet);
        CHECK(taau_mb_get(packet, 14) == expected);
        CHECK(check_crc(packet) == expected);
    }
}

static void every_bit(void)
{
    unsigned char packet[TAAU_MAILBOX_BYTES];
    reply_packet(packet, 0);
    const uint32_t baseline = reference_crc(packet);
    uint32_t influence[8];
    for (unsigned bit = 0; bit < 8u; ++bit)
        influence[bit] = reference_byte(0, (unsigned char)(1u << bit));
    /* CRC differences are linear. Advance each independent one-bit oracle
     * through the remaining zero bytes, covering every packet bit in O(n). */
    for (size_t position = TAAU_MAILBOX_BYTES; position-- > 0;) {
        for (unsigned bit = 0; bit < 8u; ++bit) {
            packet[position] ^= (unsigned char)(1u << bit);
            const uint32_t expected = baseline ^
                (position >= 56u && position < 60u ? 0u : influence[bit]);
            CHECK(taau_mb_crc(packet) == expected);
            CHECK(!taau_mb_valid_reply(packet, sizeof packet));
            if (position == 0u || position == 55u || position == 56u ||
                position == 59u || position == 60u || position + 1u == sizeof packet)
                CHECK(reference_crc(packet) == expected);
            packet[position] ^= (unsigned char)(1u << bit);
            influence[bit] = reference_byte(influence[bit], 0);
        }
    }
    CHECK(taau_mb_valid_reply(packet, sizeof packet));
}

static void validation(void)
{
    unsigned char packet[TAAU_MAILBOX_BYTES];
    const unsigned lengths[] = {0, 1, 31, 32, 63, 64, 127, 128, 255, 960, TAAU_MAILBOX_PAYLOAD};
    for (unsigned index = 0; index < sizeof lengths / sizeof lengths[0]; ++index) {
        const unsigned length = lengths[index];
        if (length > TAAU_MAILBOX_PAYLOAD) continue;
        reply_packet(packet, length);
        CHECK(taau_mb_valid_reply(packet, sizeof packet));
        (void)check_crc(packet);
        if (length < TAAU_MAILBOX_PAYLOAD) {
            packet[TAAU_MAILBOX_HEADER + length] = 0x81u;
            seal_reference(packet);
            CHECK(!taau_mb_valid_reply(packet, sizeof packet));
            taau_mb_put(packet, 7, length + 1u);
            seal_reference(packet);
            CHECK(taau_mb_valid_reply(packet, sizeof packet));
        }
    }
    for (unsigned mutation = 0; mutation < 4u; ++mutation) {
        reply_packet(packet, 0);
        const unsigned words[] = {0, 1, 7, 15};
        const uint32_t values[] = {TAAU_MAILBOX_REQUEST,
            (TAAU_MAILBOX_VERSION + 1u) << 16 | TAAU_MB_WRITE,
            TAAU_MAILBOX_PAYLOAD + 1u, 1u};
        taau_mb_put(packet, words[mutation], values[mutation]);
        seal_reference(packet);
        CHECK(!taau_mb_valid_reply(packet, sizeof packet));
    }
    reply_packet(packet, 32);
    CHECK(!taau_mb_valid_reply(packet, sizeof packet - 1u));
    CHECK(!taau_mb_valid_reply(packet, sizeof packet + 1u));
    /* Nonce, sequence and opcode matching remain the command caller's job. */
    taau_mb_put(packet, 2, UINT32_C(0xfedcba98));
    taau_mb_put(packet, 4, UINT32_C(0x87654321));
    taau_mb_put(packet, 1, TAAU_MAILBOX_VERSION << 16 | TAAU_MB_READ);
    seal_reference(packet);
    CHECK(taau_mb_valid_reply(packet, sizeof packet));
}

static void padding_positions(void)
{
    unsigned char packet[TAAU_MAILBOX_BYTES];
    reply_packet(packet, 0);
    /* Reseal each malformed packet so rejection depends on the padding check.
     * Every protected byte in an empty WRITE reply must be checked. */
    for (unsigned position = TAAU_MAILBOX_HEADER; position < TAAU_MAILBOX_BYTES; ++position) {
        packet[position] = (unsigned char)(1u << (position & 7u));
        seal_reference(packet);
        CHECK(!taau_mb_valid_reply(packet, sizeof packet));
        packet[position] = 0;
    }
    seal_reference(packet);
    CHECK(taau_mb_valid_reply(packet, sizeof packet));
    const unsigned lengths[] = {1, 31, 32, 63, 64, 127, 128, 255, TAAU_MAILBOX_PAYLOAD - 1u};
    for (unsigned index = 0; index < sizeof lengths / sizeof lengths[0]; ++index) {
        const unsigned length = lengths[index];
        reply_packet(packet, length);
        const unsigned start = TAAU_MAILBOX_HEADER + length;
        const unsigned positions[] = {start, start + (TAAU_MAILBOX_BYTES - start) / 2u,
                                      TAAU_MAILBOX_BYTES - 1u};
        for (unsigned mutation = 0; mutation < sizeof positions / sizeof positions[0]; ++mutation) {
            packet[positions[mutation]] = 0x81u;
            seal_reference(packet);
            CHECK(!taau_mb_valid_reply(packet, sizeof packet));
            packet[positions[mutation]] = 0;
        }
        seal_reference(packet);
        CHECK(taau_mb_valid_reply(packet, sizeof packet));
    }
}

static void guard_pages(void)
{
    const long page_long = sysconf(_SC_PAGESIZE);
    CHECK(page_long > 0);
    const size_t page = (size_t)page_long;
    const size_t usable = ((TAAU_MAILBOX_BYTES + page - 1u) / page) * page;
    const size_t allocation = usable + 2u * page;
    unsigned char *mapping = (unsigned char *)mmap(NULL, allocation, PROT_NONE,
                                                  MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    CHECK(mapping != MAP_FAILED);
    CHECK(!mprotect(mapping + page, usable, PROT_READ | PROT_WRITE));
    for (unsigned boundary = 0; boundary < 2u; ++boundary) {
        unsigned char *packet = boundary ? mapping + page + usable - TAAU_MAILBOX_BYTES : mapping + page;
        const unsigned lengths[] = {0, 1, TAAU_MAILBOX_PAYLOAD - 1u, TAAU_MAILBOX_PAYLOAD};
        for (unsigned index = 0; index < sizeof lengths / sizeof lengths[0]; ++index) {
            reply_packet(packet, lengths[index]);
            (void)check_crc(packet);
            CHECK(taau_mb_valid_reply(packet, TAAU_MAILBOX_BYTES));
        }
    }
    CHECK(!munmap(mapping, allocation));
}

static uint64_t clock_ns(void)
{
    struct timespec value;
    CHECK(!clock_gettime(CLOCK_MONOTONIC, &value));
    return (uint64_t)value.tv_sec * UINT64_C(1000000000) + (uint64_t)value.tv_nsec;
}

typedef uint32_t (*crc_function)(const unsigned char *);
typedef int (*reply_function)(const unsigned char *, size_t);
static crc_function volatile measured_crc = taau_mb_crc;
static reply_function volatile measured_reply = taau_mb_valid_reply;
static volatile uint32_t benchmark_sink;

static void benchmark(unsigned iterations)
{
    const unsigned packets = 307u;
    const size_t bytes = (size_t)packets * TAAU_MAILBOX_BYTES;
    unsigned char *requests = (unsigned char *)calloc(1, bytes);
    unsigned char *replies = (unsigned char *)calloc(1, bytes);
    CHECK(requests && replies);
    for (unsigned index = 0; index < packets; ++index) {
        const unsigned payload = index + 1u == packets && TAAU_MAILBOX_BYTES == 3072u ?
                                 1152u : TAAU_MAILBOX_PAYLOAD;
        unsigned char *request = requests + (size_t)index * TAAU_MAILBOX_BYTES;
        reply_packet(request, payload);
        taau_mb_put(request, 0, TAAU_MAILBOX_REQUEST);
        taau_mb_put(request, 4, index + 1u);
        taau_mb_put(request, 8, index * TAAU_MAILBOX_PAYLOAD);
        seal_reference(request);
        unsigned char *reply = replies + (size_t)index * TAAU_MAILBOX_BYTES;
        reply_packet(reply, 0);
        taau_mb_put(reply, 4, index + 1u);
        taau_mb_put(reply, 10, payload);
        seal_reference(reply);
    }
    const uint64_t start = clock_ns();
    for (unsigned round = 0; round < iterations; ++round)
        for (unsigned index = 0; index < packets; ++index)
            benchmark_sink = benchmark_sink + measured_crc(requests + (size_t)index * TAAU_MAILBOX_BYTES);
    const uint64_t crc_end = clock_ns();
    for (unsigned round = 0; round < iterations; ++round)
        for (unsigned index = 0; index < packets; ++index)
            benchmark_sink = benchmark_sink + (uint32_t)measured_reply(
                replies + (size_t)index * TAAU_MAILBOX_BYTES, TAAU_MAILBOX_BYTES);
    const uint64_t end = clock_ns();
    printf("{\"result\":\"pass\",\"wire_version\":%u,\"packet_bytes\":%u,"
           "\"packets_per_batch\":%u,\"iterations\":%u,\"request_crc_ns\":%" PRIu64 ","
           "\"valid_reply_ns\":%" PRIu64 ",\"volatile_sink\":%" PRIu32 ","
           "\"CPU_only\":true,\"hardware_executed\":false}\n",
           TAAU_MAILBOX_VERSION, TAAU_MAILBOX_BYTES, packets, iterations,
           crc_end - start, end - crc_end, benchmark_sink);
    free(requests);
    free(replies);
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "--crc-vectors")) {
        crc_vectors();
        return 0;
    }
    if (argc > 1 && !strcmp(argv[1], "--benchmark")) {
        CHECK(argc == 3);
        const unsigned iterations = (unsigned)strtoul(argv[2], NULL, 10);
        CHECK(iterations > 0 && iterations <= 10000u);
        benchmark(iterations);
        return 0;
    }
    if (argc == 2 && !strcmp(argv[1], "--cached-only")) {
        cached_memory();
        cached_guard_pages();
    } else {
        random_and_alignment();
        validation();
        if (argc == 1) {
            every_bit();
            padding_positions();
            guard_pages();
            cached_memory();
            cached_guard_pages();
        }
    }
#ifdef CRC_FORCE_NO_PCLMUL
    const char *forced_cpu_gate = "true";
#else
    const char *forced_cpu_gate = "false";
#endif
    printf("{\"result\":\"pass\",\"wire_version\":%u,\"packet_bytes\":%u,"
           "\"checks\":%u,\"digest\":\"%08" PRIx32 "\","
           "\"CPU_feature_gate_forced_false\":%s,\"hardware_executed\":false}\n",
           TAAU_MAILBOX_VERSION, TAAU_MAILBOX_BYTES, checks, digest, forced_cpu_gate);
    return 0;
}
