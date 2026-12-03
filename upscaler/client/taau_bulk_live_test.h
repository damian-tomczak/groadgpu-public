/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_BULK_LIVE_TEST_H
#define GROAD_TAAU_BULK_LIVE_TEST_H
#include "taau_bulk_live.h"
#include "taau_native_dma_test.h"
int taau_bulk_live_create_with_io(struct taau_live **, const char *,
    uint32_t, uint32_t, uint32_t, uint32_t,
    const struct taau_native_dma_io *, uint64_t nonce);
#endif
