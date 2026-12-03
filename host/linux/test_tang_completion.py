#!/usr/bin/env python3
"""Check real UMD completion accounting with a deterministic monotonic clock."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    root = here.parent.parent
    output = args.output or Path(tempfile.mkdtemp(prefix='tang-completion-'))
    output.mkdir(parents=True, exist_ok=True)
    flags = shlex.split(subprocess.check_output(
        ['pkg-config', '--cflags', 'libdrm'], text=True))
    environment = dict(os.environ, ASAN_OPTIONS='detect_leaks=1:halt_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
    results = []
    for mode in ('strict', 'sanitized'):
        binary = output / mode
        dependency = output / (mode + '.d')
        command = [*shlex.split(os.environ.get('CC', 'cc')), '-std=c11', '-O2', '-g',
                   '-Wall', '-Wextra', '-Werror', '-ffunction-sections', '-fdata-sections',
                   '-I' + str(root / 'include/uapi'),
                   '-I' + str(root / 'third_party/dma_ip_drivers/XDMA/linux-kernel/xdma'),
                   *flags, '-MMD', '-MF', str(dependency)]
        if mode == 'sanitized':
            command += ['-O1', '-fsanitize=address,undefined', '-fno-omit-frame-pointer']
        command += [str(here / 'test_tang_completion.c'), '-Wl,--gc-sections', '-lm',
                    '-o', str(binary)]
        compiled = subprocess.run(command, text=True, capture_output=True, timeout=60)
        (output / (mode + '-compile.log')).write_text(compiled.stdout + compiled.stderr)
        compiled.check_returncode()
        executed = subprocess.run([str(binary.resolve())], text=True, capture_output=True,
                                  env=environment, timeout=30)
        (output / (mode + '-run.log')).write_text(executed.stdout + executed.stderr)
        executed.check_returncode()
        summaries = re.findall(r'FPS summary: mode=fpga frames=(\d+) elapsed=([\d.]+) s',
                               executed.stdout)
        assert summaries == [('2', '0.110')], summaries
        assert 'PASS completion-based FPS' in executed.stdout
        names = shlex.split(dependency.read_text().replace('\\\n', ' ').split(':', 1)[1])
        sources = {str(Path(name).resolve()): hashlib.sha256(Path(name).read_bytes()).hexdigest()
                   for name in names}
        assert str(here / 'groad_umd.c') in sources
        results.append(dict(mode=mode, command=command, source_sha256=sources))
    result = dict(result='pass', hardware_executed=False, cohorts=results)
    with (output / 'RESULT.json').open('x') as stream:
        json.dump(result, stream, indent=2)
        stream.write('\n')
    print('PASS UMD FPS counts completed presentations, including async warmup and drain')


if __name__ == '__main__':
    main()
