/* SPDX-License-Identifier: GPL-2.0 */
/* Dependency injection for pure tests; not a device ABI. */
#ifndef GROAD_TAAU_LIVE_TEST_H
#define GROAD_TAAU_LIVE_TEST_H
#include "taau_live.h"
#include <sys/stat.h>
#include "../include/taau_profile.h"
struct taau_live_io {
    void *opaque;
    int (*open)(void *, const char *, int);
    int (*close)(void *, int);
    int (*fstat)(void *, int, struct stat *);
    int (*ioctl)(void *, int, unsigned long, void *);
};
struct taau_live_present_hooks {
    void *opaque;
    int (*buffer)(void *, unsigned, struct taau_present_buffer *);
    int (*begin)(void *, unsigned, uint64_t);
    int (*download)(void *, unsigned, uint32_t, uint32_t);
    int (*end)(void *, unsigned, uint64_t, int);
};
void taau_live_set_present_hooks(struct taau_live *,
                                 const struct taau_live_present_hooks *);
/* Optional CPU profiling hooks. They never enter a kernel ioctl ABI. The
 * native backend installs these after creation; software-only profiling never
 * calls hardware(). Tests may substitute an independent observation clock. */
struct taau_live_profile_hooks {
    void *opaque;
    void (*begin)(void *, uint64_t);
    void (*end)(void *, int, int);
    int (*hardware)(void *, uint64_t, uint32_t, struct taau_hw_profile *);
};
void taau_live_set_profile_hooks(struct taau_live *, const struct taau_live_profile_hooks *);
void taau_live_set_profile_clock_for_test(struct taau_live *,
                                         int (*)(void *, uint64_t *), void *);
/* Private userspace backend capacity. The BAR4 kernel UAPI remains1024B. */
#define TAAU_LIVE_MAX_XFER_BYTES 8192u
#define TAAU_LIVE_BULK_XFER_BYTES 8128u
#define TAAU_LIVE_READ_BATCH_XFER_BYTES 3008u
int taau_live_create_with_io(struct taau_live **out, const char *device,
                            uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                            const struct taau_live_io *io);
/* Private backend preference; public transport/wire limits remain unchanged. */
int taau_live_create_with_io_limit(struct taau_live **out, const char *device,
                                  uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                                  const struct taau_live_io *io, uint32_t xfer_limit);
/* Explicit packet shim: it owns physical DMA/TLP boundaries; its FPGA
 * backend converts a logical DDR span into aligned words. Kernel UAPI callers
 * must use create_with_io[_limit], which retains logical4KiB page cuts.
 * This private constructor accepts <=1024B or the explicit3008B read-batch
 * payload. The kernel transport retains its1024B ABI. */
int taau_live_create_with_packet_io_limit(struct taau_live **out, const char *device,
                                         uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh,
                                         const struct taau_live_io *io, uint32_t xfer_limit);
#endif
