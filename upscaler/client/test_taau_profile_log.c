/* Observation failures must not replace a device outcome or consume a signal
 * which was already pending before the logger was called. No hardware. */
#define _POSIX_C_SOURCE 200809L
#include "taau_profile_log.h"
#include "taau_profile_support.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
static unsigned checks;
#define CHECK(x) do { ++checks; if (!(x)) { fprintf(stdout,"profile-log line %d: %s\n",__LINE__,#x); exit(1); } } while(0)
int main(void)
{
    int saved=dup(STDERR_FILENO);CHECK(saved>=0);
    int pipefd[2];CHECK(!pipe(pipefd));CHECK(!close(pipefd[0]));
    CHECK(dup2(pipefd[1],STDERR_FILENO)>=0);CHECK(!close(pipefd[1]));
    errno=EDOM;taau_profile_log_line("test\n",5);CHECK(errno==EDOM); /* no reader: default SIGPIPE must survive */
    sigset_t one,old,pending;CHECK(!sigemptyset(&one));CHECK(!sigaddset(&one,SIGPIPE));
    CHECK(!pthread_sigmask(SIG_BLOCK,&one,&old));CHECK(!raise(SIGPIPE));
    CHECK(!sigpending(&pending)&&sigismember(&pending,SIGPIPE)==1);
    errno=ERANGE;taau_profile_log_line("test\n",5);CHECK(errno==ERANGE);
    CHECK(!sigpending(&pending)&&sigismember(&pending,SIGPIPE)==1);
    const struct timespec zero={0,0};CHECK(sigtimedwait(&one,NULL,&zero)==SIGPIPE);
    CHECK(!pthread_sigmask(SIG_SETMASK,&old,NULL));
    CHECK(!close(STDERR_FILENO));errno=EILSEQ;taau_profile_log_line("test\n",5);CHECK(errno==EILSEQ);
    CHECK(dup2(saved,STDERR_FILENO)>=0);CHECK(!close(saved));
    struct taau_profile_line line;taau_profile_line_init(&line);
    char too_large[TAAU_PROFILE_LINE_BYTES+1u];memset(too_large,'x',sizeof too_large-1u);too_large[sizeof too_large-1u]=0;
    errno=ENOENT;taau_profile_line_add(&line,"%s",too_large);CHECK(errno==ENOENT&&!line.valid);
    taau_profile_line_emit(&line);CHECK(errno==ENOENT);
    uint64_t n=UINT64_MAX-3;bool overflow=false;taau_profile_add(&n,4,&overflow);CHECK(overflow&&n==UINT64_MAX);
    overflow=false;n=10;taau_profile_add(&n,4,&overflow);CHECK(!overflow&&n==14);
    errno=EDOM;CHECK(!taau_profile_clock(NULL,&n)&&n>0&&errno==EDOM);
    printf("PASS bounded profile logger: %u checks; broken pipe, pending signal, closed FD, truncation, errno and saturating addition. No hardware.\n",checks);
    return 0;
}
