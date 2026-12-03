#!/usr/bin/env python3
"""Test the exact pause_poll with a nanosleep stub. No device or real sleep."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

FIXTURE = r'''
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <time.h>
#include "taau_native_mailbox.h"
struct test_io {
    void *opaque;
    int (*pause)(void *);
};
struct native_client {
    const struct test_io *test_io;
    struct { uint64_t pause_ns; } profile;
    bool fault;
    unsigned aborts;
};
static unsigned checks, sleeps, callbacks;
static int sleep_error, callback_error;
static bool disturb_profile_errno;
static long requested;
#define CHECK(condition) do { ++checks; assert(condition); } while(0)
static int fake_nanosleep(const struct timespec *requested_time, struct timespec *remaining)
{
    CHECK(requested_time->tv_sec == 0 && !remaining);
    requested = requested_time->tv_nsec;
    ++sleeps;
    if (sleep_error) { errno=sleep_error; return -1; }
    return 0;
}
static int fake_pause(void *opaque)
{
    CHECK(opaque == &callbacks);
    ++callbacks;
    if (callback_error) { errno=callback_error; return -1; }
    return 0;
}
#define nanosleep fake_nanosleep
PAUSE_FUNCTION
#undef nanosleep
static uint64_t profile_tick(struct native_client *c) { (void)c; return 0; }
static void profile_elapsed(struct native_client *c,uint64_t *total,uint64_t before)
{ (void)c; (void)total; (void)before; if(disturb_profile_errno)errno=ERANGE; }
static int failure(struct native_client *c,int error)
{ c->fault=true; ++c->aborts; errno=error; return -1; }
static int call_pause(struct native_client *c,unsigned op,unsigned poll)
{
PAUSE_CALLSITE
    return 0;
}

int main(void)
{
    const unsigned positions[] = {0,1,7,8,31,32,100};
    const struct test_io io = {&callbacks, fake_pause};
    struct native_client real = {.test_io=NULL}, injected = {.test_io=&io};
    for (unsigned op=1;op<=11;++op) {
        const bool direct = op==TAAU_MB_RAW_READ || op==TAAU_MB_READ_RANGE;
        const bool read = direct || op==TAAU_MB_READ;
        const unsigned hot = direct ? 0u : read ? 1u : op==TAAU_MB_WRITE ? 32u : 8u;
        for (unsigned index=0;index<sizeof positions/sizeof positions[0];++index) {
            const unsigned poll=positions[index];
            const bool paused=op==TAAU_MB_EXEC || poll>=hot;
            const long expected=op==TAAU_MB_EXEC ? 1000000L : !read ? 100000L :
                TAAU_MAILBOX_VERSION==5u && op==TAAU_MB_READ_RANGE ? 10000L : 20000L;
            sleeps=callbacks=0; requested=-1; sleep_error=callback_error=0; errno=EDOM;
            CHECK(!pause_poll(&real,op,poll));
            CHECK(sleeps==(paused?1u:0u) && callbacks==0 && errno==EDOM);
            CHECK(requested==(paused?expected:-1));
            sleeps=callbacks=0; requested=-1; errno=EDOM;
            CHECK(!pause_poll(&injected,op,poll));
            CHECK(callbacks==(paused?1u:0u) && sleeps==0 && requested==-1 && errno==EDOM);
        }
    }
    // The caller sees the same interrupt/error, rather than an implicit retry.
    const int failures[] = {EINTR,EIO,ETIMEDOUT};
    disturb_profile_errno=true;
    for (unsigned index=0;index<sizeof failures/sizeof failures[0];++index) {
        sleeps=callbacks=0; sleep_error=failures[index]; real.fault=false; real.aborts=0; errno=0;
        CHECK(call_pause(&real,TAAU_MB_READ_RANGE,0)==-1);
        CHECK(sleeps==1 && callbacks==0 && errno==failures[index] && real.fault && real.aborts==1);
        sleep_error=0; callback_error=failures[index]; sleeps=callbacks=0; injected.fault=false; injected.aborts=0; errno=0;
        CHECK(call_pause(&injected,TAAU_MB_READ_RANGE,0)==-1);
        CHECK(sleeps==0 && callbacks==1 && errno==failures[index] && injected.fault && injected.aborts==1);
    }
    printf("{\"result\":\"pass\",\"checks\":%u,\"wire_version\":%u,\"hardware_executed\":false,\"real_sleeps\":false}\n",checks,TAAU_MAILBOX_VERSION);
    return 0;
}
'''


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=Path)
    args=parser.parse_args()
    root=Path(__file__).resolve().parent
    output=args.output or Path(tempfile.mkdtemp(prefix='native-pause-test-'))
    output.mkdir(parents=True,exist_ok=True)
    if (output/'result.json').exists():
        raise RuntimeError('Use a fresh output directory')
    production=root/'taau_native_live.c'
    original=production.read_bytes()
    function=re.search(r'static int pause_poll\(.*?\n\}(?=\nstatic int failure)',original.decode(),re.S).group(0)
    callsite=re.search(r'        const uint64_t pause_start = profile_tick\(c\);.*?if\(pause_rc\)return failure\(c,pause_error\);',original.decode(),re.S).group(0)
    fixture=FIXTURE.replace('PAUSE_FUNCTION',function).replace('PAUSE_CALLSITE',callsite)
    path=output/'pause_fixture.c';path.write_text(fixture)
    definitions={1:[],3:['-DTAAU_NATIVE_READ_BATCH=1'],4:['-DTAAU_NATIVE_DMABUF=1'],
                 5:['-DTAAU_NATIVE_DMABUF=1','-DTAAU_NATIVE_READ_RANGE=1']}
    runs=[]
    for version,flags in definitions.items():
        binary=output/('v'+str(version))
        command=['cc','-D_POSIX_C_SOURCE=200809L','-std=c11','-O2','-Wall','-Wextra',
                 '-Wpedantic','-Wconversion','-Wshadow','-Werror','-I'+str(root),*flags,
                 str(path),'-o',str(binary)]
        result=subprocess.run(command,text=True,capture_output=True,timeout=30)
        (output/('compile-v'+str(version)+'.log')).write_text(result.stdout+result.stderr)
        result.check_returncode()
        result=subprocess.run([str(binary)],text=True,capture_output=True,timeout=30)
        (output/('v'+str(version)+'.log')).write_text(result.stdout+result.stderr)
        result.check_returncode();runs.append(json.loads(result.stdout))
    assert production.read_bytes()==original
    receipt=dict(result='pass',source_sha256=hashlib.sha256(original).hexdigest(),
        extracted_function_sha256=hashlib.sha256(function.encode()).hexdigest(),
        extracted_callsite_sha256=hashlib.sha256(callsite.encode()).hexdigest(),runs=runs,
        hardware_executed=False,real_sleeps=False,
        limitation='Tests requested legacy sleeps and caller error preservation only. The separate production command-loop fixture checks the exact-WAIT counter and retained polling policy. Hardware latency and throughput require physical measurements.')
    (output/'result.json').write_text(json.dumps(receipt,indent=2)+'\n')
    print(json.dumps(receipt,indent=2))


if __name__=='__main__':
    main()
