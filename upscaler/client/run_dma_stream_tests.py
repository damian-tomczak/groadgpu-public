#!/usr/bin/env python3
"""Actual low-level stream API with the retained CPU-only native DMA peer."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sanitize', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    peer = (root / 'test_taau_dmabuf_live.c').read_text()
    assert peer.count('int main(void)') == 1
    (output / 'stream_frame_peer.c').write_text(peer.replace('int main(void)', 'int retained_frame_peer_main(void)', 1))
    sources = [root / name for name in ('taau_live.c', 'taau_native_dma.c', 'taau_native_live.c',
                                       'test_taau_native_dma_stream.c')]
    inputs = sources + list(root.glob('*.h')) + [root / 'test_taau_dmabuf_live.c',
        root / 'test_taau_native_live.c', Path(__file__).resolve(),
        root.parent / 'vendor/gowin_pcie_demo/driver/gowin_stream_read.h',
        root.parent / 'vendor/gowin_pcie_demo/driver/gowin_frame_dmabuf.h']
    inputs += list((root.parent / 'vendor/gowin_pcie_demo/include').glob('*.h'))
    pins = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
    binary = output / 'test-dma-stream'
    command = ['cc', '-std=c11', '-g', '-Wall', '-Wextra', '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
               '-DTAAU_NATIVE_DMABUF=1', '-DTAAU_NATIVE_READ_RANGE=1', '-DTAAU_NATIVE_READ_STREAM=1',
               '-I' + str(output), '-I' + str(root),
               *[str(path) for path in sources], '-o', str(binary)]
    command += ['-O1', '-fsanitize=address,undefined', '-fno-omit-frame-pointer'] if args.sanitize else ['-O2']
    build = subprocess.run(command, capture_output=True, text=True, timeout=60)
    (output / 'compile.log').write_text(build.stdout + build.stderr)
    build.check_returncode()
    run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
    (output / 'run.log').write_text(run.stdout + run.stderr)
    run.check_returncode()
    observed = json.loads(run.stdout.splitlines()[-1])
    assert observed['result'] == 'pass' and observed['hardware_executed'] is False
    assert pins == {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
    result = dict(result='pass', hardware_executed=False, sanitized=args.sanitize, semantic=observed,
                  source_sha256=pins, compile_argv=command,
                  fixture_scope='Retained native peer main renamed only; ioctl callback added for stream response validation')
    with (output / 'result.json').open('x') as stream:
        json.dump(result, stream, indent=2)
        stream.write('\n')
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
