#!/usr/bin/env python3
"""Offline native-v1/read-batch-v3 regressions; never contact an FPGA."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sanitize', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    sources = [root / name for name in ('taau_live.c', 'taau_native_dma.c',
               'taau_native_live.c', 'test_taau_native_live.c')]
    headers = [root / name for name in ('taau_native_mailbox.h', 'taau_native_dma.h',
               'taau_native_dma_test.h', 'taau_native_live.h', 'taau_native_live_test.h',
               'taau_live.h', 'taau_live_test.h', 'taau_profile_support.h',
               'taau_profile_log.h')]
    headers += [root.parent / 'include' / name for name in ('taau_transport.h',
                'taau_geometry.h', 'taau_frame_transport.h', 'taau_profile.h')]
    headers += [root.parent / 'driver' / 'taau_frame_validate.h',
                root.parent / 'vendor/gowin_pcie_demo/include/gowin_pcie_bar_drv_uapi.h']
    ordering_inputs = [root / 'test_taau_native_dma_ordering.c',
                       root / 'test_taau_native_dma_ordering.py']
    inputs = sources + headers + ordering_inputs + [Path(__file__).resolve()]
    hashes = {str(p.resolve()): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    result = dict(schema='native-read-batch-peer-regressions-v1',
                  hardware_executed=False, sanitized=args.sanitize,
                  source_sha256=hashes, runs=[])
    (output / 'source-SHA256.json').write_text(json.dumps(hashes, indent=2) + '\n')
    for version in (1, 3):
        name = 'native-v' + str(version)
        command = [*shlex.split(os.environ.get('CC', 'cc')), '-std=c11',
                   '-O1' if args.sanitize else '-O2', '-g', '-Wall', '-Wextra',
                   '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror']
        if version == 3:
            command.append('-DTAAU_NATIVE_READ_BATCH=1')
        if args.sanitize:
            command += ['-fsanitize=address,undefined', '-fno-omit-frame-pointer']
        command += [str(p) for p in sources] + ['-o', str(output / name)]
        started = time.monotonic()
        with (output / (name + '-compile.log')).open('xb') as log:
            subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, check=True)
        with (output / (name + '.log')).open('xb') as log:
            subprocess.run([str(output / name)], stdout=log,
                           stderr=subprocess.STDOUT, check=True)
        result['runs'].append(dict(version=version, compile_argv=command,
                                   elapsed_seconds=time.monotonic() - started,
                                   executable_sha256=hashlib.sha256((output / name).read_bytes()).hexdigest(),
                                   log_sha256=hashlib.sha256((output / (name + '.log')).read_bytes()).hexdigest(),
                                   result='pass'))
    ordering_output = output / 'independent-ordering'
    ordering_command = [sys.executable, '-B', str(root / 'test_taau_native_dma_ordering.py'),
                        '--output-dir', str(ordering_output)]
    if args.sanitize:
        ordering_command.append('--sanitize')
    subprocess.run(ordering_command, check=True)
    result['independent_ordering'] = json.loads((ordering_output / 'result.json').read_text())
    assert hashes == {str(p.resolve()): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}, \
        'Sources changed during validation; rerun against final sources'
    (output / 'result.json').write_text(json.dumps(result, indent=2) + '\n')
    print('Native-v1/read-batch-v3 peer PASS:', output)


if __name__ == '__main__':
    main()
