/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_NATIVE_LIVE_TEST_H
#define GROAD_TAAU_NATIVE_LIVE_TEST_H
#include "taau_native_live.h"
#include "taau_native_dma_test.h"
int taau_native_live_create_with_io(struct taau_live **, const char *,
    uint32_t, uint32_t, uint32_t, uint32_t,
    const struct taau_native_dma_io *, uint64_t nonce);
int taau_native_live_create_present_with_io(struct taau_live **, const char *,
    uint32_t surface_height, uint32_t content_y,
    const struct taau_native_dma_io *, uint64_t nonce);
#endif
