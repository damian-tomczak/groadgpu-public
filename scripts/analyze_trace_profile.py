#!/usr/bin/env python3
"""Validate a complete functional Quake replay and summarize phase occupancy."""

import argparse
import hashlib
import json
from pathlib import Path


def memory_words(path):
    words = []
    for line in path.read_text().splitlines():
        for token in line.split('//', 1)[0].split():
            if token.startswith('@'):
                if int(token[1:], 16) != len(words):
                    raise ValueError('Noncontiguous output memory')
            else:
                words.append(int(token, 16))
    return words


def pixels_from_words(words):
    output = bytearray()
    for word in words:
        for pixel in range(4):
            color = (word >> (pixel * 32)) & 0xffffffff
            output.extend(((color >> 16) & 255, (color >> 8) & 255, color & 255))
    return bytes(output)


def ppm_rgb(path):
    header, geometry, maximum, pixels = path.read_bytes().split(b'\n', 3)
    if header != b'P6' or geometry != b'640 360' or maximum != b'255':
        raise ValueError('Unexpected reference PPM geometry or encoding')
    if len(pixels) != 640 * 360 * 3:
        raise ValueError('Incomplete reference PPM')
    return pixels


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    parser.add_argument('--reference', type=Path)
    args = parser.parse_args()
    output = args.output.resolve()
    profile = json.loads((output / 'profile.json').read_text())
    fixture = json.loads((output / 'fixture.json').read_text())
    if fixture['draws'] != 2219 or profile['source_draws'] != 2219:
        raise ValueError('Incomplete preserved draw sequence')
    if profile['stream_triangles'] != profile['geometry_output_triangles']:
        raise ValueError('Geometry frontend and renderer stream counts disagree')
    if profile['stream_vertex_tokens'] != 3 * profile['stream_triangles']:
        raise ValueError('Incomplete geometry stream')
    total = profile['gpu_busy_cycles']
    phases = profile['exclusive_gpu_cycles']
    if total <= 0 or sum(phases.values()) != total:
        raise ValueError('Exclusive phase accounting does not sum to the render interval')
    words = memory_words(output / 'present-final.mem')
    if len(words) != 640 * 360 // 4:
        raise ValueError('Incomplete full presented framebuffer')
    pixels = pixels_from_words(words)
    ppm = b'P6\n640 360\n255\n' + pixels
    (output / 'frame.ppm').write_bytes(ppm)
    record = {
        'result': 'complete-functional-trace-profile',
        'draws': fixture['draws'],
        'geometry': [640, 360],
        'render_scale': 1,
        'frame_sha256': hashlib.sha256(ppm).hexdigest(),
        'profile': profile,
        'exclusive_gpu_percent': {key: value * 100.0 / total
                                  for key, value in phases.items()},
        'setup_bin_overlap_saved_cycles_upper_bound': min(
            phases['setup_compute'] + phases['setup_write'], phases['bin']),
        'hardware_frame_comparison': None,
        'limitations': [
            'The AXI memory model is not calibrated to the board MIG.',
            'Per-lane and TMU occupancy metrics overlap and cannot be summed as frame time.',
            'This is functional simulation, with no hardware FPS or post-route timing claim.',
            'Existing AXI bursts crossing 4 KiB are counted and serviced as bounded INCR requests. This model does not qualify AXI protocol compliance.',
        ],
    }
    reference = args.reference
    if reference is None:
        repo = Path(__file__).resolve().parents[1]
        retained = repo / 'build/diagnostics/native-quad-pipeline-hardware-20261115-FIRST'
        candidates = [p for p in retained.rglob('*.ppm') if '/dumps/fpga/' in str(p)]
        expected = 'd121710ef0eb17b2e842f709691799e017df022a37a6ac1fd31fcf284b262370'
        candidates = [p for p in candidates
                      if hashlib.sha256(p.read_bytes()).hexdigest() == expected]
        if len(candidates) == 1:
            reference = candidates[0]
    if reference is not None:
        expected_pixels = ppm_rgb(reference)
        different_bytes = sum(a != b for a, b in zip(pixels, expected_pixels))
        different_pixels = sum(pixels[i:i + 3] != expected_pixels[i:i + 3]
                               for i in range(0, len(pixels), 3))
        record['hardware_frame_comparison'] = {
            'reference': str(reference.resolve()),
            'reference_sha256': hashlib.sha256(reference.read_bytes()).hexdigest(),
            'different_pixels': different_pixels,
            'different_bytes': different_bytes,
            'comparison_pass': different_bytes == 0,
        }
        if different_bytes:
            record['result'] = 'functional-profile-frame-differs-from-retained-hardware'
    with (output / 'RESULT.json').open('x') as stream:
        json.dump(record, stream, indent=2)
        stream.write('\n')
    print(json.dumps({key: value for key, value in record.items()
                      if key != 'profile'}, indent=2))
    return 0 if record['hardware_frame_comparison'] and record['hardware_frame_comparison']['comparison_pass'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
