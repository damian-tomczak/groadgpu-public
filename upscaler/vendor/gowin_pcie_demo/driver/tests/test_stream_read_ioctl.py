#!/usr/bin/env python3
"""Compile actual stream/ioctl handlers with deterministic CPU-only kernel stubs."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
from test_native_dma_ioctl import FUNCTIONS, function_text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--sanitize', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    output = args.output.resolve() if args.output else Path(tempfile.mkdtemp(prefix='gowin-stream-')) / 'checks'
    output.mkdir(parents=True, exist_ok=False)
    driver = root / 'gowin_demo_drv.c'
    source = driver.read_text()
    inputs = [driver, root / 'gowin_stream_read.h', root / 'gowin_frame_dmabuf.h',
              root / 'gowin_native_dma.h', root / 'gowin_dma_status.h',
              root.parent / 'include/gowin_native_dma_uapi.h',
              root.parent / 'include/gowin_frame_dmabuf_uapi.h',
              root / 'tests/native_dma_checks.c', root / 'tests/stream_read_checks.c',
              root / 'tests/test_native_dma_ioctl.py', Path(__file__).resolve()]
    digest = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
    pins = {str(path): digest(path) for path in inputs}
    quiesce = function_text(source, 'quiesce')
    assert quiesce.index('if (d->stream_busy)') < quiesce.index('frame_fail_all(d,')
    (output / 'native_dma_driver_functions.h').write_text('\n'.join(function_text(source, name) for name in FUNCTIONS))
    stream_functions = ('owned_frame', 'stream_descriptor_locked', 'stream_read_ioctl', 'frame_ioctl', 'device_ioctl')
    (output / 'stream_driver_functions.h').write_text('\n'.join(function_text(source, name) for name in stream_functions))
    binary = output / 'stream-read-checks'
    command = [*shlex.split(os.environ.get('HOSTCC', 'cc')), '-std=c11', '-Wall', '-Wextra', '-Werror',
               '-I' + str(output), str(root / 'tests/stream_read_checks.c'), '-o', str(binary)]
    if args.sanitize:
        command += ['-O1', '-g', '-fsanitize=address,undefined', '-fno-omit-frame-pointer']
    else:
        command += ['-O2', '-g']
    build = subprocess.run(command, capture_output=True, text=True, timeout=60)
    (output / 'compile.log').write_text(build.stdout + build.stderr)
    build.check_returncode()
    run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
    (output / 'run.log').write_text(run.stdout + run.stderr)
    run.check_returncode()
    observed = json.loads(run.stdout)
    assert observed['result'] == 'pass' and observed['hardware_executed'] is False
    assert driver.read_text() == source
    assert pins == {str(path): digest(path) for path in inputs}
    result = dict(result='pass', hardware_executed=False, sanitized=args.sanitize, semantic=observed,
                  driver_sha256=hashlib.sha256(source.encode()).hexdigest(), source_sha256=pins,
                  stream_busy_quarantine_guard_before_frame_fail_all=True, compile_argv=command,
                  binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest())
    with (output / 'result.json').open('x') as stream:
        json.dump(result, stream, indent=2)
        stream.write('\n')
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
