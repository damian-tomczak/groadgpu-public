/* Tang bounded transport control v1. Not the canonical diagnostic BAR0 ABI.
 * BAR4 decoding and board composition exist in the derived active source
 * variant; physical qualification is still required. All registers
 * and DMA marker words are little-endian. Read/write MMIO with kernel accessors.
 * This header does not authorize userspace to submit arbitrary DMA addresses.
 */
#ifndef GROAD_TAAU_CONTROL_H
#define GROAD_TAAU_CONTROL_H
#include <linux/types.h>

#define TAAU_CTL_MAGIC_VALUE       0x55415447u
#define TAAU_CTL_VERSION_VALUE     0x00010000u
#define TAAU_CTL_CAP_BOUNDED_DMA   0x00000001u
#define TAAU_CTL_CAP_ORDERED_MARKER 0x00000002u
#define TAAU_CTL_MAX_BYTES         1024u
#define TAAU_CTL_MARKER_BYTES      64u
#define TAAU_CTL_MARKER_COMMIT_WORD 8u

#define TAAU_CTL_MAGIC          0x000u
#define TAAU_CTL_VERSION        0x004u
#define TAAU_CTL_CAPABILITIES   0x008u
#define TAAU_CTL_MAX_CHUNK      0x00cu
#define TAAU_CTL_STATUS         0x010u
#define TAAU_CTL_REJECT         0x014u
#define TAAU_CTL_EPOCH_LO       0x018u
#define TAAU_CTL_EPOCH_HI       0x01cu
#define TAAU_CTL_ENABLE         0x020u
#define TAAU_CTL_ACCEPTED_SEQ   0x024u
#define TAAU_CTL_DONE_SEQ       0x028u
#define TAAU_CTL_DONE_ERROR     0x02cu
#define TAAU_CTL_DONE_BYTES     0x030u
#define TAAU_CTL_DONE_TAG       0x034u
#define TAAU_CTL_DONE_ACK       0x038u
#define TAAU_CTL_DDR_BYTES      0x03cu
#define TAAU_CTL_DIRECTION      0x040u
#define TAAU_CTL_HOST_LO        0x044u
#define TAAU_CTL_HOST_HI        0x048u
#define TAAU_CTL_DDR_ADDR       0x04cu
#define TAAU_CTL_BYTES          0x050u
#define TAAU_CTL_TAG            0x054u
#define TAAU_CTL_MARKER_LO      0x058u
#define TAAU_CTL_MARKER_HI      0x05cu
#define TAAU_CTL_SUBMIT         0x060u
#define TAAU_CTL_ACK_EPOCH_LO   0x064u
#define TAAU_CTL_ACK_EPOCH_HI   0x068u
#define TAAU_CTL_HOST_ACK       0x06cu
#define TAAU_CTL_READY          0x070u

#define TAAU_CTL_STATUS_ENABLED 0x01u
#define TAAU_CTL_STATUS_BUSY    0x02u
#define TAAU_CTL_STATUS_DONE    0x04u
#define TAAU_CTL_STATUS_FAULT   0x08u
#define TAAU_CTL_STATUS_MARKER  0x10u
#define TAAU_CTL_STATUS_ACK     0x20u
#define TAAU_CTL_H2C            0u
#define TAAU_CTL_C2H            1u

enum taau_control_reject {
    TAAU_REJECT_NONE=0, TAAU_REJECT_ACCESS=1, TAAU_REJECT_BUSY=2,
    TAAU_REJECT_SESSION=3, TAAU_REJECT_SEQUENCE=4,
    TAAU_REJECT_DESCRIPTOR=5, TAAU_REJECT_ACK=6, TAAU_REJECT_EPOCH=7
};

/* Pure validation of an already snapshotted, CPU-endian marker. Caller MUST
 * first observe READ_ONCE(commit)==sequence, then dma_rmb(), then read/convert
 * the body. The device emits body and commit in separate ordered PCIe writes.
 * A match alone does not acknowledge the device or make timeout recovery safe.
 */
static inline int taau_marker_matches(const __u32 words[16], __u64 epoch,
                                      __u32 sequence, __u16 tag)
{
    return epoch && sequence && words[8]==sequence &&
        words[0]==TAAU_CTL_MAGIC_VALUE && words[1]==1 &&
        words[2]==(__u32)epoch && words[3]==(__u32)(epoch>>32) &&
        words[4]==sequence && words[5]==0 && words[6]==tag && words[7]==0;
}
#endif
