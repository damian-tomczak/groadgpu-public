#!/usr/bin/env python3
"""Check the actual payload CRC header against bitwise and zlib IEEE oracles."""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import random
import shlex
import shutil
import subprocess
import time
import zlib

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--client', type=Path, default=HERE)
    parser.add_argument('--cc', default='cc')
    parser.add_argument('--sanitize', action='store_true')
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    client = args.client.resolve()
    original_fixture = HERE/'test_taau_payload_crc.c'
    fixture = output/original_fixture.name
    fixture.write_bytes(original_fixture.read_bytes())
    expected_headers = {name: (client/name).resolve()
                        for name in ('taau_payload_crc.h', 'taau_native_mailbox.h')}
    inputs = [*expected_headers.values(), original_fixture, fixture, Path(__file__).resolve()]
    sha = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
    pins = {str(path): sha(path) for path in inputs}
    compiler = shutil.which(args.cc)
    if compiler is None:
        raise SystemExit('C compiler not found')
    result = dict(result='error', software_only=True, hardware_executed=False,
                  FPGA_tools_executed=False, source_sha256=pins, commands=[], sanitizer_requested=args.sanitize,
                  compiled_header_dependencies={})
    started = time.monotonic()
    environment = dict(os.environ, ASAN_OPTIONS='detect_leaks=1:halt_on_error=1:abort_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')

    def run(label, command):
        with (output/(label+'.log')).open('x') as log:
            completed = subprocess.run(command, env=environment, stdin=subprocess.DEVNULL,
                                       stdout=log, stderr=subprocess.STDOUT, timeout=60)
        result['commands'].append(dict(label=label, argv=command, returncode=completed.returncode))
        if completed.returncode:
            raise RuntimeError(label+' failed, see retained log')
        return (output/(label+'.log')).read_text()

    def compile_fixture(label, flags, binary):
        # Keep quoted includes outside the production fixture directory so
        # --client also selects private candidate headers.
        if any((output/name).exists() for name in expected_headers):
            raise RuntimeError('Unexpected header beside the copied fixture')
        dependency = output/(label+'.d')
        run(label, [*flags, '-MMD', '-MF', str(dependency), '-MT', 'crc-provenance',
                    str(fixture), '-o', str(binary)])
        target, separator, names = dependency.read_text().replace('\\\n', ' ').partition(':')
        if separator != ':' or target != 'crc-provenance':
            raise RuntimeError('Malformed compiler dependency file')
        paths = [Path(name) for name in shlex.split(names)]
        headers = [(path.name, path.resolve()) for path in paths if path.name in expected_headers]
        if set(name for name, _ in headers) != set(expected_headers) or any(
                path != expected_headers[name] for name, path in headers):
            raise RuntimeError('Compiler used different CRC headers ' + repr(headers))
        for path in paths:
            path = path.resolve()
            digest = sha(path)
            if str(path) in pins and pins[str(path)] != digest:
                raise RuntimeError('Compiled source changed ' + str(path))
            pins[str(path)] = digest
        result['compiled_header_dependencies'][label] = dict(
            headers={name: dict(path=str(path), sha256=sha(path))
                     for name, path in headers}, dependency_file=str(dependency),
            dependency_sha256=sha(dependency))

    try:
        run('compiler', [compiler, '--version'])
        flags = [compiler, '-std=c11', '-O2', '-g', '-Wall', '-Wextra', '-Wpedantic', '-Werror', '-I', str(client)]
        executable = output/'payload-crc-check'
        compile_fixture('compile', flags, executable)
        result['bitwise_checks'] = json.loads(run('bitwise', [str(executable)]))['checks']
        shared = output/'payload-crc.so'
        compile_fixture('compile-library', [*flags, '-fPIC', '-shared', '-DCRC_SHARED_LIBRARY=1'], shared)
        library = ctypes.CDLL(str(shared))
        functions = [library.payload_crc_serial, library.payload_crc_actual]
        for function in functions:
            function.argtypes = [ctypes.c_uint32, ctypes.POINTER(ctypes.c_ubyte), ctypes.c_size_t]
            function.restype = ctypes.c_uint32
        rng = random.Random(20261110)
        small = bytearray(rng.randbytes(16384))
        large = bytearray((((index*23)^(index>>7)^(index>>17))&255) for index in range(3686400+64))
        small_array = (ctypes.c_ubyte*len(small)).from_buffer(small)
        large_array = (ctypes.c_ubyte*len(large)).from_buffer(large)
        data_before = sha_bytes(small), sha_bytes(large)
        checks = 0

        def compare(data, array, offset, length, state):
            nonlocal checks
            pointer = ctypes.cast(ctypes.byref(array, offset), ctypes.POINTER(ctypes.c_ubyte))
            expected = zlib.crc32(memoryview(data)[offset:offset+length], state^0xffffffff)^0xffffffff
            for function in functions:
                if function(state, pointer, length) != expected:
                    raise RuntimeError('IEEE CRC mismatch at offset '+str(offset)+', bytes '+str(length))
                checks += 1

        for alignment in range(64):
            for length in range(65):
                for state in (0, 0xffffffff, 0x1a23bce7):
                    compare(small, small_array, alignment, length, state)
            for length in (127,128,129,255,256,257,3007,3008,3009,3071,3072,3073,4095,4096,4097,8191):
                compare(small, small_array, alignment, length, rng.getrandbits(32))
            compare(large, large_array, alignment, 3686400, 0xffffffff)
        for _ in range(1000):
            compare(small, small_array, rng.randrange(64), rng.randrange(8192), rng.getrandbits(32))
        if data_before != (sha_bytes(small), sha_bytes(large)):
            raise RuntimeError('CRC modified its input')
        result['zlib_checks'] = checks
        if args.sanitize:
            sanitized = output/'payload-crc-sanitized'
            compile_fixture('compile-sanitized', [*flags, '-O1', '-fsanitize=address,undefined',
                                                '-fno-omit-frame-pointer'], sanitized)
            result['sanitizer_checks'] = json.loads(run('sanitized', [str(sanitized)]))['checks']
        changed = [name for name,digest in pins.items() if sha(Path(name)) != digest]
        if changed:
            raise RuntimeError('Input changed during test: '+', '.join(changed))
        result.update(result='pass', changed_sources=[])
    except Exception as error:
        result['error'] = str(error)
    finally:
        result['elapsed_seconds'] = time.monotonic()-started
        with (output/'result.json').open('x') as stream:
            json.dump(result, stream, indent=2)
            stream.write('\n')
    print(json.dumps({name:result.get(name) for name in ('result','bitwise_checks','zlib_checks','sanitizer_checks','elapsed_seconds')}))
    return 0 if result['result']=='pass' else 1


def sha_bytes(value):
    return hashlib.sha256(value).hexdigest()


if __name__ == '__main__':
    raise SystemExit(main())
