/* SPDX-License-Identifier: GPL-2.0 */
/* Optional diagnostics only. No global signal handler or descriptor flag change. */
#ifndef GROAD_TAAU_PROFILE_LOG_H
#define GROAD_TAAU_PROFILE_LOG_H
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

#define TAAU_PROFILE_LINE_BYTES 3072u
struct taau_profile_line {
    char bytes[TAAU_PROFILE_LINE_BYTES];
    size_t used;
    bool valid;
};
static inline void taau_profile_line_init(struct taau_profile_line *line)
{ line->used = 0; line->valid = true; }
#if defined(__GNUC__)
__attribute__((format(printf, 2, 3)))
#endif
static inline void taau_profile_line_add(struct taau_profile_line *line, const char *format, ...)
{
    const int saved = errno;
    if (line->valid) {
        va_list args;
        va_start(args, format);
        const int n = vsnprintf(line->bytes + line->used, sizeof line->bytes - line->used, format, args);
        va_end(args);
        if (n < 0 || (size_t)n >= sizeof line->bytes - line->used) line->valid = false;
        else line->used += (size_t)n;
    }
    errno = saved;
}
static inline void taau_profile_log_line(const char *bytes, size_t count)
{
    const int saved = errno;
    if (!bytes || !count || count >= TAAU_PROFILE_LINE_BYTES) return;
    sigset_t blocked, old, pending;
    sigemptyset(&blocked); sigaddset(&blocked, SIGPIPE);
    if (pthread_sigmask(SIG_BLOCK, &blocked, &old)) { errno = saved; return; }
    if (sigpending(&pending)) {
        (void)pthread_sigmask(SIG_SETMASK, &old, NULL); errno = saved; return;
    }
    const bool was_pending = sigismember(&pending, SIGPIPE) == 1;
    /* One bounded write avoids stdio's persistent ferror flag. A caller-supplied
     * slow/blocking diagnostic destination may still perturb enabled timings. */
    const ssize_t n = write(STDERR_FILENO, bytes, count);
    if (n < 0 && errno == EPIPE && !was_pending) {
        const struct timespec zero = {0, 0};
        while (sigtimedwait(&blocked, NULL, &zero) < 0 && errno == EINTR) {}
    }
    (void)pthread_sigmask(SIG_SETMASK, &old, NULL);
    errno = saved;
}
static inline void taau_profile_line_emit(struct taau_profile_line *line)
{ if (line->valid) taau_profile_log_line(line->bytes, line->used); }
#endif
