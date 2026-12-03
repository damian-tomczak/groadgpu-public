#!/usr/bin/env python3
"""Exact private command-wrapper tests with a fake prctl. No device or real timer changes."""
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
#include <stdarg.h>
#include <stdint.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include "taau_native_mailbox.h"
#include "taau_profile_support.h"
#define NATIVE_LAST_OPCODE 11u
NATIVE_MEASURE
struct native_client {
    const void *test_io;
    struct native_measure profile;
    bool fault;
    unsigned aborts;
};
static unsigned checks, gets, sets, calls;
static unsigned long original, current;
static int get_error, enter_error, restore_error, protocol_error;
static int expected_entry_errno;
static unsigned long expected_command_slack;
#define CHECK(value) do { ++checks; assert(value); } while (0)

static long fake_syscall(long number, ...)
{
    va_list args;
    va_start(args, number);
    const int operation=va_arg(args,int);
    const unsigned long value=va_arg(args,unsigned long);
    CHECK(!va_arg(args,unsigned long));
    CHECK(!va_arg(args,unsigned long));
    CHECK(!va_arg(args,unsigned long));
    va_end(args);
    CHECK(number==SYS_prctl);
    if (operation==PR_GET_TIMERSLACK) {
        ++gets;
        CHECK(!value);
        if (get_error) { errno=get_error; return -1; }
        return (long)current;
    }
    CHECK(operation==PR_SET_TIMERSLACK);
    ++sets;
    if (sets==1) {
        CHECK(value==1UL);
        if (enter_error) { errno=enter_error; return -1; }
    } else {
        CHECK(sets==2 && value==original);
        if (restore_error) { errno=restore_error; return -1; }
    }
    current=value;
    return 0;
}

static uint64_t profile_tick(struct native_client *c) { (void)c; return 0; }
static void profile_elapsed(struct native_client *c,uint64_t *total,uint64_t start)
{ (void)c; (void)total; (void)start; }
static int failure(struct native_client *c,int error)
{ ++c->aborts; c->fault=true; errno=error; return -1; }
static int command_impl(struct native_client *c,unsigned op,uint32_t offset,
    uint32_t arg0,const void *payload,uint32_t count,unsigned char *response)
{
    (void)op; (void)offset; (void)arg0; (void)payload; (void)count; (void)response;
    ++calls;
    CHECK(errno==expected_entry_errno);
    CHECK(current==expected_command_slack);
    if (protocol_error) return failure(c,protocol_error);
    errno=EAGAIN;
    return 0;
}
#define syscall fake_syscall
TIMER_HELPERS
COMMAND_WRAPPER

static struct native_client reset(unsigned long previous)
{
    gets=sets=calls=0;
    get_error=enter_error=restore_error=protocol_error=0;
    original=current=previous;
    expected_entry_errno=EDOM;
    expected_command_slack=previous;
    errno=EDOM;
    return (struct native_client){0};
}
static int run(struct native_client *c,unsigned op)
{ return command(c,op,0,32,NULL,0,NULL); }

int main(void)
{
    CHECK(sizeof(long)>=8);
    struct native_client c=reset(50000);
    const bool v5=TAAU_MAILBOX_VERSION==5u;
    expected_command_slack=v5?1UL:original;
    CHECK(!run(&c,TAAU_MB_READ_RANGE));
    CHECK(current==original && errno==EAGAIN && calls==1 && !c.aborts);
    CHECK(gets==(v5?1u:0u) && sets==(v5?2u:0u));
    if (v5) {
        c=reset((1UL<<35)+123UL);
        expected_command_slack=1;
        CHECK(!run(&c,TAAU_MB_READ_RANGE));
        CHECK(current==original && original>UINT32_MAX && gets==1 && sets==2);
        c=reset(50000); get_error=ENOSYS;
        CHECK(!run(&c,TAAU_MB_READ_RANGE));
        CHECK(gets==1 && !sets && current==original && errno==EAGAIN);
        c=reset(50000); enter_error=EPERM;
        CHECK(!run(&c,TAAU_MB_READ_RANGE));
        CHECK(gets==1 && sets==1 && current==original && errno==EAGAIN);
        for (unsigned long previous=0;previous<=1;++previous) {
            c=reset(previous);
            CHECK(!run(&c,TAAU_MB_READ_RANGE));
            CHECK(gets==1 && !sets && current==original && errno==EAGAIN);
        }
        const int errors[]={EINTR,EILSEQ,ETIMEDOUT,EPROTO,EIO};
        for (unsigned i=0;i<sizeof errors/sizeof errors[0];++i) {
            c=reset(50000); protocol_error=errors[i]; expected_command_slack=1;
            CHECK(run(&c,TAAU_MB_READ_RANGE)==-1 && errno==errors[i]);
            CHECK(current==original && gets==1 && sets==2 && c.aborts==1 && c.fault);
        }
        c=reset(50000); restore_error=EPERM; expected_command_slack=1;
        CHECK(run(&c,TAAU_MB_READ_RANGE)==-1 && errno==EPERM);
        CHECK(current==1 && c.aborts==1 && c.fault && gets==1 && sets==2);
        c=reset(50000); protocol_error=EILSEQ; restore_error=EPERM; expected_command_slack=1;
        CHECK(run(&c,TAAU_MB_READ_RANGE)==-1 && errno==EILSEQ);
        CHECK(c.aborts==1 && c.fault && gets==1 && sets==2);
    }
    for (unsigned op=1;op<=NATIVE_LAST_OPCODE;++op) {
        if (op==TAAU_MB_READ_RANGE) continue;
        c=reset(50000);
        CHECK(!run(&c,op));
        CHECK(!gets && !sets && current==original && errno==EAGAIN);
    }
    c=reset(50000); c.test_io=&c;
    CHECK(!run(&c,TAAU_MB_READ_RANGE));
    CHECK(!gets && !sets && current==original && errno==EAGAIN);
    printf("{\"result\":\"pass\",\"checks\":%u,\"wire_version\":%u,\"hardware_executed\":false,\"real_timer_changes\":false}\n",
           checks,TAAU_MAILBOX_VERSION);
    return 0;
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    output = args.output or Path(tempfile.mkdtemp(prefix='native-timer-slack-test-'))
    output.mkdir(parents=True, exist_ok=True)
    if (output / 'result.json').exists():
        raise RuntimeError('Evidence already exists')
    production = root / 'taau_native_live.c'
    source = production.read_text()
    measure = re.search(r'struct native_measure \{.*?\n\};', source, re.S).group(0)
    helpers = re.search(r'struct native_timer_slack \{.*?(?=\nstatic int command\()', source, re.S).group(0)
    command = re.search(r'static int command\(.*?\n\}(?=\nstatic int profile_reject)', source, re.S).group(0)
    fixture = FIXTURE.replace('NATIVE_MEASURE', measure).replace('TIMER_HELPERS', helpers).replace('COMMAND_WRAPPER', command)
    # The profile helpers in the wrapper are inert stubs. Its scope/return and
    # errno logic are the actual source bytes, not a reimplemented command.
    fixture = '#include <stdio.h>\n' + fixture
    path = output / 'timer_slack_fixture.c'
    path.write_text(fixture)
    runs = []
    for version in (4, 5):
        binary = output / ('test-v' + str(version))
        command_line = ['cc', '-D_POSIX_C_SOURCE=200809L', '-std=c11', '-O2', '-Wall', '-Wextra', '-Wpedantic', '-Wconversion',
                        '-Wshadow', '-Werror', '-DTAAU_NATIVE_DMABUF=1', '-I' + str(root)]
        if version == 5:
            command_line.append('-DTAAU_NATIVE_READ_RANGE=1')
        command_line += [str(path), '-o', str(binary)]
        subprocess.run(command_line, check=True)
        run = subprocess.run([str(binary)], text=True, capture_output=True, check=True)
        (output / ('v' + str(version) + '.log')).write_text(run.stdout + run.stderr)
        runs.append(json.loads(run.stdout))
    digest = lambda value: hashlib.sha256(value).hexdigest()
    assert production.read_text() == source, 'Production source changed during tests'
    result = dict(result='pass', hardware_executed=False, real_timer_changes=False,
                  source_sha256=digest(source.encode()), fixture_sha256=digest(fixture.encode()), runs=runs,
                  scope='Exact extracted timer helpers/command wrapper; fake syscall and semantic command returns')
    with (output / 'result.json').open('x') as stream:
        json.dump(result, stream, indent=2)
        stream.write('\n')
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
