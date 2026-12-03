#!/usr/bin/env python3
"""Verify fixed zero-tail reply CRCs with polynomial and zlib CPU oracles."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time
import zlib


HERE = Path(__file__).resolve().parent
VERSIONS = {
    1: [],
    3: ['-DTAAU_NATIVE_READ_BATCH=1'],
    4: ['-DTAAU_NATIVE_DMABUF=1'],
    5: ['-DTAAU_NATIVE_DMABUF=1', '-DTAAU_NATIVE_READ_RANGE=1'],
    6: ['-DTAAU_NATIVE_DMABUF=1', '-DTAAU_NATIVE_READ_STREAM=1'],
}


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def raw_zero_update(state, count):
    """Reproduce tables solely from the reflected IEEE polynomial recurrence."""
    for _ in range(count):
        for _ in range(8):
            state = (state >> 1) ^ (0xedb88320 if state & 1 else 0)
    return state


def verify_tables(header):
    tables = re.findall(
        r'#(?:if|elif) TAAU_MAILBOX_PAYLOAD == (\d+)u\n(.*?)(?=#elif|#else)',
        header, re.DOTALL)
    if [int(length) for length, _ in tables] != [960, 3008]:
        raise RuntimeError('Expected both fixed zero-payload CRC tables')
    results = {}
    for length_text, table_text in tables:
        length = int(length_text)
        actual = [int(value, 16) for value in re.findall(
            r'UINT32_C\(0x([0-9a-fA-F]{8})\)', table_text)]
        expected = [raw_zero_update(nibble << (position * 4), length)
                    for position in range(8) for nibble in range(16)]
        if len(actual) != 128 or actual != expected:
            raise RuntimeError('Incorrect fixed zero-tail table for ' + str(length))
        zeros = bytes(length)
        for position in range(8):
            for nibble in range(16):
                state = nibble << (position * 4)
                reference = zlib.crc32(zeros, state ^ 0xffffffff) ^ 0xffffffff
                if actual[position * 16 + nibble] != reference:
                    raise RuntimeError('Regenerated table differs from zlib')
        results[length] = dict(entries=128, polynomial_checked=True, zlib_checked=True)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--client', type=Path, default=HERE)
    parser.add_argument('--sanitize', action='store_true')
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    client = args.client.resolve()
    fixture = HERE / 'test_taau_reply_zero_crc.c'
    headers = ('taau_native_mailbox.h', 'taau_payload_crc.h')
    inputs = [client / name for name in headers] + [fixture, Path(__file__).resolve()]
    pins = {str(path): sha(path) for path in inputs}
    snapshot = output / 'headers'
    snapshot.mkdir()
    for name in headers:
        shutil.copyfile(client / name, snapshot / name)
    test_source = output / fixture.name
    shutil.copyfile(fixture, test_source)
    environment = dict(os.environ, ASAN_OPTIONS='detect_leaks=1:halt_on_error=1:abort_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
    report = dict(result='error', software_only=True, hardware_executed=False,
                  FPGA_tools_executed=False, source_sha256=pins, commands=[],
                  semantic_runs=[], zlib_vector_runs=[], sanitizer_requested=args.sanitize)
    started = time.monotonic()

    def run(label, command, parse=False):
        completed = subprocess.run(command, capture_output=True, text=True,
                                   stdin=subprocess.DEVNULL, env=environment, timeout=120)
        log = output / (label + '.log')
        log.write_text(completed.stdout + completed.stderr)
        report['commands'].append(dict(label=label, argv=[str(value) for value in command],
                                       returncode=completed.returncode, log_sha256=sha(log)))
        if completed.returncode:
            raise RuntimeError(label + ' failed, see retained log')
        return json.loads(completed.stdout.splitlines()[-1]) if parse else completed.stdout

    try:
        report['regenerated_tables'] = verify_tables((snapshot / headers[0]).read_text())
        compilers = {language: shutil.which(name) for language, name in (('c', 'cc'), ('c++', 'c++'))}
        if not all(compilers.values()):
            raise RuntimeError('C and C++ compilers are required')
        for language, compiler in compilers.items():
            run('compiler-' + language.replace('+', 'p'), [compiler, '--version'])
        for version, definitions in VERSIONS.items():
            expected = None
            modes = [('c', False), ('c++', False)]
            if args.sanitize:
                modes += [('c', True)]
            for language, sanitize in modes:
                label = 'v' + str(version) + '-' + language.replace('+', 'p')
                if sanitize:
                    label += '-sanitize'
                binary = output / label
                command = [compilers[language], '-x', language,
                           '-std=c11' if language == 'c' else '-std=c++17',
                           '-O1' if sanitize else '-O2', '-g', '-Wall', '-Wextra',
                           '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
                           '-I', str(snapshot), *definitions]
                if sanitize:
                    command += ['-fsanitize=address,undefined', '-fno-omit-frame-pointer']
                run('compile-' + label, command + [str(test_source), '-o', str(binary)])
                observed = run('run-' + label, [str(binary)], parse=True)
                if (observed['result'] != 'pass' or observed['wire_version'] != version or
                        observed['hardware_executed'] or observed['raw_vectors'] != 674 or
                        observed['table_entries'] != 128):
                    raise RuntimeError('Incorrect semantic summary for ' + label)
                if expected is not None and observed != expected:
                    raise RuntimeError('C, C++ and sanitizer semantics differ')
                expected = observed
                report['semantic_runs'].append(dict(language=language, sanitized=sanitize, **observed))
                if language == 'c' and not sanitize:
                    vectors = run('vectors-' + label, [str(binary), '--vectors'])
                    rows = [json.loads(line) for line in vectors.splitlines()]
                    if len(rows) != 674:
                        raise RuntimeError('Incorrect raw-state vector count')
                    for row in rows:
                        reference = zlib.crc32(bytes(row['zero_bytes']), row['state'] ^ 0xffffffff) ^ 0xffffffff
                        if row['actual'] != reference:
                            raise RuntimeError('Raw CRC zero shift differs from zlib')
                    report['zlib_vector_runs'].append(dict(wire_version=version, vectors=len(rows)))
        changed = [path for path, digest in pins.items() if sha(path) != digest]
        if changed:
            raise RuntimeError('Source changed during test ' + ', '.join(changed))
        report.update(result='pass', changed_sources=[],
                      limitation='CPU packet validation and CRC arithmetic only. Hardware correctness and performance require independent full-frame execution.')
    except Exception as error:
        report['error'] = str(error)
    finally:
        report['elapsed_seconds'] = time.monotonic() - started
        with (output / 'result.json').open('x') as stream:
            json.dump(report, stream, indent=2)
            stream.write('\n')
    print(json.dumps({key: report.get(key) for key in ('result', 'error', 'elapsed_seconds')}, indent=2))
    return 0 if report['result'] == 'pass' else 1


if __name__ == '__main__':
    raise SystemExit(main())
