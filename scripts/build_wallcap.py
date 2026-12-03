#!/usr/bin/env python3
"""Supervise one resource-limited build with an optional suspend-aware deadline."""
import argparse
import ctypes
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import sys
import time

BOOT_DEADLINE = 'GROAD_BUILD_DEADLINE_BOOTTIME_NS'
UTC_DEADLINE = 'GROAD_BUILD_DEADLINE_UTC_NS'
BOOT_ID = 'GROAD_BUILD_DEADLINE_BOOT_ID'
SCOPE_UNIT = 'GROAD_BUILD_SCOPE_UNIT'
MAX_SECONDS = 10800
NO_DEADLINE = 'none'
NSEC_PER_SECOND = 1_000_000_000


def read_clocks():
    return time.clock_gettime_ns(time.CLOCK_BOOTTIME), time.time_ns()


def make_deadline(seconds, environment, now=None, boot_id=None):
    if not 0 <= seconds <= MAX_SECONDS:
        raise ValueError('Build timeout must be an integer from 0 to 10800')
    boot_now, utc_now = read_clocks() if now is None else now
    boot_id = boot_id or Path('/proc/sys/kernel/random/boot_id').read_text().strip()
    inherited_unlimited = (
        environment.get(BOOT_DEADLINE) == environment.get(UTC_DEADLINE) == NO_DEADLINE
    )
    if (BOOT_DEADLINE in environment) != (BOOT_ID in environment):
        raise ValueError('Incomplete inherited build deadline')
    if not inherited_unlimited:
        for name in (BOOT_DEADLINE, UTC_DEADLINE):
            if name in environment and not re.fullmatch(r'[1-9][0-9]{0,24}', environment[name]):
                raise ValueError('Invalid inherited build deadline')
    if BOOT_ID in environment and environment[BOOT_ID] != boot_id:
        raise ValueError('Inherited build deadline belongs to another boot')

    duration = seconds * NSEC_PER_SECOND
    boot_limits = [boot_now + duration] if seconds else []
    utc_limits = [utc_now + duration] if seconds else []
    if not inherited_unlimited:
        if BOOT_DEADLINE in environment:
            boot_limits.append(int(environment[BOOT_DEADLINE]))
        if UTC_DEADLINE in environment:
            utc_limits.append(int(environment[UTC_DEADLINE]))

    boot_end = min(boot_limits, default=None)
    utc_end = min(utc_limits, default=None)
    child_environment = dict(environment)
    if boot_end is None and utc_end is None:
        child_environment.update({BOOT_DEADLINE: NO_DEADLINE, UTC_DEADLINE: NO_DEADLINE, BOOT_ID: boot_id})
        return None, child_environment
    # A caller can supply only an absolute UTC deadline. Derive the timer
    # from its remaining duration when there is no local time limit.
    if boot_end is None:
        boot_end = boot_now + (utc_end - utc_now)
    if utc_end is None:
        utc_end = utc_now + (boot_end - boot_now)
    child_environment.update({BOOT_DEADLINE: str(boot_end), UTC_DEADLINE: str(utc_end), BOOT_ID: boot_id})
    return (boot_end, utc_end), child_environment


def expired(deadline, now):
    return deadline is not None and (now[0] >= deadline[0] or now[1] >= deadline[1])


def open_boottime_timer(deadline_ns):
    class Timespec(ctypes.Structure):
        _fields_ = [('seconds', ctypes.c_long), ('nanoseconds', ctypes.c_long)]
    class Itimerspec(ctypes.Structure):
        _fields_ = [('interval', Timespec), ('value', Timespec)]
    libc = ctypes.CDLL(None, use_errno=True)
    libc.timerfd_create.argtypes = [ctypes.c_int, ctypes.c_int]
    libc.timerfd_create.restype = ctypes.c_int
    libc.timerfd_settime.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.POINTER(Itimerspec), ctypes.c_void_p]
    libc.timerfd_settime.restype = ctypes.c_int
    fd = libc.timerfd_create(time.CLOCK_BOOTTIME, os.O_CLOEXEC | os.O_NONBLOCK)
    if fd < 0:
        raise OSError(ctypes.get_errno(), 'CLOCK_BOOTTIME timerfd unavailable')
    value = Itimerspec(Timespec(0, 0), Timespec(*divmod(deadline_ns, 1000000000)))
    if libc.timerfd_settime(fd, 1, ctypes.byref(value), None) < 0:
        error = ctypes.get_errno()
        os.close(fd)
        raise OSError(error, 'Cannot arm absolute build deadline')
    return fd


def monitor(process, deadline, wait, clock=read_clocks, cancelled=lambda: 0):
    while True:
        signum = cancelled()
        if signum:
            return 128 + signum, 'signal'
        if expired(deadline, clock()):
            return 124, 'deadline'
        code = process.poll()
        if code is not None:
            # Completion and resume can become observable together. Late zero
            # must never qualify an image for the next physical stage.
            if expired(deadline, clock()):
                return 124, 'deadline'
            return code if code >= 0 else 128 - code, 'exit'
        wait()


def kill_process_group(process):
    if process.poll() is None:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def require_unused_scope(unit):
    state = subprocess.run(['systemctl', '--user', 'show', unit, '-p', 'LoadState', '--value'],
                           stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=3)
    if state.stdout.strip() != 'not-found':
        raise RuntimeError('Build scope already exists or its ownership cannot be established: '+unit)


def kill_scope(unit):
    command = ['systemctl', '--user', 'kill', '--signal=KILL', '--kill-whom=all', unit]
    result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=3)
    if result.returncode == 0:
        return
    state = subprocess.run(['systemctl', '--user', 'show', unit, '-p', 'LoadState', '--value'],
                           stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=3)
    if state.stdout.strip() == 'not-found':
        return
    raise RuntimeError('Cannot confirm cleanup of build scope '+unit+': '+result.stderr.strip())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--seconds', required=True, type=int, help='local timeout in seconds (0 disables it)')
    parser.add_argument('--unit', required=True)
    parser.add_argument('--reuse-scope', action='store_true')
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ['--'] else args.command
    if not command or not re.fullmatch(r'groadgpu-build-[0-9]+\.scope', args.unit):
        parser.error('Expected a command and this wrapper\'s numeric build scope')
    if not args.reuse_scope and args.unit != 'groadgpu-build-'+str(os.getpid())+'.scope':
        raise ValueError('A new build scope must belong to this supervisor PID')
    if args.reuse_scope:
        current = Path('/proc/self/cgroup').read_text().splitlines()
        group = next((line[3:] for line in current if line.startswith('0::')), '')
        if (os.environ.get('GROAD_BUILD_LIMITED') != '1' or
                os.environ.get(SCOPE_UNIT) != args.unit or Path(group).name != args.unit or
                BOOT_DEADLINE not in os.environ or UTC_DEADLINE not in os.environ):
            raise ValueError('Nested builds require the verified existing build scope and deadline')
    deadline, environment = make_deadline(args.seconds, os.environ)
    environment[SCOPE_UNIT] = args.unit
    if expired(deadline, read_clocks()):
        print('Build wall deadline already expired; command not started.', file=sys.stderr, flush=True)
        return 124
    timer = open_boottime_timer(deadline[0]) if deadline is not None else None
    wait_fds = [] if timer is None else [timer]
    interrupted = [0]
    handlers = {}
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        handlers[signum] = signal.signal(signum, lambda number, frame: interrupted.__setitem__(0, number))
    process = None
    try:
        if not args.reuse_scope:
            require_unused_scope(args.unit)
        if expired(deadline, read_clocks()):
            print('Build wall deadline expired before launch.', file=sys.stderr, flush=True)
            return 124
        process = subprocess.Popen(command, env=environment, start_new_session=True)
        code, reason = monitor(process, deadline, lambda: select.select(wait_fds, [], [], 0.1),
                               cancelled=lambda: interrupted[0])
        if reason != 'exit':
            print('Build stopped: '+reason+'. Killing the complete build scope.', file=sys.stderr, flush=True)
            kill_process_group(process)
            kill_scope(args.unit)
            process.wait(timeout=3)
        elif not args.reuse_scope:
            # A tool may detach a helper and exit first. It must not leave an
            # unsupervised descendant after this watchdog exits.
            kill_scope(args.unit)
        if expired(deadline, read_clocks()):
            return 124
        return code
    except BaseException:
        if process is not None:
            kill_process_group(process)
            kill_scope(args.unit)
            process.wait(timeout=3)
        raise
    finally:
        if timer is not None:
            os.close(timer)
        for signum, handler in handlers.items():
            signal.signal(signum, handler)


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
        print('Build wall deadline failure: '+str(error), file=sys.stderr)
        raise SystemExit(125)
