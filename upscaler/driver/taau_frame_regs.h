/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_FRAME_REGS_H
#define GROAD_TAAU_FRAME_REGS_H
#define FRAME_WINDOW 0x200
#define FRAME_WINDOW_END 0x400
#define FRAME_TIMEOUT_MS 30000
#define F_MAGIC 0x000
#define F_VERSION 0x004
#define F_CAPS 0x008
#define F_MAX_PIXELS 0x00c
#define F_STATUS 0x010
#define F_REJECT 0x014
#define F_EPOCH_LO 0x018
#define F_EPOCH_HI 0x01c
#define F_ENABLE 0x020
#define F_ACCEPTED_SEQ 0x024
#define F_DONE_SEQ 0x028
#define F_DONE_ERROR 0x02c
#define F_DONE_PIXELS 0x030
#define F_DONE_ID_LO 0x034
#define F_DONE_ID_HI 0x038
#define F_DDR_BYTES 0x03c
#define F_METADATA 0x040
#define F_SUBMIT 0x0a0
#define F_DONE_ACK 0x0a4
#define F_RELEASE 0x0a8
#define F_DONE_BANK 0x0ac
#define F_DONE_BASE 0x0b0
#define F_DONE_STRIDE 0x0b4
#define F_BANKS 0x100
#define F_ENABLED (1u << 0)
#define F_BUSY (1u << 1)
#define F_DONE (1u << 2)
#define F_FAULT (1u << 3)
#define F_OUTPUT_OWNED (1u << 4)
#define F_RETAINED (1u << 5)
#define F_NEXT_BANK (1u << 6)
#define F_PENDING (1u << 7)
#define F_SUBMIT_READY (1u << 8)
#define F_SYSTEM_READY (1u << 9)
#define F_TRANSPORT_BUSY (1u << 10)
#define F_STATUS_MASK 0x7ffu
#endif
