#!/usr/bin/env python3
"""Check the actual asynchronous presenter with blocking, ownership-only peers."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--output', type=Path)
    args = cli.parse_args()
    root = Path(__file__).resolve().parents[2]
    output = (args.output or Path(tempfile.mkdtemp(prefix='groad-async-present-'))).resolve()
    output.mkdir(parents=True, exist_ok=True)
    if (output / 'RESULT.json').exists():
        raise RuntimeError('Use a fresh evidence directory')
    fixture = root / 'tests/gl1/taau_async_present.c'
    presenter = root / 'tyrquake/common/groad_tang_present.c'
    inputs = [fixture, presenter, presenter.with_suffix('.h'), Path(__file__).resolve()]
    pins = {str(path): sha(path) for path in inputs}
    environment = dict(os.environ, GROAD_TANG_ASYNC='1',
                       ASAN_OPTIONS='detect_leaks=1:halt_on_error=1:abort_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1',
                       TSAN_OPTIONS='halt_on_error=1:exitcode=66')
    for name in ('GROAD_TANG_PROFILE', 'GROAD_TANG_HW_PROFILE',
                 'GROAD_TANG_CAPTURE_DIR', 'GROAD_TANG_CAPTURE_SKIP',
                 'GROAD_TANG_CAPTURE_FRAMES', 'GROAD_TAAU_CAPTURE_DIR'):
        environment.pop(name, None)
    result = dict(result='error', hardware_executed=False, FPGA_tools_executed=False,
                  source_sha256=pins, commands=[], cohorts={})

    def run(label, argv, require_success=True, env_overrides=None):
        selected_environment = dict(environment, **(env_overrides or {}))
        observed = subprocess.run([str(value) for value in argv], stdin=subprocess.DEVNULL,
                                  text=True, capture_output=True, timeout=45, env=selected_environment)
        log = output / (label + '.log')
        log.write_text(observed.stdout + observed.stderr)
        result['commands'].append(dict(label=label, argv=[str(value) for value in argv],
                                       returncode=observed.returncode, log_sha256=sha(log)))
        if require_success and observed.returncode:
            raise RuntimeError(label + ' failed, see retained log')
        return observed

    compiler = shlex.split(os.environ.get('CC', 'cc'))
    common = [*compiler, '-std=c11', '-g', '-Wall', '-Wextra', '-Wpedantic', '-Werror',
              '-DGROAD_TANG_LIVE', '-DGROAD_TANG_DMABUF', '-DGROAD_TANG_READ_STREAM',
              '-I' + str(root / 'host/linux'), '-I' + str(root / 'tyrquake/common'),
              '-I' + str(root / 'upscaler/client'), '-I' + str(root / 'upscaler/include'),
              '-pthread']

    def compile_case(name, flags):
        binary = output / name
        dependency = output / (name + '.d')
        run(name + '-compile', [*common, *flags, '-MMD', '-MF', dependency,
                               fixture, presenter, '-lm', '-o', binary])
        for name in shlex.split(dependency.read_text().replace('\\\n', ' ').split(':', 1)[1]):
            path = Path(name).resolve()
            observed = sha(path)
            if str(path) in pins and pins[str(path)] != observed:
                raise RuntimeError('Compiled source changed ' + str(path))
            pins[str(path)] = observed
        return binary

    try:
        for name, flags in [('strict', ['-O2']),
                            ('sanitized', ['-O1', '-fsanitize=address,undefined',
                                           '-fno-omit-frame-pointer'])]:
            binary = compile_case(name, flags)
            completed = run(name, [binary])
            semantic = json.loads(completed.stdout.splitlines()[-1])
            if semantic['result'] != 'pass' or semantic['hardware_executed']:
                raise RuntimeError('Unexpected async semantic result')
            result['cohorts'][name] = semantic
        profiled = run('profiled', [output / 'strict'],
                       env_overrides={'GROAD_TANG_PROFILE': '1'})
        profile_rows = [json.loads(line[len('TAAU_PROFILE '):])
                        for line in profiled.stderr.splitlines() if line.startswith('TAAU_PROFILE ')]
        if not profile_rows or not any(row['result'] == 'error' for row in profile_rows):
            raise RuntimeError('Missing async success/error profiles')
        for row in profile_rows:
            if row['schema'] != 'groad-taau-present-async-profile-v1':
                raise RuntimeError('Async presenter emitted an unexpected profile schema')
            if row['timing_valid'] and sum(row['phases_ns'].values()) != row['latency_ns']:
                raise RuntimeError('Async latency components do not conserve the whole interval')
            if row['output_cpu_copy_bytes'] != 0:
                raise RuntimeError('Unexpected CPU output-copy accounting')
            if row['result'] == 'success':
                if not (row['render_begin_ns'] <= row['render_end_ns'] <= row['queued_ns']
                        <= row['worker_begin_ns'] <= row['worker_end_ns'] <= row['submitted_ns']):
                    raise RuntimeError('Async per-job timestamps are reordered')
                if row['accepted_frames'] != row['completed_frames'] + row['pending_frames']:
                    raise RuntimeError('Async accepted/completed/pending counts disagree')
                if row['input_cpu_copy_bytes'] != 640 * 360 * 4:
                    raise RuntimeError('Async owned input-copy accounting differs')
        result['profile_rows_checked'] = len(profile_rows)
        probe = output / 'tsan-probe.c'
        probe.write_text('int main(void) { return 0; }\n')
        probe_binary = output / 'tsan-probe'
        built = run('tsan-probe-compile', [*compiler, '-fsanitize=thread', '-pthread',
                                         str(probe), '-o', str(probe_binary)], False)
        if built.returncode:
            result['thread_sanitizer'] = dict(available=False, reason='Compiler/runtime unavailable',
                                               detail=built.stderr[-1000:])
        else:
            checked = run('tsan-probe', [probe_binary], False)
            if checked.returncode:
                if 'ThreadSanitizer: unexpected memory mapping' not in checked.stderr:
                    raise RuntimeError('ThreadSanitizer probe failed unexpectedly')
                result['thread_sanitizer'] = dict(available=False,
                    reason='ThreadSanitizer runtime rejects this host memory layout',
                    detail=checked.stderr.strip())
            else:
                binary = compile_case('thread-sanitized', ['-O1', '-fsanitize=thread',
                                                           '-fno-omit-frame-pointer'])
                checked = run('thread-sanitized', [binary], False)
                if checked.returncode and 'ThreadSanitizer: unexpected memory mapping' in checked.stderr:
                    result['thread_sanitizer'] = dict(available=False,
                        reason='ThreadSanitizer runtime rejects the test executable memory layout',
                        detail=checked.stderr.strip())
                elif checked.returncode:
                    raise RuntimeError('ThreadSanitizer reported a failing async test')
                else:
                    semantic = json.loads(checked.stdout.splitlines()[-1])
                    if semantic['result'] != 'pass':
                        raise RuntimeError('ThreadSanitizer semantic result failed')
                    result['cohorts']['thread-sanitized'] = semantic
                    result['thread_sanitizer'] = dict(available=True, result='pass')
        if any(sha(Path(path)) != expected for path, expected in pins.items()):
            raise RuntimeError('Pinned async test input changed during validation')
        frozen = output / 'frozen-inputs'
        for path in pins:
            source = Path(path)
            destination = frozen / source.relative_to(root)
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, destination)
        result['result'] = 'pass'
    except Exception as error:
        result['error'] = str(error)
    with (output / 'RESULT.json').open('x') as stream:
        json.dump(result, stream, indent=2)
        stream.write('\n')
    print(json.dumps({key: result.get(key) for key in
                      ('result', 'error', 'cohorts', 'thread_sanitizer')}, indent=2))
    return 0 if result['result'] == 'pass' else 1


if __name__ == '__main__':
    raise SystemExit(main())
