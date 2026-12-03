#!/usr/bin/env python3
"""Run memory-probe semantics through the existing injected v5 native peer."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise RuntimeError('Preserved semantic-peer source changed at ' + old[:80])
    return source.replace(old, new, 1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--sanitize', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    output = args.output or Path(tempfile.mkdtemp(prefix='taau-memory-probe-test-'))
    output.mkdir(parents=True, exist_ok=True)
    if (output / 'result.json').exists():
        raise RuntimeError('Test evidence already exists')
    peer = (root / 'test_taau_native_live.c').read_text()
    peer = replace_once(peer, '#define _DEFAULT_SOURCE\n', '')
    peer = replace_once(peer, 'memory[32u*1024u*1024u]', 'memory[72u*1024u*1024u]')
    (output / 'test_taau_native_live.c').write_text(peer)
    frame = (root / 'test_taau_dmabuf_live.c').read_text()
    frame = replace_once(frame, '    } else {\n        make_reply(peer);',
                         '    } else if (opcode == 11u) {\n        probe_peer_lease(m);\n    } else {\n        make_reply(peer);')
    frame = replace_once(frame,
        '            taau_mb_put(peer->reply, 10,\n'
        '                m->defect == FRAME_UNSUPPORTED_CAPABILITY ? 0u :\n'
        '                TAAU_MAILBOX_VERSION == 5u && m->range_mutation != 9u ? 3u : 1u);',
        '            taau_mb_put(peer->reply, 10, probe_peer_capability);')
    frame = replace_once(frame, 'int main(void)', 'int retained_dmabuf_peer_main(void)')
    (output / 'memory_probe_frame_peer.c').write_text(frame)
    sources = [root / name for name in ('taau_live.c', 'taau_native_dma.c',
                                       'taau_native_live.c', 'test_taau_native_memory_probe.c')]
    binary = output / 'test-memory-probe'
    command = [*shlex.split(os.environ.get('CC', 'cc')), '-std=c11', '-g',
               '-Wall', '-Wextra', '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
               '-DTAAU_NATIVE_DMABUF=1', '-DTAAU_NATIVE_READ_RANGE=1',
               '-DTAAU_NATIVE_MEMORY_PROBE=1', '-DTAAU_NATIVE_MEMORY_PROBE_TESTING=1',
               '-I', str(output.resolve()), '-I', str(root)]
    if args.sanitize:
        command += ['-O1', '-fsanitize=address,undefined', '-fno-omit-frame-pointer']
    else:
        command += ['-O2']
    command += [str(path) for path in sources] + ['-o', str(binary.resolve())]
    result = dict(result='error', hardware_executed=False, sanitized=args.sanitize,
                  scope='CPU-only protocol/native-DMA semantic peer, not PCIe/DDR/timing qualification',
                  compile_command=command,
                  peer_changes=['Ordinary model RAM enlarged32MiB to72MiB for the fixed64MiB window',
                                'Explicit diagnostic OPEN cap7 and DIAG_LEASE11 semantic handler',
                                'Retained fixture main renamed, not executed'],
                  source_sha256={str(path):sha(path) for path in sources +
                                 [root / 'taau_native_memory_probe.h', root / 'test_taau_native_live.c',
                                  root / 'test_taau_dmabuf_live.c', Path(__file__).resolve()]},
                  generated_peer_sha256={name:sha(output / name) for name in
                                         ('test_taau_native_live.c', 'memory_probe_frame_peer.c')})
    try:
        build = subprocess.run(command, capture_output=True, text=True, timeout=60)
        (output / 'compile.log').write_text(build.stdout + build.stderr)
        if build.returncode:
            raise RuntimeError('Compilation failed, see compile.log')
        environment = dict(os.environ)
        for name in ('GROAD_TANG_NATIVE_DIAGNOSTICS', 'GROAD_TANG_PROFILE', 'GROAD_TANG_HW_PROFILE'):
            environment[name] = '0'
        if args.sanitize:
            environment['ASAN_OPTIONS'] = 'detect_leaks=1:halt_on_error=1'
            environment['UBSAN_OPTIONS'] = 'halt_on_error=1:print_stacktrace=1'
        run = subprocess.run([str(binary.resolve())], capture_output=True, text=True,
                             env=environment, timeout=300)
        (output / 'run.log').write_text(run.stdout + run.stderr)
        if run.returncode:
            raise RuntimeError('Semantic test failed, see run.log')
        observed = json.loads(run.stdout.splitlines()[-1])
        if observed['result'] != 'pass' or observed['hardware_executed'] is not False:
            raise RuntimeError('Unexpected semantic result')
        result.update(result='pass', semantic=observed, binary_sha256=sha(binary))
    except Exception as error:
        result['error'] = str(error)
    with (output / 'result.json').open('x') as stream:
        json.dump(result, stream, indent=2)
        stream.write('\n')
    print(json.dumps(result, indent=2))
    if result['result'] != 'pass':
        raise SystemExit(1)


if __name__ == '__main__':
    main()
