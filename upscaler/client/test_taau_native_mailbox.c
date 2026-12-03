/* SPDX-License-Identifier: GPL-2.0 */
/* Pure native-v1 codec regression. No device, model DMA, or hardware access. */
#include "taau_native_mailbox.h"
#include <stdio.h>
#include <stdlib.h>

static unsigned checks;
#define CHECK(x) do { ++checks; if (!(x)) { \
    fprintf(stderr, "line %d: %s\n", __LINE__, #x); exit(1); } } while (0)

/* Retain the pre-optimization bit-at-a-time implementation as an independent
 * oracle. Do not seal test packets through the production CRC under test. */
static uint32_t reference_crc(const unsigned char *packet)
{
    uint32_t crc = UINT32_MAX;
    for (unsigned i = 0; i < 1024u; ++i) {
        crc ^= i >= 56u && i < 60u ? 0u : packet[i];
        for (unsigned bit = 0; bit < 8u; ++bit)
            crc = (crc >> 1) ^ ((crc & 1u) ? UINT32_C(0xedb88320) : 0u);
    }
    return crc ^ UINT32_MAX;
}

static uint32_t random_word(uint32_t *state)
{
    *state = *state * UINT32_C(1664525) + UINT32_C(1013904223);
    return *state;
}

static uint32_t check_crc(const unsigned char *packet)
{
    unsigned char before[TAAU_MAILBOX_BYTES];
    memcpy(before, packet, sizeof before);
    const uint32_t expected = reference_crc(packet);
    CHECK(taau_mb_crc(packet) == expected);
    CHECK(!memcmp(packet, before, sizeof before));
    return expected;
}

static void reference_seal(unsigned char *packet)
{
    taau_mb_put(packet, 14, reference_crc(packet));
}

static void reply(unsigned char *packet, unsigned payload)
{
    CHECK(payload <= TAAU_MAILBOX_PAYLOAD);
    memset(packet, 0, TAAU_MAILBOX_BYTES);
    taau_mb_put(packet, 0, TAAU_MAILBOX_REPLY);
    taau_mb_put(packet, 1, TAAU_MAILBOX_VERSION << 16 | TAAU_MB_READ);
    taau_mb_put(packet, 2, UINT32_C(0xabcdef01));
    taau_mb_put(packet, 3, UINT32_C(0x12345678));
    taau_mb_put(packet, 4, UINT32_C(0xfedcba98));
    taau_mb_put(packet, 5, UINT32_C(0x01234567));
    taau_mb_put(packet, 6, TAAU_MB_DONE);
    taau_mb_put(packet, 7, payload);
    taau_mb_put(packet, 8, UINT32_C(0x10000));
    for (unsigned i = 0; i < payload; ++i)
        packet[TAAU_MAILBOX_HEADER + i] = (unsigned char)(i * 37u + 19u);
    reference_seal(packet);
}

static void known_vector_and_differential(void)
{
    unsigned char packet[TAAU_MAILBOX_BYTES] = {0};
    taau_mb_put(packet, 0, TAAU_MAILBOX_REQUEST);
    taau_mb_put(packet, 1, UINT32_C(0x10001));
    taau_mb_put(packet, 2, UINT32_C(0xabcdef01));
    taau_mb_put(packet, 3, UINT32_C(0x12345678));
    taau_mb_put(packet, 4, 1);
    /* Existing externally calculated Python zlib.crc32 native-v1 vector. */
    CHECK(check_crc(packet) == UINT32_C(0x2967e8b1));

    for (unsigned pattern = 0; pattern < 4; ++pattern) {
        for (unsigned i = 0; i < sizeof packet; ++i)
            packet[i] = pattern == 0 ? 0 : pattern == 1 ? 255u :
                pattern == 2 ? (unsigned char)i :
                (unsigned char)((i & 1u) ? 0x55u : 0xaau);
        (void)check_crc(packet);
    }
    uint32_t state = UINT32_C(0x05db9601);
    for (unsigned round = 0; round < 256; ++round) {
        for (unsigned i = 0; i < sizeof packet; ++i)
            packet[i] = (unsigned char)(random_word(&state) >> 24);
        (void)check_crc(packet);
    }
    /* Byte reads must remain portable even when the whole packet is unaligned. */
    unsigned char unaligned[TAAU_MAILBOX_BYTES + 2u];
    memset(unaligned, 0x6d, sizeof unaligned);
    memcpy(unaligned + 1, packet, sizeof packet);
    CHECK(check_crc(unaligned + 1) == check_crc(packet));
    CHECK(unaligned[0] == 0x6d && unaligned[sizeof unaligned - 1] == 0x6d);
}

static void every_packet_bit(void)
{
    unsigned char packet[TAAU_MAILBOX_BYTES];
    reply(packet, TAAU_MAILBOX_PAYLOAD);
    const uint32_t baseline = check_crc(packet);
    CHECK(taau_mb_valid_reply(packet, sizeof packet));
    for (unsigned i = 0; i < sizeof packet; ++i) {
        for (unsigned bit = 0; bit < 8; ++bit) {
            packet[i] ^= (unsigned char)(1u << bit);
            const uint32_t crc = check_crc(packet);
            if (i >= 56u && i < 60u) CHECK(crc == baseline);
            else CHECK(crc != baseline);
            /* A changed stored CRC still rejects, although those four bytes
             * intentionally do not feed the computed CRC. */
            CHECK(!taau_mb_valid_reply(packet, sizeof packet));
            packet[i] ^= (unsigned char)(1u << bit);
        }
    }
    CHECK(taau_mb_valid_reply(packet, sizeof packet));
}

static void sealing_and_malformed(void)
{
    unsigned char packet[TAAU_MAILBOX_BYTES], sealed[TAAU_MAILBOX_BYTES];
    const unsigned payloads[] = {0, 1, 31, 32, 64, 959, 960};
    for (unsigned i = 0; i < sizeof payloads / sizeof payloads[0]; ++i) {
        reply(packet, payloads[i]);
        CHECK(taau_mb_valid_reply(packet, sizeof packet));
        (void)check_crc(packet);
        memcpy(sealed, packet, sizeof sealed);
        taau_mb_put(sealed, 14, UINT32_C(0xdeadbeef));
        taau_mb_seal(sealed);
        CHECK(!memcmp(sealed, packet, sizeof sealed));
    }

    /* Correct CRC does not excuse malformed protocol metadata. */
    const unsigned words[] = {0, 1, 7, 15};
    const uint32_t values[] = {TAAU_MAILBOX_REQUEST,
        UINT32_C(0x20004), TAAU_MAILBOX_PAYLOAD + 1u, 1};
    for (unsigned i = 0; i < sizeof words / sizeof words[0]; ++i) {
        reply(packet, 32);
        taau_mb_put(packet, words[i], values[i]);
        reference_seal(packet);
        (void)check_crc(packet);
        CHECK(!taau_mb_valid_reply(packet, sizeof packet));
    }

    /* Each bit of unused payload must reject even after independent resealing. */
    reply(packet, 32);
    for (unsigned i = TAAU_MAILBOX_HEADER + 32u; i < sizeof packet; ++i) {
        for (unsigned bit = 0; bit < 8; ++bit) {
            packet[i] = (unsigned char)(1u << bit);
            reference_seal(packet);
            (void)check_crc(packet);
            CHECK(!taau_mb_valid_reply(packet, sizeof packet));
            packet[i] = 0;
        }
    }
    reference_seal(packet);
    CHECK(taau_mb_valid_reply(packet, sizeof packet));
    const size_t sizes[] = {0, 1, 63, 64, 1023, 1025, SIZE_MAX};
    for (unsigned i = 0; i < sizeof sizes / sizeof sizes[0]; ++i)
        CHECK(!taau_mb_valid_reply(packet, sizes[i]));
}

int main(void)
{
    CHECK(TAAU_MAILBOX_BYTES == 1024u && TAAU_MAILBOX_HEADER == 64u &&
          TAAU_MAILBOX_PAYLOAD == 960u && TAAU_MAILBOX_VERSION == 1u);
    known_vector_and_differential();
    every_packet_bit();
    sealing_and_malformed();
    printf("native-v1 CRC/codec: %u checks passed (pure, no hardware)\n", checks);
    return 0;
}
