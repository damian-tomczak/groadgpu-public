#ifndef MYGPU_DESCRIPTOR_TRACE_H
#define MYGPU_DESCRIPTOR_TRACE_H

#include <stddef.h>
#include <stdint.h>

/* Export a finalized KMD snapshot only after its output fence has signaled. */
int mygpu_descriptor_trace_write(const char *path, const void *data,
                                 size_t size, uint64_t user_cookie);

#endif
