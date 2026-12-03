#!/usr/bin/env python3
"""Check packed-input reuse with fake DDR and the retained transport peer."""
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


def peer_source(path):
    text = path.read_text()
    if '    bool sparse_source, packet_pages;' in text:
        # The normal peer already admits sparse updates while checking the
        # complete source image at EXEC. Keep those independent checks active.
        required = (
            'CHECK(p->sparse_source ? x->ddr_offset >= p->upload_next :',
            'CHECK(p->sparse_source ? p->source_base == f->color_base :',
            'CHECK(!memcmp(v, p->expected + (size_t)y * p->expected_stride, (size_t)p->iw * 4));',
            'CHECK(p->sparse_source ? p->upload_bytes <= f->color_stride * p->ih :',
        )
        if not all(fragment in text for fragment in required):
            raise RuntimeError('Sparse peer lacks complete source validation')
        return text.replace('#define _DEFAULT_SOURCE\n', '', 1)
    replacements = [
        ('#define _DEFAULT_SOURCE\n', ''),
        ('    bool regular, configured, output_owned;',
         '    bool regular, configured, output_owned;\n'
         '    bool sparse_source, packet_pages;\n    uint32_t source_base;'),
        ('        CHECK((x->ddr_offset & 4095u) + x->bytes <= 4096u);',
         '        CHECK(p->packet_pages || (x->ddr_offset & 4095u) + x->bytes <= 4096u);'),
        ('            CHECK(x->ddr_offset == p->upload_next);',
         '            CHECK(p->sparse_source ? x->ddr_offset >= p->upload_next : '
         'x->ddr_offset == p->upload_next);'),
        ('            p->upload_next += x->bytes; p->upload_bytes += x->bytes;',
         '            p->upload_next = x->ddr_offset + x->bytes; p->upload_bytes += x->bytes;'),
        ('        CHECK(p->upload_base == f->color_base);\n'
         '        CHECK(p->upload_bytes == f->color_stride * p->ih);',
         '        CHECK(p->sparse_source ? p->source_base == f->color_base : '
         'p->upload_base == f->color_base);\n'
         '        CHECK(p->sparse_source ? p->upload_bytes <= f->color_stride * p->ih :\n'
         '              p->upload_bytes == f->color_stride * p->ih);'),
    ]
    for old, new in replacements:
        if text.count(old) != 1:
            raise RuntimeError('Retained DDR model context changed ' + repr(old))
        text = text.replace(old, new, 1)
    # Sparse mode changes admission/accounting only. The existing complete
    # input-memory comparison at EXEC and output/guard checks remain present.
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path)
    parser.add_argument('--model', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--sanitize', action='store_true')
    parser.add_argument('--native-upload-policy', choices=('fixed', 'greedy'), default='greedy',
                        help='expected native3008B upload policy, including frozen-client regressions')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    source = (args.source or root / 'taau_live.c').resolve()
    model = (args.model or root / 'test_taau_live.c').resolve()
    fixture = root / 'test_taau_source_reuse.c'
    output = (args.output or Path(tempfile.mkdtemp(prefix='taau-source-reuse-'))).resolve()
    output.mkdir(parents=True, exist_ok=True)
    if (output / 'RESULT.json').exists():
        raise RuntimeError('Use a fresh evidence directory')
    pins = {str(path): sha(path) for path in (source, model, fixture, Path(__file__).resolve())}
    with (output / 'source_reuse_peer.c').open('x') as stream:
        stream.write(peer_source(model))
    binary = output / 'source-reuse-checks'
    dependency = output / 'source-reuse.d'
    command = [*shlex.split(os.environ.get('CC', 'cc')), '-std=c11', '-D_DEFAULT_SOURCE',
               '-g', '-Wall', '-Wextra', '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
               '-DEXPECT_GREEDY_NATIVE_UPLOAD=' + ('1' if args.native_upload_policy == 'greedy' else '0'),
               '-DROW_REUSE_SOURCE=' + json.dumps(str(source)),
               '-I' + str(output), '-I' + str(model.parent), '-MMD', '-MF', str(dependency)]
    command += ['-O1', '-fsanitize=address,undefined', '-fno-omit-frame-pointer'] \
        if args.sanitize else ['-O2']
    command += [str(fixture), '-o', str(binary)]
    compiled = subprocess.run(command, capture_output=True, text=True, timeout=60)
    (output / 'compile.log').write_text(compiled.stdout + compiled.stderr)
    compiled.check_returncode()
    for name in shlex.split(dependency.read_text().replace('\\\n', ' ').split(':', 1)[1]):
        path = Path(name).resolve()
        digest = sha(path)
        if str(path) in pins and pins[str(path)] != digest:
            raise RuntimeError('Source changed during compilation')
        pins[str(path)] = digest
    environment = dict(os.environ, ASAN_OPTIONS='detect_leaks=1:halt_on_error=1',
                       UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
    run = subprocess.run([str(binary)], capture_output=True, text=True, env=environment, timeout=240)
    (output / 'run.log').write_text(run.stdout + run.stderr)
    run.check_returncode()
    semantic = json.loads(run.stdout.splitlines()[-1])
    assert semantic['result'] == 'pass' and not semantic['hardware_executed']
    assert semantic['native_upload_policy'] == args.native_upload_policy
    assert pins == {path: sha(path) for path in pins}
    result = dict(result='source-row-reuse-functional-pass', sanitized=args.sanitize,
        native_upload_policy=args.native_upload_policy,
        semantic=semantic, source_sha256=pins, compile_argv=command,
        binary_sha256=sha(binary), hardware_executed=False, network_executed=False,
        scope='Actual source, complete fake-DDR input parity at EXEC, full output parity, '
              'Independent bytewise fixed/greedy native3008B upload oracle and command-budget '
              'accounting, 32B modified-block bounding, packet/page/tail/padding, pre-upload snapshot, '
              'successful chunk accounting and partial/late sticky errors.')
    with (output / 'RESULT.json').open('x') as stream:
        json.dump(result, stream, indent=2)
        stream.write('\n')
    print(json.dumps(dict(result=result['result'], checks=semantic['checks'],
                          sanitized=args.sanitize, receipt=str(output / 'RESULT.json')), indent=2))


if __name__ == '__main__':
    main()
