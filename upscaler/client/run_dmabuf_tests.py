#!/usr/bin/env python3
"""Offline direct-output DMA-BUF v4 regressions with CPU-read-only frame maps."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sanitize', action='store_true')
    parser.add_argument('--read-range', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    sources = [root / name for name in ('taau_live.c', 'taau_native_dma.c',
               'taau_native_live.c', 'test_taau_dmabuf_live.c')]
    inputs = sources + sorted(root.glob('*.h')) + [root / 'test_taau_native_live.c',
        root.parent / 'vendor/gowin_pcie_demo/driver/gowin_frame_dmabuf.h',
        root.parent / 'vendor/gowin_pcie_demo/include/gowin_frame_dmabuf_uapi.h',
        root.parent / 'vendor/gowin_pcie_demo/include/gowin_native_dma_uapi.h',
        root.parent / 'vendor/gowin_pcie_demo/include/gowin_pcie_bar_drv_uapi.h',
        root.parent / 'driver/taau_frame_validate.h', Path(__file__).resolve()]
    inputs += sorted((root.parent / 'include').glob('*.h'))
    digest = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
    hashes = {str(path.resolve()): digest(path) for path in inputs}
    (output / 'source-SHA256.json').write_text(json.dumps(hashes, indent=2) + '\n')
    command = [*shlex.split(os.environ.get('CC', 'cc')), '-std=c11',
               '-O1' if args.sanitize else '-O2', '-g', '-Wall', '-Wextra',
               '-Wpedantic', '-Wconversion', '-Wshadow', '-Werror',
               '-DTAAU_NATIVE_DMABUF=1']
    if args.read_range:
        command += ['-DTAAU_NATIVE_READ_RANGE=1']
    if args.sanitize:
        command += ['-fsanitize=address,undefined', '-fno-omit-frame-pointer']
    command += [str(path) for path in sources] + ['-o', str(output / 'test')]
    started = time.monotonic()
    with (output / 'compile.log').open('xb') as log:
        subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, check=True)
    with (output / 'test.log').open('xb') as log:
        subprocess.run([str(output / 'test')], stdout=log, stderr=subprocess.STDOUT,
                       timeout=180, check=True)
    assert hashes == {str(path.resolve()): digest(path) for path in inputs}, \
        'Sources changed during validation; rerun against final sources'
    result = dict(schema='direct-dmabuf-v5-semantic-regressions-v1' if args.read_range else
                        'direct-dmabuf-v4-semantic-regressions-v1', result='pass',
        wire_version=5 if args.read_range else 4,
        hardware_executed=False, kernel_driver_executed=False,
        source_sha256=hashes, sanitized=args.sanitize, compile_argv=command,
        elapsed_seconds=time.monotonic() - started, executable_sha256=digest(output / 'test'),
        log_sha256=digest(output / 'test.log'),
        coverage=['whole1280x720frames, slotorder0/0/1 and titlebar/pagepadding',
                  '1226RAW/frame with2106/2107page-containedDATA and oneFENCE/RAW',
                  'CPU-read-only presentation mappings outside injected device writes',
                  'delayedheader/fence, staleheader/fence including identicaloldpixels',
                  'CRC/partialDMA, EINTRdoorbell, export/begin/end failures and stickyabort',
                  'partialsecondDATA, secondDATAEINTR and BARunavailable after reset',
                  'legacydestination untouched afterfault, FD/map cleanup'])
    if args.read_range:
        result['coverage'].append('59 READ_RANGE requests,1226 checked HEADER/DATA/FENCE chunks per frame')
    (output / 'result.json').write_text(json.dumps(result, indent=2) + '\n')
    print(f'Direct DMA-BUF v{result["wire_version"]} semantic peer PASS:', output)


if __name__ == '__main__':
    main()
