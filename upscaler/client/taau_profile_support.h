/* SPDX-License-Identifier: GPL-2.0 */
/* Observation only: never use these timestamps to control device deadlines. */
#ifndef GROAD_TAAU_PROFILE_SUPPORT_H
#define GROAD_TAAU_PROFILE_SUPPORT_H
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>
static inline bool taau_profile_env(const char *name)
{
    const char *value = getenv(name);
    return value && value[0] == '1' && value[1] == 0;
}
static inline int taau_profile_clock(void *unused, uint64_t *result)
{
    const int saved = errno;
    struct timespec t;
    (void)unused;
    int rc = clock_gettime(CLOCK_MONOTONIC, &t);
    if (!rc) {
        if (t.tv_sec < 0 || t.tv_nsec < 0 || t.tv_nsec >= 1000000000L ||
            (uint64_t)t.tv_sec > (UINT64_MAX - (uint64_t)t.tv_nsec) / UINT64_C(1000000000)) rc = -1;
        else *result = (uint64_t)t.tv_sec * UINT64_C(1000000000) + (uint64_t)t.tv_nsec;
    }
    errno = saved;
    return rc;
}
static inline void taau_profile_add(uint64_t *value, uint64_t n, bool *overflow)
{
    if (n > UINT64_MAX - *value) { *value = UINT64_MAX; *overflow = true; }
    else *value += n;
}
#endif
