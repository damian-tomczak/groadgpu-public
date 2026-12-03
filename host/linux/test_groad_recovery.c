/* SPDX-License-Identifier: GPL-2.0 */
/* Fault injection against the exact portable MMIO protocol used by the KMD. */
#include <assert.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>

#include "../../third_party/dma_ip_drivers/XDMA/linux-kernel/xdma/groad_recovery.h"

struct mock {
	unsigned int magic, initial, final, generation, reason;
	unsigned int delay, writes, reads;
	unsigned long long now, requested;
	int advance;
};

static unsigned int read_reg(void *opaque, unsigned int reg)
{
	struct mock *mock = opaque;
	int complete = mock->writes && mock->now - mock->requested >= mock->delay;

	mock->reads++;
	switch (reg) {
	case GROAD_RECOVERY_MAGIC_REG:
		return mock->magic;
	case GROAD_RECOVERY_STATUS_REG:
		return !mock->writes ? mock->initial : complete ? mock->final :
			GROAD_RECOVERY_BUSY | GROAD_RECOVERY_ISOLATE;
	case GROAD_RECOVERY_GENERATION_REG:
		return mock->generation + (complete && mock->advance ? 1u : 0u);
	case GROAD_RECOVERY_REASON_REG:
		return mock->reason;
	default:
		/* Accesses to renderer offset 0x10000 would fail this mock. */
		assert(0);
		return 0;
	}
}

static void write_reg(void *opaque, unsigned int reg, unsigned int value)
{
	struct mock *mock = opaque;

	assert(reg == GROAD_RECOVERY_CONTROL_REG && value == 1u);
	assert(mock->writes == 0); /* Never repeat a possibly accepted reset. */
	mock->writes++;
	mock->requested = mock->now;
}

static unsigned long long milliseconds(void *opaque)
{
	return ((struct mock *)opaque)->now;
}

static void wait_tick(void *opaque)
{
	((struct mock *)opaque)->now++;
}

static const struct groad_recovery_io io = {
	read_reg, write_reg, milliseconds, wait_tick,
};

static struct mock normal(void)
{
	struct mock mock;

	memset(&mock, 0, sizeof(mock));
	mock.magic = GROAD_RECOVERY_MAGIC;
	mock.final = GROAD_RECOVERY_DONE | GROAD_RECOVERY_DRAINED;
	mock.generation = 41u;
	mock.delay = 3;
	mock.advance = 1;
	return mock;
}

static unsigned int cases;

static struct groad_recovery_result run(struct mock *mock,
					 enum groad_recovery_outcome expected,
					 unsigned int writes)
{
	struct groad_recovery_result result;
	unsigned long long start = mock->now;

	assert(groad_recovery_attempt(&io, mock, 10, &result) == expected);
	assert(mock->writes == writes);
	assert(mock->now - start <= 10);
	cases++;
	return result;
}

int main(void)
{
	struct mock mock;
	struct groad_recovery_result result;
	unsigned int bit, reason;

	mock = normal();
	result = run(&mock, GROAD_RECOVERY_OK, 1);
	assert(result.before == 41 && result.after == 42);
	/* A stale DONE before REQUEST is harmless only if generation changes. */
	mock = normal();
	mock.initial = GROAD_RECOVERY_DONE | GROAD_RECOVERY_DRAINED;
	run(&mock, GROAD_RECOVERY_OK, 1);
	mock = normal();
	mock.generation = UINT_MAX;
	result = run(&mock, GROAD_RECOVERY_OK, 1);
	assert(result.after == 0);
	mock = normal();
	mock.now = ULLONG_MAX - 1u;
	run(&mock, GROAD_RECOVERY_OK, 1);
	/* No magic means no register writes, including legacy renderer images. */
	mock = normal(); mock.magic = 0;
	run(&mock, GROAD_RECOVERY_UNSUPPORTED, 0);
	mock = normal(); mock.magic = UINT_MAX;
	run(&mock, GROAD_RECOVERY_UNSUPPORTED, 0);
	for (bit = 1; bit <= GROAD_RECOVERY_BRIDGE_FAULT; bit <<= 1) {
		if (!(bit & GROAD_RECOVERY_UNSAFE))
			continue;
		mock = normal(); mock.initial = bit;
		run(&mock, GROAD_RECOVERY_REJECTED, 0);
	}
	/* Missing ACK, stale generation and reset held never become success. */
	mock = normal(); mock.advance = 0;
	run(&mock, GROAD_RECOVERY_TIMED_OUT, 1);
	mock = normal(); mock.final = GROAD_RECOVERY_DRAINED;
	run(&mock, GROAD_RECOVERY_TIMED_OUT, 1);
	mock = normal(); mock.delay = 11;
	run(&mock, GROAD_RECOVERY_TIMED_OUT, 1);
	for (bit = 1; bit <= GROAD_RECOVERY_RESET_HELD; bit <<= 1) {
		if (!(bit & (GROAD_RECOVERY_BUSY | GROAD_RECOVERY_ISOLATE |
			      GROAD_RECOVERY_RESET_HELD)))
			continue;
		mock = normal(); mock.final |= bit;
		run(&mock, GROAD_RECOVERY_TIMED_OUT, 1);
	}
	for (reason = 1; reason <= 4; ++reason) {
		mock = normal(); mock.final = GROAD_RECOVERY_FAILED;
		mock.reason = reason;
		result = run(&mock, GROAD_RECOVERY_REJECTED, 1);
		assert(result.reason == reason);
	}
	mock = normal(); mock.final |= GROAD_RECOVERY_BRIDGE_FAULT;
	run(&mock, GROAD_RECOVERY_REJECTED, 1);
	mock = normal(); mock.final = UINT_MAX;
	run(&mock, GROAD_RECOVERY_REJECTED, 1);
	/* Exact deadline is accepted only with a complete, safe handshake. */
	mock = normal(); mock.delay = 10;
	run(&mock, GROAD_RECOVERY_OK, 1);

	assert(groad_context_health(0, 0, 0, 0, 7, 7) == GROAD_CONTEXT_AVAILABLE);
	assert(groad_context_health(0, 0, 1, 0, 7, 7) == GROAD_CONTEXT_LOST);
	assert(groad_context_health(0, 0, 0, 0, 8, 7) == GROAD_CONTEXT_LOST);
	assert(groad_context_health(0, 0, 0, 0, 8, 8) == GROAD_CONTEXT_AVAILABLE);
	assert(groad_context_health(0, 1, 0, 0, 8, 8) == GROAD_CONTEXT_LOST);
	assert(groad_context_health(0, 0, 0, 1, 8, 8) == GROAD_CONTEXT_CANCELLED);
	assert(groad_context_health(1, 0, 0, 0, 8, 8) == GROAD_CONTEXT_OFFLINE);
	printf("PASS: %u recovery fault cases + 7 context lifecycle cases\n", cases);
	return 0;
}
