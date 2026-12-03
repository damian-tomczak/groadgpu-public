#!/usr/bin/env python3
"""Compare frozen old and candidate mailbox CRC headers without device access."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import statistics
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
HEADERS = ('taau_native_mailbox.h', 'taau_payload_crc.h')


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline-client', type=Path,
                        help='optional frozen old headers for differential tests and CPU A/B benchmark')
    parser.add_argument('--candidate-client', type=Path, default=HERE)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--iterations', type=int, default=100)
    parser.add_argument('--trials', type=int, default=3)
    parser.add_argument('--sanitize', action='store_true')
    args = parser.parse_args()
    if not 1 <= args.iterations <= 10000 or not 1 <= args.trials <= 20:
        raise ValueError('Use bounded positive benchmark iterations and trials')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    source_sets = {}
    if args.baseline_client is not None:
        source_sets['baseline'] = args.baseline_client.resolve()
    source_sets['candidate'] = args.candidate_client.resolve()
    source_pins = {str(path / name): sha(path / name) for path in source_sets.values() for name in HEADERS}
    fixture = output / 'test_taau_mailbox_crc_fast.c'
    fixture.write_bytes((HERE / fixture.name).read_bytes())
    source_pins[str(HERE / fixture.name)] = sha(HERE / fixture.name)
    source_pins[str(fixture)] = sha(fixture)
    source_pins[str(Path(__file__).resolve())] = sha(Path(__file__).resolve())
    compiler = shutil.which('cc')
    cxx = shutil.which('c++')
    if not compiler or not cxx:
        raise RuntimeError('C and C++ compilers are required')
    environment = dict(os.environ, ASAN_OPTIONS='detect_leaks=1:halt_on_error=1:abort_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
    report = dict(result='error', software_only=True, hardware_executed=False,
                  FPGA_tools_executed=False, source_sha256=source_pins, commands=[],
                  semantic_runs=[], include_smoke_runs=[], benchmark_runs=[],
                  cached_fallback_runs=[], compiled_header_dependencies={},
                  baseline_comparison_available=args.baseline_client is not None,
                  host=dict(platform=platform.platform(), machine=platform.machine(),
                            logical_CPUs=os.cpu_count()), sanitizer_requested=args.sanitize)
    started = time.monotonic()

    def run(label, command, timeout=120, parse=False):
        completed = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True,
                                   text=True, env=environment, timeout=timeout)
        log = output / (label + '.log')
        log.write_text(completed.stdout + completed.stderr)
        report['commands'].append(dict(label=label, argv=[str(value) for value in command],
                                       returncode=completed.returncode, log_sha256=sha(log)))
        if completed.returncode:
            raise RuntimeError(label + ' failed, see retained log')
        return json.loads(completed.stdout.splitlines()[-1]) if parse else None

    def compile_binary(label, client, source, language='c', definitions=None, sanitize=False):
        binary = output / label
        dependency = output / (label + '.d')
        cached_definition = (['-DTEST_HAVE_CACHED_CRC_UPDATE=1']
                             if 'taau_payload_crc_update_cached(' in (client / 'taau_payload_crc.h').read_text()
                             else [])
        command = [compiler if language == 'c' else cxx, '-x', language,
                   '-std=c11' if language == 'c' else '-std=c++17', '-O2', '-g',
                   '-Wall', '-Wextra', '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
                   '-I', str(client), '-MMD', '-MF', str(dependency), '-MT', 'crc-headers',
                   *cached_definition, *(definitions or [])]
        if sanitize:
            command += ['-O1', '-fsanitize=address,undefined', '-fno-omit-frame-pointer']
        run('compile-' + label, command + [str(source), '-o', str(binary)])
        target, separator, names = dependency.read_text().replace('\\\n', ' ').partition(':')
        if target != 'crc-headers' or separator != ':':
            raise RuntimeError('Malformed compiler dependency file for ' + label)
        headers = sorted({Path(name).resolve() for name in shlex.split(names)
                          if Path(name).name in HEADERS})
        if ((client / 'taau_payload_crc.h').resolve() not in headers
                or any(path != (client / path.name).resolve() for path in headers)):
            raise RuntimeError('Compiler selected different CRC headers for ' + label)
        report['compiled_header_dependencies'][label] = dict(
            headers={str(path): sha(path) for path in headers},
            dependency_file=str(dependency), dependency_sha256=sha(dependency))
        return binary

    try:
        run('compiler-C', [compiler, '--version'])
        run('compiler-CXX', [cxx, '--version'])
        binaries = {}
        for cohort, directory in source_sets.items():
            snapshot = output / (cohort + '-headers')
            snapshot.mkdir()
            for name in HEADERS:
                shutil.copyfile(directory / name, snapshot / name)
                if sha(snapshot / name) != source_pins[str(directory / name)]:
                    raise RuntimeError('Header changed while snapshotting ' + name)
                source_pins[str(snapshot / name)] = sha(snapshot / name)
            for version, definitions in VERSIONS.items():
                label = cohort + '-v' + str(version)
                binary = compile_binary(label, snapshot, fixture, definitions=definitions)
                binaries[cohort, version] = binary
                item = run('run-' + label, [str(binary)], parse=True)
                if item['result'] != 'pass' or item['wire_version'] != version:
                    raise RuntimeError('Wrong semantic result for ' + label)
                report['semantic_runs'].append(dict(cohort=cohort, **item))
                for language, payload_first in [('c', True), ('c++', False), ('c++', True)]:
                    suffix = language.replace('+', 'p') + ('-payload-first' if payload_first else '-mailbox-first')
                    smoke = compile_binary(label + '-' + suffix, snapshot, fixture, language=language,
                                           definitions=definitions + (['-DTEST_PAYLOAD_FIRST=1'] if payload_first else []))
                    observed = run('run-' + label + '-' + suffix, [str(smoke), '--smoke'], parse=True)
                    report['include_smoke_runs'].append(dict(cohort=cohort, language=language,
                                                              payload_first=payload_first, **observed))
            for header in HEADERS:
                standalone = output / (cohort + '-' + header + '-standalone.c')
                expression = ('(taau_payload_crc_update(UINT32_MAX, data, 9u)^UINT32_MAX)==UINT32_C(0xcbf43926)'
                              if header == 'taau_payload_crc.h' else 'taau_mb_crc_step(0,0)==0')
                standalone.write_text('#include "' + header + '"\nint main(void){\n'
                                      'unsigned char data[]={49,50,51,52,53,54,55,56,57};\n'
                                      '(void)data;return (' + expression + ')?0:1;\n}\n')
                for language in ('c', 'c++'):
                    label = cohort + '-' + header + '-standalone-' + language.replace('+', 'p')
                    binary = compile_binary(label, snapshot, standalone, language=language)
                    run('run-' + label, [str(binary)])
        vector_checks = {}
        for cohort in source_sets:
            label = 'crc-vectors-' + cohort
            run(label, [str(binaries[cohort, 6]), '--crc-vectors'])
            rows = [json.loads(line) for line in (output / (label + '.log')).read_text().splitlines()]
            if len(rows) != 64 * 15 * 4:
                raise RuntimeError('Unexpected cached CRC vector count')
            for row in rows:
                data = bytes.fromhex(row['data_hex'])
                expected = zlib.crc32(data, row['initial_state'] ^ 0xffffffff) ^ 0xffffffff
                if len(data) != row['count'] or row['cached'] != expected or row['volatile'] != expected:
                    raise RuntimeError('Cached/volatile CRC differs from independent zlib state')
            vector_checks[cohort] = len(rows)
        report['independent_zlib_update_checks'] = vector_checks
        if args.baseline_client is not None:
            for version in VERSIONS:
                pair = [row for row in report['semantic_runs'] if row['wire_version'] == version]
                if len(pair) != 2 or any(pair[0][key] != pair[1][key] for key in
                                         ('packet_bytes', 'checks', 'digest', 'hardware_executed')):
                    raise RuntimeError('Old and candidate semantics differ for version ' + str(version))
        if args.sanitize:
            binary = compile_binary('candidate-v6-sanitized', output / 'candidate-headers', fixture,
                                    definitions=VERSIONS[6], sanitize=True)
            report['sanitized_result'] = run('run-candidate-v6-sanitized', [str(binary)], parse=True)
        for language in ('c', 'c++'):
            for sanitize in ([False, True] if args.sanitize else [False]):
                label = 'candidate-v6-cached-cpu-false-' + language.replace('+', 'p')
                label += '-sanitized' if sanitize else '-strict'
                binary = compile_binary(label, output / 'candidate-headers', fixture,
                                        language=language, sanitize=sanitize,
                                        definitions=VERSIONS[6] + ['-DCRC_FORCE_NO_PCLMUL=1'])
                observed = run('run-' + label, [str(binary), '--cached-only'], parse=True)
                if observed['result'] != 'pass' or not observed['CPU_feature_gate_forced_false']:
                    raise RuntimeError('Wrong cached unsupported-CPU result for ' + label)
                run('assembly-' + label, ['objdump', '-d', '-Mintel', str(binary)])
                assembly = (output / ('assembly-' + label + '.log')).read_text()
                if re.search(r'(?m)\t(?:v?pclmul[a-z0-9]*|crc32[a-z0-9]*)\s', assembly):
                    raise RuntimeError('CRC instruction emitted with CPU support forced false')
                report['cached_fallback_runs'].append(dict(
                    language=language, sanitized=sanitize, fallback='unsupported-CPU',
                    unsupported_CPU_assembly_checked=True, **observed))
            label = 'candidate-v6-cached-platform-fallback-' + language.replace('+', 'p')
            binary = compile_binary(label, output / 'candidate-headers', fixture,
                                    language=language,
                                    definitions=VERSIONS[6] + ['-U__BYTE_ORDER__'])
            observed = run('run-' + label, [str(binary), '--cached-only'], parse=True)
            if observed['result'] != 'pass' or observed['CPU_feature_gate_forced_false']:
                raise RuntimeError('Wrong cached platform-fallback result for ' + label)
            report['cached_fallback_runs'].append(dict(
                language=language, sanitized=False, fallback='platform', **observed))
        fallback_results = report['cached_fallback_runs']
        if any(row['checks'] != fallback_results[0]['checks']
               or row['digest'] != fallback_results[0]['digest'] for row in fallback_results):
            raise RuntimeError('Cached fallback cohorts disagree')
        summary = None
        if args.baseline_client is not None:
            for trial in range(args.trials):
                for cohort in source_sets:
                    observed = run('benchmark-' + cohort + '-' + str(trial),
                                   [str(binaries[cohort, 6]), '--benchmark', str(args.iterations)], parse=True)
                    report['benchmark_runs'].append(dict(cohort=cohort, trial=trial, **observed))
            for trial in range(args.trials):
                pair = [row for row in report['benchmark_runs'] if row['trial'] == trial]
                if pair[0]['volatile_sink'] != pair[1]['volatile_sink']:
                    raise RuntimeError('Benchmark checksums differ')
            summary = {}
            for cohort in source_sets:
                rows = [row for row in report['benchmark_runs'] if row['cohort'] == cohort]
                summary[cohort] = {
                    label: statistics.median(row[field] / args.iterations / 1e6 for row in rows)
                    for field, label in (
                        ('request_crc_ns', 'request_crc_ms_per_307_WRITE_batch'),
                        ('valid_reply_ns', 'reply_validation_ms_per_307_WRITE_batch'))}
        report.update(result='pass', benchmark_medians=summary,
                      standalone_C_and_CXX_compiles=4 * len(source_sets), changed_sources=[],
                      limitation='Cached CPU packet work only. No speed threshold. Hardware upload time and FPS require a separate authorized run on unchanged944A firmware.')
        changed = [name for name, digest in source_pins.items() if sha(name) != digest]
        if changed:
            raise RuntimeError('Source changed during tests ' + ', '.join(changed))
    except Exception as error:
        report.update(result='error', error=str(error))
    finally:
        report['elapsed_seconds'] = time.monotonic() - started
        with (output / 'result.json').open('x') as stream:
            json.dump(report, stream, indent=2)
            stream.write('\n')
    print(json.dumps({key: report.get(key) for key in ('result', 'error', 'benchmark_medians', 'elapsed_seconds')}, indent=2))
    return 0 if report['result'] == 'pass' else 1


if __name__ == '__main__':
    raise SystemExit(main())
