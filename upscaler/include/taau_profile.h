/* Optional native-v1 profiling extension. Existing frame/kernel ABI is unchanged.
 * PROFILE (opcode 8) is supported only by the explicit profiling FPGA variant.
 * Encode/decode payload words as little endian; never copy this struct on wire. */
#ifndef GROAD_TAAU_PROFILE_H
#define GROAD_TAAU_PROFILE_H
#include <stdint.h>

#define TAAU_PROFILE_MAGIC UINT32_C(0x31465054) /* bytes "TPF1" */
#define TAAU_PROFILE_VERSION 1u
#define TAAU_PROFILE_METADATA_WORDS 8u
#define TAAU_PROFILE_COUNTER_COUNT 12u
#define TAAU_PROFILE_WORDS 20u
#define TAAU_PROFILE_BYTES 80u
#define TAAU_PROFILE_CLOCK_HZ 50000000u /* Nominal engine domain, not a measurement. */

#define TAAU_PROFILE_FLAG_VALID 1u
#define TAAU_PROFILE_FLAG_COMPLETE 2u
#define TAAU_PROFILE_FLAG_ERROR 4u
#define TAAU_PROFILE_FLAG_CANCELED 8u
#define TAAU_PROFILE_FLAG_OVERFLOW 16u
/* Engine counters count accepted 64-bit word requests. The opt-in row-stream
 * engine reads each packed input pair once and packs two output pixels per
 * write; history remains one 64-bit write per pixel. This scope flag does not
 * change the 80-byte/version 1 payload or any frame/kernel ABI. A new client
 * still accepts older profiles without this flag. */
#define TAAU_PROFILE_FLAG_ROW_STREAM 32u
#define TAAU_PROFILE_KNOWN_FLAGS 63u

enum taau_profile_counter {
    TAAU_PROFILE_FRAME_CYCLES = 0,
    TAAU_PROFILE_ENGINE_CYCLES = 1,
    TAAU_PROFILE_ENGINE_REQ_STALL_CYCLES = 2,
    TAAU_PROFILE_ENGINE_RSP_WAIT_CYCLES = 3,
    TAAU_PROFILE_ENGINE_OTHER_CYCLES = 4,
    TAAU_PROFILE_BACKEND_REQ_STALL_CYCLES = 5,
    TAAU_PROFILE_BACKEND_RSP_WAIT_CYCLES = 6,
    TAAU_PROFILE_ENGINE_READS = 7,
    TAAU_PROFILE_ENGINE_WRITES = 8,
    TAAU_PROFILE_BACKEND_READS = 9,
    TAAU_PROFILE_BACKEND_WRITES = 10,
    TAAU_PROFILE_CACHE_CLEAR_WAIT_CYCLES = 11
};

struct taau_hw_profile {
    uint32_t flags;
    uint32_t nominal_clock_hz;
    uint64_t frame_id;
    uint32_t frame_sequence;
    uint32_t counters[TAAU_PROFILE_COUNTER_COUNT];
};

#endif
