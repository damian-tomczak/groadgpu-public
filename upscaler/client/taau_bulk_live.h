/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_BULK_LIVE_H
#define GROAD_TAAU_BULK_LIVE_H
#include "taau_live.h"
/* Uses the vendor coherent native-RAM mailbox, not the legacy BAR4 transport.
 * Returns the existing client type; process/destroy retain their public API.
 * Only a matching, CRC-checked OPEN reply accepts the image. A restored1D35
 * autonomous/loopback image is deliberately rejected. No CPU fallback.
 * OPEN/CLOSE reset only an idle mailbox frame session, never PCIe or the host.
 * This opt-in v2 uses 8192-byte packets; live frame rate is unmeasured. */
/* GROAD_TANG_NATIVE_DIAGNOSTICS=1 enables native-operation JSON on stderr.
 * It observes existing status reads/CPU packets only; failures retain the
 * original timeout, single ABORT and KMD quarantine/no-retry semantics. */
/* Only 640x360 -> 1280x720; other dimensions fail with EINVAL before device access. */
int taau_bulk_live_create(struct taau_live **out, const char *device,
                            uint32_t input_width, uint32_t input_height,
                            uint32_t output_width, uint32_t output_height);
#endif
