#!/usr/bin/env python3
"""Check fenced-RAM CRC access paths with bitwise and zlib IEEE oracles."""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import random
import re
import shlex
import subprocess
import zlib


HERE = Path(__file__).resolve().parent


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--output', type=Path, required=True)
    cli.add_argument('--client', type=Path, default=HERE)
    args = cli.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    original_fixture = HERE / 'test_taau_fenced_ram_crc.c'
    fixture = output / original_fixture.name
    fixture.write_bytes(original_fixture.read_bytes())
    expected_header = (args.client / 'taau_payload_crc.h').resolve()
    inputs = [expected_header, original_fixture, fixture, Path(__file__)]
    pins = {str(path.resolve()): sha(path) for path in inputs}
    environment = dict(os.environ, ASAN_OPTIONS='detect_leaks=1:halt_on_error=1:abort_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
    result = {'result': 'error', 'source_sha256': pins, 'commands': [],
              'hardware_executed': False, 'FPGA_tools_executed': False, 'cohorts': {},
              'compiled_header_dependencies': {}}

    def run(label, command):
        completed = subprocess.run(command, env=environment, capture_output=True,
                                   text=True, stdin=subprocess.DEVNULL, timeout=120)
        (output / (label + '.log')).write_text(completed.stdout + completed.stderr)
        result['commands'].append({'label': label, 'argv': command,
                                   'returncode': completed.returncode})
        if completed.returncode:
            raise RuntimeError(label + ' failed')
        return completed.stdout

    def compile_fixture(label, flags, binary):
        # Quoted includes search the fixture's directory first. Keep its copy
        # in this fresh output directory so --client selects the tested header.
        if (output / 'taau_payload_crc.h').exists():
            raise RuntimeError('Unexpected header beside the copied fixture')
        dependency = output / (label + '.d')
        run(label + '-compile', [*flags, '-MMD', '-MF', str(dependency),
                                '-MT', 'crc-provenance', str(fixture), '-o', str(binary)])
        target, separator, names = dependency.read_text().replace('\\\n', ' ').partition(':')
        if separator != ':' or target != 'crc-provenance':
            raise RuntimeError('Malformed compiler dependency file')
        paths = [Path(name) for name in shlex.split(names)]
        headers = [path.resolve() for path in paths if path.name == 'taau_payload_crc.h']
        if headers != [expected_header]:
            raise RuntimeError('Compiler used a different CRC header ' + repr(headers))
        for path in paths:
            path = path.resolve()
            digest = sha(path)
            if str(path) in pins and pins[str(path)] != digest:
                raise RuntimeError('Compiled source changed ' + str(path))
            pins[str(path)] = digest
        result['compiled_header_dependencies'][label] = dict(
            path=str(expected_header), sha256=sha(expected_header),
            dependency_file=str(dependency), dependency_sha256=sha(dependency))

    try:
        for compiler, standard, language in [('cc', 'c11', 'c'), ('c++', 'c++17', 'cxx')]:
            for force_cpu_fallback in (False, True):
                for sanitizer in (False, True):
                    label = language + ('-cpu-fallback' if force_cpu_fallback else '')
                    label += '-sanitized' if sanitizer else '-strict'
                    flags = [compiler, '-std=' + standard, '-O1' if sanitizer else '-O2', '-g',
                             '-Wall', '-Wextra', '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
                             '-I', str(args.client.resolve())]
                    if force_cpu_fallback:
                        flags += ['-DCRC_FORCE_NO_PCLMUL=1']
                    if sanitizer:
                        flags += ['-fsanitize=address,undefined', '-fno-omit-frame-pointer']
                    binary = output / label
                    compile_fixture(label, flags, binary)
                    cohort = json.loads(run(label, [str(binary)]))
                    if cohort['CPU_feature_gate_forced_false'] != force_cpu_fallback:
                        raise RuntimeError('CPU fallback fixture mode differs')
                    if force_cpu_fallback:
                        assembly = run(label + '-assembly', ['objdump', '-d', '-Mintel', str(binary)])
                        if re.search(r'(?m)\t(?:v?pclmul[a-z0-9]*|crc32[a-z0-9]*)\s', assembly):
                            raise RuntimeError('PCLMUL instructions emitted with CPU support forced false')
                        cohort['unsupported_CPU_assembly_checked'] = True
                    result['cohorts'][label] = cohort
        fallback = output / 'fallback'
        compile_fixture('fallback', ['cc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
                                    '-U__BYTE_ORDER__', '-I', str(args.client.resolve())], fallback)
        result['cohorts']['forced-platform-fallback'] = json.loads(run('fallback', [str(fallback)]))
        library_path = output / 'fenced-crc.so'
        compile_fixture('library', ['cc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
                                    '-DCRC_SHARED_LIBRARY=1', '-shared', '-fPIC',
                                    '-I', str(args.client.resolve())], library_path)
        library = ctypes.CDLL(str(library_path))
        function = library.test_fenced_crc
        function.argtypes = [ctypes.c_uint32, ctypes.POINTER(ctypes.c_ubyte), ctypes.c_size_t]
        function.restype = ctypes.c_uint32
        data = bytearray((((i * 23) ^ (i >> 7) ^ (i >> 17)) & 255) for i in range(3686400 + 64))
        array = (ctypes.c_ubyte * len(data)).from_buffer(data)
        before = hashlib.sha256(data).hexdigest()
        rng = random.Random(20261114)
        checks = 0
        for alignment in range(16):
            for count in [*range(130), 255, 256, 257, 3008, 3072, 4096, 4097, 3686400]:
                state = rng.getrandbits(32)
                pointer = ctypes.cast(ctypes.byref(array, alignment), ctypes.POINTER(ctypes.c_ubyte))
                actual = function(state, pointer, count)
                expected = zlib.crc32(memoryview(data)[alignment:alignment + count], state ^ 0xffffffff) ^ 0xffffffff
                if actual != expected:
                    raise RuntimeError('zlib mismatch')
                checks += 1
        if hashlib.sha256(data).hexdigest() != before:
            raise RuntimeError('CRC modified input memory')
        result['zlib_checks'] = checks
        assembly = run('assembly', ['objdump', '-d', '-Mintel', '--disassemble=test_fenced_crc',
                                    str(library_path)])
        result['assembly_retained'] = 'assembly.log'
        result['word_load_text_observed'] = 'QWORD PTR' in assembly
        if any(sha(path) != digest for path, digest in pins.items()):
            raise RuntimeError('Test source changed')
        result['result'] = 'pass'
    except Exception as error:
        result['error'] = str(error)
    with (output / 'RESULT.json').open('x') as stream:
        stream.write(json.dumps(result, indent=2) + '\n')
    print(json.dumps({key: result.get(key) for key in ('result', 'cohorts', 'zlib_checks', 'error')}, indent=2))
    return 0 if result['result'] == 'pass' else 1


if __name__ == '__main__':
    raise SystemExit(main())
