#!/usr/bin/env python3
"""Validate optional C2H submit/status using the independent ordering peer."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--source', type=Path)
    parser.add_argument('--model', type=Path)
    parser.add_argument('--sanitize', action='store_true')
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    source = (args.source or here / 'taau_native_dma.c').resolve()
    model = (args.model or here / 'test_taau_native_dma_ordering.c').resolve()
    fixture = here / 'test_taau_native_c2h_joint.c'
    output = (args.output or Path(tempfile.mkdtemp(prefix='native-c2h-joint-'))).resolve()
    output.mkdir(parents=True, exist_ok=True)
    if (output / 'RESULT.json').exists():
        raise RuntimeError('Use a fresh evidence directory')
    pins = {str(path): sha(path) for path in (source, model, fixture, Path(__file__).resolve())}
    result = {'result': 'error', 'source_pins': pins, 'cohorts': [], 'commands': [],
              'hardware_executed': False, 'sanitized': args.sanitize}
    environment = dict(os.environ, ASAN_OPTIONS='detect_leaks=1:halt_on_error=1:abort_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')

    def run(label, command):
        completed = subprocess.run(command, capture_output=True, text=True,
                                   env=environment, timeout=120)
        (output / (label + '.log')).write_text(completed.stdout + completed.stderr)
        result['commands'].append({'label': label, 'argv': command,
                                   'returncode': completed.returncode})
        completed.check_returncode()
        return completed.stdout

    try:
        for stream in (False, True):
            label = 'stream' if stream else 'legacy'
            binary = output / label
            dependency = output / (label + '.d')
            command = [*shlex.split(os.environ.get('CC', 'cc')), '-std=c11', '-g',
                       '-Wall', '-Wextra', '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
                       '-DC2H_DMA_SOURCE=' + json.dumps(str(source)),
                       '-DC2H_MODEL_SOURCE=' + json.dumps(str(model)),
                       '-I' + str(here), '-MMD', '-MF', str(dependency)]
            if stream:
                command += ['-DTAAU_NATIVE_DMABUF=1', '-DTAAU_NATIVE_READ_STREAM=1']
            if args.sanitize:
                command += ['-O1', '-fsanitize=address,undefined', '-fno-omit-frame-pointer']
            else:
                command += ['-O2']
            command += [str(fixture), '-o', str(binary)]
            run(label + '-compile', command)
            dependencies = shlex.split(dependency.read_text().replace('\\\n', ' ').split(':', 1)[1])
            for name in dependencies:
                path = Path(name).resolve()
                digest = sha(path)
                if str(path) in pins and pins[str(path)] != digest:
                    raise RuntimeError('Source changed during compilation')
                pins[str(path)] = digest
            observed = json.loads(run(label, [str(binary)]))
            if observed['result'] != 'pass' or observed['stream_build'] != stream:
                raise RuntimeError('Unexpected cohort result')
            result['cohorts'].append(observed)
        if any(sha(name) != digest for name, digest in pins.items()):
            raise RuntimeError('Source changed during validation')
        result['result'] = 'pass'
        result['scope'] = [
            'Actual native DMA source with the independent posted-H2C/card-RAM/C2H scheduling model.',
            'Legacy build makes no optional query. Stream discovery uses32zero bytes, exact feature/limit and ENOTTY fallback.',
            'One owned channel1 submission plus its returned fresh status pair, with the original guarded full-packet acceptance loop.',
            'Full echo, delayed/incomplete payload, final-byte CRC, old fallback, ordered H2C, ioctl counters, malformed outputs and post-doorbell failure quarantine behavior.',
        ]
    except Exception as error:
        result['error'] = str(error)
    with (output / 'RESULT.json').open('x') as stream:
        json.dump(result, stream, indent=2)
        stream.write('\n')
    print(json.dumps({key: result.get(key) for key in ('result', 'cohorts', 'error')}, indent=2))
    return 0 if result['result'] == 'pass' else 1


if __name__ == '__main__':
    raise SystemExit(main())
