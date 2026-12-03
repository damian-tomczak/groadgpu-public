/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_TAAU_NATIVE_DMA_TEST_H
#define GROAD_TAAU_NATIVE_DMA_TEST_H
#include "taau_native_dma.h"
#include <sys/stat.h>
/* Pure-test syscall injection, not a device ABI. */
struct taau_native_dma_io {
    void *opaque;
    int (*open)(void *, const char *, int);
    int (*close)(void *, int);
    int (*fstat)(void *, int, struct stat *);
    int (*ioctl)(void *, int, unsigned long, void *);
    void *(*mmap)(void *, size_t, int);
    int (*munmap)(void *, void *, size_t);
    int64_t (*now_ns)(void *);
    int (*pause)(void *);
};
int taau_native_dma_open_with_io(struct taau_native_dma **, const char *,
                                unsigned, const struct taau_native_dma_io *);
#endif
