/* SPDX-License-Identifier: GPL-2.0 */
#ifndef __GROAD_RECOVERY_H__
#define __GROAD_RECOVERY_H__

/* Independent diagnostics aperture, NOT renderer BAR + 0x10000. */
#define GROAD_RECOVERY_MAGIC_REG 0x0a0u
#define GROAD_RECOVERY_CONTROL_REG 0x0a4u
#define GROAD_RECOVERY_STATUS_REG 0x0a8u
#define GROAD_RECOVERY_GENERATION_REG 0x0acu
#define GROAD_RECOVERY_REASON_REG 0x0b0u
#define GROAD_RECOVERY_MAGIC 0x47524331u
#define GROAD_RECOVERY_BUSY (1u << 0)
#define GROAD_RECOVERY_DONE (1u << 1)
#define GROAD_RECOVERY_FAILED (1u << 2)
#define GROAD_RECOVERY_ISOLATE (1u << 3)
#define GROAD_RECOVERY_RESET_HELD (1u << 4)
#define GROAD_RECOVERY_DRAINED (1u << 5)
#define GROAD_RECOVERY_BRIDGE_FAULT (1u << 6)
#define GROAD_RECOVERY_UNSAFE (GROAD_RECOVERY_BUSY | GROAD_RECOVERY_FAILED | \
	GROAD_RECOVERY_ISOLATE | GROAD_RECOVERY_RESET_HELD | \
	GROAD_RECOVERY_BRIDGE_FAULT)

/* Portable MMIO protocol core: used unchanged by the KMD and fault tests. */
struct groad_recovery_io {
	unsigned int (*read)(void *opaque, unsigned int reg);
	void (*write)(void *opaque, unsigned int reg, unsigned int value);
	unsigned long long (*milliseconds)(void *opaque);
	void (*wait)(void *opaque);
};

struct groad_recovery_result {
	unsigned int status;
	unsigned int before;
	unsigned int after;
	unsigned int reason;
};

enum groad_recovery_outcome {
	GROAD_RECOVERY_OK,
	GROAD_RECOVERY_UNSUPPORTED,
	GROAD_RECOVERY_REJECTED,
	GROAD_RECOVERY_TIMED_OUT,
};

enum groad_context_health {
	GROAD_CONTEXT_AVAILABLE,
	GROAD_CONTEXT_OFFLINE,
	GROAD_CONTEXT_LOST,
	GROAD_CONTEXT_CANCELLED,
};

static inline enum groad_context_health groad_context_health(
	int stopping, int wedged, int recovering, int cancelled,
	unsigned long long device_epoch, unsigned long long context_epoch)
{
	if (stopping)
		return GROAD_CONTEXT_OFFLINE;
	if (wedged || recovering || device_epoch != context_epoch)
		return GROAD_CONTEXT_LOST;
	return cancelled ? GROAD_CONTEXT_CANCELLED : GROAD_CONTEXT_AVAILABLE;
}

static inline enum groad_recovery_outcome groad_recovery_attempt(
	const struct groad_recovery_io *io, void *opaque,
	unsigned int timeout_ms, struct groad_recovery_result *result)
{
	unsigned long long start;

	result->status = result->before = result->after = result->reason = 0;
	if (io->read(opaque, GROAD_RECOVERY_MAGIC_REG) != GROAD_RECOVERY_MAGIC)
		return GROAD_RECOVERY_UNSUPPORTED;
	result->before = io->read(opaque, GROAD_RECOVERY_GENERATION_REG);
	result->status = io->read(opaque, GROAD_RECOVERY_STATUS_REG);
	if (result->status & GROAD_RECOVERY_UNSAFE)
		return GROAD_RECOVERY_REJECTED;
	start = io->milliseconds(opaque);
	io->write(opaque, GROAD_RECOVERY_CONTROL_REG, 1u);
	for (;;) {
		result->status = io->read(opaque, GROAD_RECOVERY_STATUS_REG);
		result->after = io->read(opaque, GROAD_RECOVERY_GENERATION_REG);
		if (result->status & (GROAD_RECOVERY_FAILED |
				      GROAD_RECOVERY_BRIDGE_FAULT)) {
			result->reason = io->read(opaque, GROAD_RECOVERY_REASON_REG);
			return GROAD_RECOVERY_REJECTED;
		}
		if ((result->status & GROAD_RECOVERY_DONE) &&
		    !(result->status & GROAD_RECOVERY_UNSAFE) &&
		    result->after != result->before)
			return GROAD_RECOVERY_OK;
		if (io->milliseconds(opaque) - start >= timeout_ms)
			return GROAD_RECOVERY_TIMED_OUT;
		io->wait(opaque);
	}
}

#endif
