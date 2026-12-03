#!/usr/bin/env python3
"""Differential guard tests and bounded CPU benchmark using exact DMA sources."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import time


HERE = Path(__file__).resolve().parent


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--baseline-source', type=Path, required=True)
    parser.add_argument('--candidate-source', type=Path, default=HERE / 'taau_native_dma.c')
    parser.add_argument('--benchmark-calls', type=int, default=5000)
    args = parser.parse_args()
    if not 1 <= args.benchmark_calls <= 100000:
        parser.error('Benchmark calls must be between 1 and 100000')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    sources = dict(baseline=args.baseline_source.resolve(), candidate=args.candidate_source.resolve())
    fixture = HERE / 'test_taau_guard_reduction.c'
    primary = HERE / 'test_taau_native_dma.c'
    inputs = list(sources.values()) + [fixture, primary, Path(__file__).resolve(),
        HERE / 'taau_native_dma.h', HERE / 'taau_native_dma_test.h',
        HERE.parent / 'vendor/gowin_pcie_demo/include/gowin_pcie_bar_drv_uapi.h',
        HERE.parent / 'vendor/gowin_pcie_demo/include/gowin_frame_dmabuf_uapi.h',
        HERE.parent / 'vendor/gowin_pcie_demo/include/gowin_native_dma_uapi.h',
        HERE.parent / 'vendor/gowin_pcie_demo/driver/gowin_stream_read.h']
    pins = {str(path): sha(path) for path in inputs}
    environment = dict(os.environ, ASAN_OPTIONS='detect_leaks=1:halt_on_error=1:abort_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
    report = dict(result='error', software_only=True, hardware_executed=False,
                  FPGA_tools_executed=False, source_sha256=pins, commands=[],
                  focused_runs=[], primary_runs=[], benchmark_runs=[])
    started = time.monotonic()

    def run(label, command, parse=False, timeout=180):
        execution = subprocess.run(command, capture_output=True, text=True,
                                   stdin=subprocess.DEVNULL, env=environment, timeout=timeout)
        log = output / (label + '.log')
        log.write_text(execution.stdout + execution.stderr)
        report['commands'].append(dict(label=label, argv=[str(value) for value in command],
                                       returncode=execution.returncode, log_sha256=sha(log)))
        if execution.returncode:
            raise RuntimeError(label + ' failed, see retained log')
        return json.loads(execution.stdout.splitlines()[-1]) if parse else execution.stdout

    try:
        compiler = shutil.which('cc')
        if compiler is None:
            raise RuntimeError('C compiler is required')
        run('compiler', [compiler, '--version'])
        modes = [('strict', []), ('sanitize', ['-O1', '-fsanitize=address,undefined', '-fno-omit-frame-pointer']),
                 ('no-sse2', ['-mno-sse2']),
                 ('no-sse2-sanitize', ['-mno-sse2', '-O1', '-fsanitize=address,undefined', '-fno-omit-frame-pointer'])]
        binaries = {}
        for cohort, source in sources.items():
            for mode, flags in modes:
                label = cohort + '-' + mode
                binary = output / label
                command = [compiler, '-std=c11', '-O2', '-g', '-Wall', '-Wextra', '-Wpedantic',
                           '-Wconversion', '-Wshadow', '-Werror', '-I', str(HERE), *flags,
                           '-DGUARD_TEST_DMA_SOURCE="' + str(source) + '"',
                           str(fixture), '-o', str(binary)]
                run('compile-' + label, command)
                observed = run('run-' + label, [str(binary)], parse=True)
                if observed['result'] != 'pass' or observed['hardware_executed']:
                    raise RuntimeError('Incorrect focused summary for ' + label)
                report['focused_runs'].append(dict(cohort=cohort, mode=mode, **observed))
                binaries[cohort, mode] = binary
        counts = {item['checks'] for item in report['focused_runs']}
        if len(counts) != 1:
            raise RuntimeError('Baseline, candidate and fallback focused counts differ')
        for mode, flags in modes:
            label = 'primary-' + mode
            binary = output / label
            command = [compiler, '-std=c11', '-O2', '-g', '-Wall', '-Wextra', '-Wpedantic',
                       '-Wconversion', '-Wshadow', '-Werror', '-I', str(HERE), *flags,
                       str(sources['candidate']), str(primary), '-o', str(binary)]
            run('compile-' + label, command)
            text = run('run-' + label, [str(binary)])
            checks = int(text.splitlines()[-1].split()[0])
            report['primary_runs'].append(dict(mode=mode, checks=checks))
        if len({item['checks'] for item in report['primary_runs']}) != 1:
            raise RuntimeError('Primary SSE2 and fallback test counts differ')
        for trial in range(3):
            for position, cohort in enumerate(('baseline', 'candidate', 'candidate', 'baseline')):
                label = 'benchmark-' + str(trial) + '-' + str(position) + '-' + cohort
                observed = run(label, [str(binaries[cohort, 'strict']), '--benchmark', str(args.benchmark_calls)], parse=True)
                if (observed['sink'] != args.benchmark_calls or observed['hardware_executed'] or
                        observed['protected_bytes_per_call'] != 29696):
                    raise RuntimeError('Invalid CPU benchmark result')
                report['benchmark_runs'].append(dict(cohort=cohort, trial=trial, position=position, **observed))
        summary = {}
        for cohort in sources:
            times = [item['elapsed_ns'] / item['calls'] for item in report['benchmark_runs']
                     if item['cohort'] == cohort]
            summary[cohort] = dict(median_ns_per_guard=statistics.median(times),
                                   median_ms_per_307_calls=statistics.median(times) * 307 / 1e6)
        changed = [path for path, digest in pins.items() if sha(path) != digest]
        if changed:
            raise RuntimeError('Source changed during tests ' + ', '.join(changed))
        report.update(result='pass', changed_sources=[], benchmark_summary=summary,
            behavior_tradeoff='The SSE2 path observes remaining protected mapped bytes after the first mismatch, then returns before the existing caller fault/abort handling.',
            limitation='Cached CPU mappings and deterministic fixtures only. Hardware correctness, volatile access ordering in the actual build and upload/FPS impact require separate validation.')
    except Exception as error:
        report['error'] = str(error)
    finally:
        report['elapsed_seconds'] = time.monotonic() - started
        with (output / 'result.json').open('x') as stream:
            json.dump(report, stream, indent=2)
            stream.write('\n')
    print(json.dumps({key: report.get(key) for key in ('result', 'error', 'benchmark_summary', 'elapsed_seconds')}, indent=2))
    return 0 if report['result'] == 'pass' else 1


if __name__ == '__main__':
    raise SystemExit(main())
