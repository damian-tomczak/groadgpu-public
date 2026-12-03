/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_NATIVE_LIVE_H
#define GROAD_TAAU_NATIVE_LIVE_H
#include "taau_live.h"
/* Uses the vendor coherent native-RAM mailbox, not the legacy BAR4 transport.
 * Returns the existing client type; process/destroy retain their public API.
 * Only a matching, CRC-checked OPEN reply accepts the image. A restored1D35
 * autonomous/loopback image is deliberately rejected. No CPU fallback.
 * OPEN/CLOSE reset only an idle mailbox frame session, never PCIe or the host.
 * This bounded v1 uses 1024-byte packets; live frame rate is unmeasured. */
/* GROAD_TANG_NATIVE_DIAGNOSTICS=1 enables native-operation JSON on stderr.
 * It observes existing status reads/CPU packets only; failures retain the
 * original timeout, single ABORT and KMD quarantine/no-retry semantics. */
/* GROAD_TANG_PROFILE=1 emits bounded per-frame CPU wall-time JSON on stderr,
 * with no extra device commands, compatible with existing native-v1 images.
 * GROAD_TANG_HW_PROFILE=1 additionally queries PROFILE opcode8; select only an
 * explicitly matching profiling image. Unsupported/bad replies fail the
 * session with existing abort/quarantine semantics; there is no fallback.
 * Counters use the image's nominal50MHz engine clock, not a measured clock. */
/* Only 640x360 -> 1280x720; other dimensions fail with EINVAL before device access. */
int taau_native_live_create(struct taau_live **out, const char *device,
                            uint32_t input_width, uint32_t input_height,
                            uint32_t output_width, uint32_t output_height);
/* Explicit v4 direct-output firmware and DMA-BUF-capable KMD are required.
 * Surface width/stride are1280/5120, height720..768, with720 content rows.
 * Unsupported firmware fails during OPEN. No legacy fallback is selected.
 */
int taau_native_live_create_present(struct taau_live **out, const char *device,
                                    uint32_t surface_height, uint32_t content_y);
#endif
