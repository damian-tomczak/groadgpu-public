/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_NATIVE_MAILBOX_H
#define GROAD_TAAU_NATIVE_MAILBOX_H
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "taau_payload_crc.h"

#define TAAU_MAILBOX_HEADER 64u
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
#if !defined(TAAU_NATIVE_DMABUF) || !TAAU_NATIVE_DMABUF
#error READ_STREAM requires direct DMA-BUF output
#endif
#define TAAU_MAILBOX_BYTES 3072u
#define TAAU_MAILBOX_PAYLOAD 3008u
#define TAAU_MAILBOX_REQUEST UINT32_C(0x36514d54)
#define TAAU_MAILBOX_REPLY UINT32_C(0x36524d54)
#define TAAU_MAILBOX_VERSION 6u
#elif defined(TAAU_NATIVE_READ_RANGE) && TAAU_NATIVE_READ_RANGE
#if !defined(TAAU_NATIVE_DMABUF) || !TAAU_NATIVE_DMABUF
#error READ_RANGE requires direct DMA-BUF output
#endif
/* One range request produces up to21 independently checked direct replies.
 * The distinct wire version requires matching firmware before frame work. */
#define TAAU_MAILBOX_BYTES 3072u
#define TAAU_MAILBOX_PAYLOAD 3008u
#define TAAU_MAILBOX_REQUEST UINT32_C(0x35514d54)
#define TAAU_MAILBOX_REPLY UINT32_C(0x35524d54)
#define TAAU_MAILBOX_VERSION 5u
#elif defined(TAAU_NATIVE_DMABUF) && TAAU_NATIVE_DMABUF
/* Direct-output derivative. Control packets keep the same layout. RAW_READ
 * separately exposes64B metadata and payload-only C2H to a shared frame. */
#define TAAU_MAILBOX_BYTES 3072u
#define TAAU_MAILBOX_PAYLOAD 3008u
#define TAAU_MAILBOX_REQUEST UINT32_C(0x34514d54)
#define TAAU_MAILBOX_REPLY UINT32_C(0x34524d54)
#define TAAU_MAILBOX_VERSION 4u
#elif defined(TAAU_NATIVE_READ_BATCH) && TAAU_NATIVE_READ_BATCH
/* Opt-in wire protocol. Never send this packet to a native-v1 image: its
 * distinct magic/version and fixed3072B descriptor require matching RTL. */
#define TAAU_MAILBOX_BYTES 3072u
#define TAAU_MAILBOX_PAYLOAD 3008u
#define TAAU_MAILBOX_REQUEST UINT32_C(0x33514d54)
#define TAAU_MAILBOX_REPLY UINT32_C(0x33524d54)
#define TAAU_MAILBOX_VERSION 3u
#else
#define TAAU_MAILBOX_BYTES 1024u
#define TAAU_MAILBOX_PAYLOAD 960u
#define TAAU_MAILBOX_REQUEST UINT32_C(0x31514d54)
#define TAAU_MAILBOX_REPLY UINT32_C(0x31524d54)
#define TAAU_MAILBOX_VERSION 1u
#endif
#define TAAU_MAILBOX_RANGE_BYTES (21u * 3008u)
enum taau_mailbox_opcode { TAAU_MB_OPEN=1, TAAU_MB_CLOSE=2, TAAU_MB_WRITE=3,
    TAAU_MB_READ=4, TAAU_MB_CONFIG=5, TAAU_MB_EXEC=6, TAAU_MB_RELEASE=7,
    TAAU_MB_PROFILE=8, TAAU_MB_RAW_READ=9, TAAU_MB_READ_RANGE=10,
    TAAU_MB_READ_STREAM=12 };
enum taau_mailbox_status { TAAU_MB_BUSY=1, TAAU_MB_DONE=2, TAAU_MB_ERROR=3 };
/* Logical wire bytes are little endian. CRC is reflected IEEE CRC32 over all
 * TAAU_MAILBOX_BYTES bytes with word14 zero, initial/final xor FFFFFFFF. Unused payload and
 * word15 must be zero; this is a mailbox protocol, not a kernel ioctl ABI. */
static inline uint32_t taau_mb_get(const unsigned char *p, unsigned word)
{
    p += word*4u;
    return (uint32_t)p[0] | (uint32_t)p[1]<<8 | (uint32_t)p[2]<<16 | (uint32_t)p[3]<<24;
}
static inline void taau_mb_put(unsigned char *p, unsigned word, uint32_t v)
{
    p += word*4u;
    p[0]=(unsigned char)v;p[1]=(unsigned char)(v>>8);p[2]=(unsigned char)(v>>16);p[3]=(unsigned char)(v>>24);
}
static inline uint32_t taau_mb_crc_step(uint32_t crc, unsigned char byte)
{
    return taau_payload_crc_step(crc, byte);
}
static inline uint32_t taau_mb_crc(const unsigned char *p)
{
    static const unsigned char zero_crc[4] = {0};
    /* Word14 contributes four zero bytes, including when resealing a packet. */
    uint32_t crc = taau_payload_crc_update_cached(UINT32_MAX, p, 56u);
    crc = taau_payload_crc_update_cached(crc, zero_crc, sizeof zero_crc);
    crc = taau_payload_crc_update_cached(crc, p + 60u, TAAU_MAILBOX_BYTES - 60u);
    return crc ^ UINT32_MAX;
}
/* Read coherent DMA memory in place. Bytes beyond the declared payload are
 * canonical zero padding in the immutable FPGA packet, never host pixels. */
static inline uint32_t taau_mb_crc_direct(const unsigned char *header,
    volatile const unsigned char *pixels, size_t bytes)
{
    uint32_t crc=UINT32_MAX;
    for (size_t i=0;i<TAAU_MAILBOX_BYTES;++i) {
        unsigned char byte=0;
        if (i<TAAU_MAILBOX_HEADER) byte=i>=56u&&i<60u?0:header[i];
        else if (i-TAAU_MAILBOX_HEADER<bytes) byte=pixels[i-TAAU_MAILBOX_HEADER];
        crc=taau_mb_crc_step(crc,byte);
    }
    return crc^UINT32_MAX;
}
static inline void taau_mb_seal(unsigned char *p) { taau_mb_put(p,14,taau_mb_crc(p)); }
/* Append the fixed canonical zero payload to a raw IEEE CRC32 state.
 * CRC update is linear over GF(2). Each row advances one input nibble through
 * TAAU_MAILBOX_PAYLOAD zero bytes using reflected polynomial 0xedb88320.
 * test_taau_reply_zero_crc.py regenerates every entry from that recurrence. */
static inline uint32_t taau_mb_crc_append_zero_payload(uint32_t crc)
{
#if TAAU_MAILBOX_PAYLOAD == 960u
    static const uint32_t zero_tail[8][16] = {
        {
            UINT32_C(0x00000000), UINT32_C(0x6614cd66), UINT32_C(0xcc299acc), UINT32_C(0xaa3d57aa),
            UINT32_C(0x432233d9), UINT32_C(0x2536febf), UINT32_C(0x8f0ba915), UINT32_C(0xe91f6473),
            UINT32_C(0x864467b2), UINT32_C(0xe050aad4), UINT32_C(0x4a6dfd7e), UINT32_C(0x2c793018),
            UINT32_C(0xc566546b), UINT32_C(0xa372990d), UINT32_C(0x094fcea7), UINT32_C(0x6f5b03c1),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0xd7f9c925), UINT32_C(0x7482940b), UINT32_C(0xa37b5d2e),
            UINT32_C(0xe9052816), UINT32_C(0x3efce133), UINT32_C(0x9d87bc1d), UINT32_C(0x4a7e7538),
            UINT32_C(0x097b566d), UINT32_C(0xde829f48), UINT32_C(0x7df9c266), UINT32_C(0xaa000b43),
            UINT32_C(0xe07e7e7b), UINT32_C(0x3787b75e), UINT32_C(0x94fcea70), UINT32_C(0x43052355),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0x12f6acda), UINT32_C(0x25ed59b4), UINT32_C(0x371bf56e),
            UINT32_C(0x4bdab368), UINT32_C(0x592c1fb2), UINT32_C(0x6e37eadc), UINT32_C(0x7cc14606),
            UINT32_C(0x97b566d0), UINT32_C(0x8543ca0a), UINT32_C(0xb2583f64), UINT32_C(0xa0ae93be),
            UINT32_C(0xdc6fd5b8), UINT32_C(0xce997962), UINT32_C(0xf9828c0c), UINT32_C(0xeb7420d6),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0xf41bcbe1), UINT32_C(0x33469183), UINT32_C(0xc75d5a62),
            UINT32_C(0x668d2306), UINT32_C(0x9296e8e7), UINT32_C(0x55cbb285), UINT32_C(0xa1d07964),
            UINT32_C(0xcd1a460c), UINT32_C(0x39018ded), UINT32_C(0xfe5cd78f), UINT32_C(0x0a471c6e),
            UINT32_C(0xab97650a), UINT32_C(0x5f8caeeb), UINT32_C(0x98d1f489), UINT32_C(0x6cca3f68),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0x41458a59), UINT32_C(0x828b14b2), UINT32_C(0xc3ce9eeb),
            UINT32_C(0xde672f25), UINT32_C(0x9f22a57c), UINT32_C(0x5cec3b97), UINT32_C(0x1da9b1ce),
            UINT32_C(0x67bf580b), UINT32_C(0x26fad252), UINT32_C(0xe5344cb9), UINT32_C(0xa471c6e0),
            UINT32_C(0xb9d8772e), UINT32_C(0xf89dfd77), UINT32_C(0x3b53639c), UINT32_C(0x7a16e9c5),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0xcf7eb016), UINT32_C(0x458c666d), UINT32_C(0x8af2d67b),
            UINT32_C(0x8b18ccda), UINT32_C(0x44667ccc), UINT32_C(0xce94aab7), UINT32_C(0x01ea1aa1),
            UINT32_C(0xcd409ff5), UINT32_C(0x023e2fe3), UINT32_C(0x88ccf998), UINT32_C(0x47b2498e),
            UINT32_C(0x4658532f), UINT32_C(0x8926e339), UINT32_C(0x03d43542), UINT32_C(0xccaa8554),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0x41f039ab), UINT32_C(0x83e07356), UINT32_C(0xc2104afd),
            UINT32_C(0xdcb1e0ed), UINT32_C(0x9d41d946), UINT32_C(0x5f5193bb), UINT32_C(0x1ea1aa10),
            UINT32_C(0x6212c79b), UINT32_C(0x23e2fe30), UINT32_C(0xe1f2b4cd), UINT32_C(0xa0028d66),
            UINT32_C(0xbea32776), UINT32_C(0xff531edd), UINT32_C(0x3d435420), UINT32_C(0x7cb36d8b),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0xc4258f36), UINT32_C(0x533a182d), UINT32_C(0x971f971b),
            UINT32_C(0xa674305a), UINT32_C(0x6251bf6c), UINT32_C(0xf54e2877), UINT32_C(0x316ba741),
            UINT32_C(0x979966f5), UINT32_C(0x53bce9c3), UINT32_C(0xc4a37ed8), UINT32_C(0x0086f1ee),
            UINT32_C(0x31ed56af), UINT32_C(0xf5c8d999), UINT32_C(0x62d74e82), UINT32_C(0xa6f2c1b4),
        },
    };
#elif TAAU_MAILBOX_PAYLOAD == 3008u
    static const uint32_t zero_tail[8][16] = {
        {
            UINT32_C(0x00000000), UINT32_C(0x61701bca), UINT32_C(0xc2e03794), UINT32_C(0xa3902c5e),
            UINT32_C(0x5eb16969), UINT32_C(0x3fc172a3), UINT32_C(0x9c515efd), UINT32_C(0xfd214537),
            UINT32_C(0xbd62d2d2), UINT32_C(0xdc12c918), UINT32_C(0x7f82e546), UINT32_C(0x1ef2fe8c),
            UINT32_C(0xe3d3bbbb), UINT32_C(0x82a3a071), UINT32_C(0x21338c2f), UINT32_C(0x404397e5),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0xa1b4a3e5), UINT32_C(0x9818418b), UINT32_C(0x39ace26e),
            UINT32_C(0xeb418557), UINT32_C(0x4af526b2), UINT32_C(0x7359c4dc), UINT32_C(0xd2ed6739),
            UINT32_C(0x0df20cef), UINT32_C(0xac46af0a), UINT32_C(0x95ea4d64), UINT32_C(0x345eee81),
            UINT32_C(0xe6b389b8), UINT32_C(0x47072a5d), UINT32_C(0x7eabc833), UINT32_C(0xdf1f6bd6),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0x1be419de), UINT32_C(0x37c833bc), UINT32_C(0x2c2c2a62),
            UINT32_C(0x6f906778), UINT32_C(0x74747ea6), UINT32_C(0x585854c4), UINT32_C(0x43bc4d1a),
            UINT32_C(0xdf20cef0), UINT32_C(0xc4c4d72e), UINT32_C(0xe8e8fd4c), UINT32_C(0xf30ce492),
            UINT32_C(0xb0b0a988), UINT32_C(0xab54b056), UINT32_C(0x87789a34), UINT32_C(0x9c9c83ea),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0x65309ba1), UINT32_C(0xca613742), UINT32_C(0xaf51ace3),
            UINT32_C(0x4fb368c5), UINT32_C(0x2a83f364), UINT32_C(0x85d25f87), UINT32_C(0xe0e2c426),
            UINT32_C(0x9f66d18a), UINT32_C(0xfa564a2b), UINT32_C(0x5507e6c8), UINT32_C(0x30377d69),
            UINT32_C(0xd0d5b94f), UINT32_C(0xb5e522ee), UINT32_C(0x1ab48e0d), UINT32_C(0x7f8415ac),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0xe5bca555), UINT32_C(0x10084ceb), UINT32_C(0xf5b4e9be),
            UINT32_C(0x201099d6), UINT32_C(0xc5ac3c83), UINT32_C(0x3018d53d), UINT32_C(0xd5a47068),
            UINT32_C(0x402133ac), UINT32_C(0xa59d96f9), UINT32_C(0x50297f47), UINT32_C(0xb595da12),
            UINT32_C(0x6031aa7a), UINT32_C(0x858d0f2f), UINT32_C(0x7039e691), UINT32_C(0x958543c4),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0x80426758), UINT32_C(0xdbf5c8f1), UINT32_C(0x5bb7afa9),
            UINT32_C(0x6c9a97a3), UINT32_C(0xecd8f0fb), UINT32_C(0xb76f5f52), UINT32_C(0x372d380a),
            UINT32_C(0xd9352f46), UINT32_C(0x5977481e), UINT32_C(0x02c0e7b7), UINT32_C(0x828280ef),
            UINT32_C(0xb5afb8e5), UINT32_C(0x35eddfbd), UINT32_C(0x6e5a7014), UINT32_C(0xee18174c),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0x691b58cd), UINT32_C(0xd236b19a), UINT32_C(0xbb2de957),
            UINT32_C(0x7f1c6575), UINT32_C(0x16073db8), UINT32_C(0xad2ad4ef), UINT32_C(0xc4318c22),
            UINT32_C(0xfe38caea), UINT32_C(0x97239227), UINT32_C(0x2c0e7b70), UINT32_C(0x451523bd),
            UINT32_C(0x8124af9f), UINT32_C(0xe83ff752), UINT32_C(0x53121e05), UINT32_C(0x3a0946c8),
        },
        {
            UINT32_C(0x00000000), UINT32_C(0x27009395), UINT32_C(0x4e01272a), UINT32_C(0x6901b4bf),
            UINT32_C(0x9c024e54), UINT32_C(0xbb02ddc1), UINT32_C(0xd203697e), UINT32_C(0xf503faeb),
            UINT32_C(0xe3759ae9), UINT32_C(0xc475097c), UINT32_C(0xad74bdc3), UINT32_C(0x8a742e56),
            UINT32_C(0x7f77d4bd), UINT32_C(0x58774728), UINT32_C(0x3176f397), UINT32_C(0x16766002),
        },
    };
#else
#error Unsupported mailbox zero-payload length
#endif
    return zero_tail[0][crc & 15u] ^ zero_tail[1][(crc >> 4) & 15u] ^
           zero_tail[2][(crc >> 8) & 15u] ^ zero_tail[3][(crc >> 12) & 15u] ^
           zero_tail[4][(crc >> 16) & 15u] ^ zero_tail[5][(crc >> 20) & 15u] ^
           zero_tail[6][(crc >> 24) & 15u] ^ zero_tail[7][crc >> 28];
}
static inline uint32_t taau_mb_zero_payload_crc(const unsigned char *p)
{
    static const unsigned char zero_crc[4] = {0};
    uint32_t crc = taau_payload_crc_update_cached(UINT32_MAX, p, 56u);
    crc = taau_payload_crc_update_cached(crc, zero_crc, sizeof zero_crc);
    crc = taau_payload_crc_update_cached(crc, p + 60u, 4u);
    return taau_mb_crc_append_zero_payload(crc) ^ UINT32_MAX;
}
static inline int taau_mb_valid_reply(const unsigned char *p, size_t bytes)
{
    if(bytes!=TAAU_MAILBOX_BYTES || taau_mb_get(p,0)!=TAAU_MAILBOX_REPLY ||
       (taau_mb_get(p,1)>>16)!=TAAU_MAILBOX_VERSION || taau_mb_get(p,15) ||
       taau_mb_get(p,7)>TAAU_MAILBOX_PAYLOAD)return 0;
    static const unsigned char zero_padding[TAAU_MAILBOX_PAYLOAD] = {0};
    const uint32_t payload_bytes = taau_mb_get(p, 7);
    if (memcmp(p + TAAU_MAILBOX_HEADER + payload_bytes, zero_padding,
               TAAU_MAILBOX_PAYLOAD - payload_bytes)) return 0;
    /* The whole unused tail is checked before using its canonical value in
     * the CRC. Nonempty payloads retain the complete packet CRC path. */
    const uint32_t crc = payload_bytes ? taau_mb_crc(p) : taau_mb_zero_payload_crc(p);
    return taau_mb_get(p, 14) == crc;
}
#endif
