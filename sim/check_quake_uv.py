#!/usr/bin/env python3
"""Independent rational reference for the captured polygon, no float/ggeo oracle."""
import argparse
import json
from fractions import Fraction as F
from pathlib import Path


def nearest(q):
    q = F(q)
    sign = -1 if q < 0 else 1
    q = abs(q)
    return sign * ((2 * q.numerator + q.denominator) // (2 * q.denominator))


def signed(n, bits):
    n &= (1 << bits) - 1
    return n - (1 << bits) if n & (1 << (bits - 1)) else n


def vertex(token, input_fractions=False):
    result = [signed(token, 16), signed(token >> 16, 16)] + [
        signed(token >> b, 32) for b in (32, 64, 96, 128)]
    if input_fractions:
        assert token >> 244 == 0xf81 and (token >> 243) & 1
        for i, bit in enumerate((192, 209, 226), 3):
            delta = signed(token >> bit, 17)
            assert -(1 << 16) <= delta < (1 << 16)
            result[i] += F(delta, 256)
    return result


def interpolate(vertices, x, y):
    (x0, y0), (x1, y1), (x2, y2) = [v[:2] for v in vertices]
    area = (x1-x0)*(y2-y0) - (x2-x0)*(y1-y0)
    w1 = F((x-x0)*(y2-y0) - (x2-x0)*(y-y0), area)
    w2 = F((x1-x0)*(y-y0) - (x-x0)*(y1-y0), area)
    return [sum(w*v[i] for w, v in zip((1-w1-w2, w1, w2), vertices))
            for i in range(2, len(vertices[0]))]


def source_vertices(fixture):
    matrix = fixture['matrix_q16']
    vx, vy, width, height = fixture['viewport']
    result = []
    for v in fixture['vertices']:
        position = v[:3] + [65536]
        clip = [sum(F(matrix[4*r+k] * position[k], 65536) for k in range(4))
                for r in range(4)]
        x, y, _, w = clip
        assert w > 0
        # Exact perspective interpolation, before any quantization of 1/w.
        result.append([vx + (1+x/w)*width/2, vy + (1-y/w)*height/2,
                       F(v[3], 32768)/w, F(v[4], 32768)/w, 1/w])
    return result


def check(fixture, log, report_only=False, input_fractions=False, legacy_log=None):
    assert fixture['texture'] == {'width': 64, 'height': 64,
                                  'min_filter': 9728, 'mag_filter': 9728,
                                  'wrap_s': 10497, 'wrap_t': 10497}
    tokens, planes, precision, pixels, projects, results = {}, {}, {}, [], [], []
    fractions = []
    for line in log.splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == 'TOKEN':
            tokens[int(fields[1]), int(fields[2])] = int(fields[3], 16)
        elif fields[0] == 'PLANE':
            planes[int(fields[1]), int(fields[2])] = list(map(int, fields[3:]))
        elif fields[0] == 'PRECISION':
            precision[int(fields[1]), int(fields[2])] = int(fields[3])
        elif fields[0] == 'PIXEL':
            pixels.append(list(map(int, fields[1:])))
        elif fields[0] == 'PROJECT':
            projects.append(list(map(int, fields[1:])))
        elif fields[0] == 'PROJECT_RESULT':
            results.append(list(map(int, fields[1:])))
        elif fields[0] == 'PROJECT_FRACTION':
            fractions.append(list(map(int, fields[1:])))
    assert len(tokens) == 40 and len(projects) == len(results) == 30
    assert len(planes) == 10 and len(pixels) == 360
    assert all(tokens[0, i] == tokens[1, i] for i in range(20))
    assert all(planes[0, i] == planes[1, i] for i in range(5))
    assert [p[1:] for p in pixels[:180]] == [p[1:] for p in pixels[180:]]
    assert len(fractions) == (len(projects) if input_fractions else 0)
    if legacy_log is not None:
        assert input_fractions
        legacy_tokens = {}
        for line in legacy_log.splitlines():
            fields = line.split()
            if fields and fields[0] == 'TOKEN':
                legacy_tokens[int(fields[1]), int(fields[2])] = int(fields[3], 16)
        assert tokens.keys() == legacy_tokens.keys()
        for key, token in tokens.items():
            mask = (1 << (192 if key[1] % 4 else 256)) - 1
            assert token & mask == legacy_tokens[key] & mask, \
                f'fraction extension changed legacy fallback vertex/header {key}'
    if not input_fractions:
        assert all(token >> 192 == 0 for (run, i), token in tokens.items()
                   if i % 4 != 0), 'legacy vertex reserved words changed'
    if not report_only:
        assert len(precision) == 10 and set(precision.values()) == {16}, \
            'all captured planes must retain the additional eight fractional bits'
    for (run, triangle), coeff in planes.items():
        use_fraction = input_fractions and precision.get((run, triangle), 8) == 16
        verts = [vertex(tokens[run, triangle*4+i], use_fraction) for i in (1, 2, 3)]
        verts = [[F(t[0], 16), F(t[1], 16), *t[3:]] for t in verts]
        origin = interpolate(verts, F(0), F(0))
        right = interpolate(verts, F(1), F(0))
        below = interpolate(verts, F(0), F(1))
        expected = []
        scale = 1 << precision.get((run, triangle), 8)
        for i in range(3):
            dx = nearest((right[i]-origin[i])*scale)
            dy = nearest((below[i]-origin[i])*scale)
            # Quantized gradients anchored at vertex zero, pixel-centre bias.
            c = nearest(verts[0][i+2]*scale - dx*verts[0][0] - dy*verts[0][1])
            c += nearest(F(dx+dy, 2))
            expected.extend((dx, dy, c))
        assert coeff == expected, f'attribute setup differs at triangle {triangle}'
        for i in (0, 3, 6):
            dx, dy, c = coeff[i:i+3]
            assert all(-(1 << 31) <= c+dx*x+dy*y < (1 << 31)
                       for x in (0, 2048) for y in (0, 1024)), \
                'boosted plane must fit the complete raster domain and quad edges'
    rounding_errors = 0
    vertex_error = []
    legacy_vertex_error = []
    for project_index, (p, r) in enumerate(zip(projects, results)):
        run, _, _, _, w, u, v = p
        rr, iw, uw, vw = r
        assert run == rr and iw == nearest(F(1 << 32, w))
        if input_fractions:
            fr, iw_delta, u_delta, v_delta, valid = fractions[project_index]
            assert fr == run and valid == 1
            assert -128 <= iw_delta <= 128
            assert all(-(1 << 16) <= delta < (1 << 16) for delta in (u_delta, v_delta))
            assert iw*256 + iw_delta == nearest(F(1 << 40, w))
            # Every post-clip viewport result must survive the frontend's
            # cached triangle/emit registers and the stalled stream unchanged.
            triangle, corner = divmod(project_index % 15, 3)
            token = tokens[run, triangle*4+corner+1]
            decoded = vertex(token, True)
            assert decoded[3:] == [F(uw*256+u_delta, 256),
                                   F(vw*256+v_delta, 256),
                                   F(iw*256+iw_delta, 256)]
        else:
            iw_delta = u_delta = v_delta = 0
        for value, projected in ((u, uw), (v, vw)):
            expected = nearest(F(value*iw, 65536))
            rounding_errors += projected != expected
            legacy_vertex_error.append(abs(F(2*projected, iw)-F(value, 32768))*64)
        for value, projected, delta in ((u, uw, u_delta), (v, vw, v_delta)):
            high = projected*256 + delta
            high_iw = iw*256 + iw_delta
            if input_fractions:
                assert high == nearest(F(value << 24, w)), \
                    'projection discarded fractional bits before setup'
                # Bound quotient reconstruction from independent rational
                # rounding errors <=1/2 high unit in both numerator/denominator.
                exact_iw = F(1 << 40, w)
                ratio_error_bound = F(64)*(1 + abs(F(value, 32768))) / (exact_iw-F(1, 2))
                actual_error = abs(F(2*high, high_iw)-F(value, 32768))*64
                assert actual_error <= ratio_error_bound
            vertex_error.append(abs(F(2*high, high_iw)-F(value, 32768))*64)
    reference = source_vertices(fixture)
    totals = {name: [] for name in ('vertex_interpolation', 'plane', 'final')}
    texel_mismatches = 0
    plane_quantization = []
    final_quantization = []
    worst = (F(-1), None)
    for run, triangle, x, y, u, v, iw, out_u, out_v in pixels:
        coeff = planes[run, triangle]
        assert [u, v, iw] == [coeff[i+2]+coeff[i]*x+coeff[i+1]*y
                              for i in (0, 3, 6)]
        assert iw > 0
        assert abs(out_u-nearest(F(u*65536, iw))) <= 1
        assert abs(out_v-nearest(F(v*65536, iw))) <= 1
        parent = (tokens[run, triangle*4] >> 68) & 0xffffffff
        assert parent < 3
        src = [reference[0], reference[parent+1], reference[parent+2]]
        exact = interpolate(src, F(2*x+1, 2), F(2*y+1, 2))
        exact_uv = [exact[0]/exact[2], exact[1]/exact[2]]
        use_fraction = input_fractions and precision.get((run, triangle), 8) == 16
        verts = [vertex(tokens[run, triangle*4+i], use_fraction) for i in (1, 2, 3)]
        quantized = [[F(t[0], 16), F(t[1], 16), *t[3:]] for t in verts]
        q = interpolate(quantized, F(2*x+1, 2), F(2*y+1, 2))
        candidates = {'vertex_interpolation': [2*q[0]/q[2], 2*q[1]/q[2]],
                      'plane': [F(2*u, iw), F(2*v, iw)],
                      'final': [F(out_u, 32768), F(out_v, 32768)]}
        for name, uv in candidates.items():
            totals[name].extend(abs(a-b)*64 for a, b in zip(uv, exact_uv))
        for name, errors in (('plane', plane_quantization),
                             ('final', final_quantization)):
            errors.extend(abs(a-b)*64 for a, b in
                          zip(candidates[name], candidates['vertex_interpolation']))
        sample_error = max(abs(a-b)*64 for a, b in zip(candidates['final'], exact_uv))
        if sample_error > worst[0]:
            worst = (sample_error, (run, triangle, x, y))
        texel_mismatches += any(int(a*64 // 1) % 64 != int(b*64 // 1) % 64
                                for a, b in zip(candidates['final'], exact_uv))
    print(f'Quake UV: {len(pixels)} samples, non-nearest vertex results={rounding_errors}')
    print(f'Vertex reconstruction maximum error: {float(max(vertex_error)):.6f} texel')
    if input_fractions:
        print(f'Without projection fractions: {float(max(legacy_vertex_error)):.6f} texel')
    for name, errors in totals.items():
        print(f'{name}: mean={float(sum(errors)/len(errors)):.6f} '
              f'max={float(max(errors)):.6f} texel')
    print(f'Nearest texel differs from exact reference: {texel_mismatches}/{len(pixels)}')
    print(f'Plane-only maximum error: {float(max(plane_quantization)):.6f} texel')
    print(f'Plane plus perspective maximum error: {float(max(final_quantization)):.6f} texel')
    run, triangle, x, y = worst[1]
    print(f'Worst sample: run={run} triangle={triangle} x={x} y={y} '
          f'error={float(worst[0]):.6f} texel')
    if not report_only:
        assert rounding_errors == 0, 'clipped UV must use nearest rounding'
        # These unchanged bounds cover setup loss relative to its effective
        # input values. Source-polygon interpolation also includes clipping
        # and screen-coordinate quantization; this is supplementary geometry
        # validation, never a complete framebuffer or hardware acceptance.
        assert max(plane_quantization) <= F(1, 128), 'excess setup UV precision loss'
        assert max(final_quantization) <= F(3, 256), 'excess setup/perspective UV loss'
    print('PASS Quake UV rational reference' if not report_only else 'REPORT Quake UV baseline')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('fixture', type=Path)
    parser.add_argument('log', type=Path)
    parser.add_argument('--report-only', action='store_true')
    parser.add_argument('--input-fractions', action='store_true')
    parser.add_argument('--legacy-log', type=Path)
    args = parser.parse_args()
    check(json.loads(args.fixture.read_text()), args.log.read_text(),
          args.report_only, args.input_fractions,
          args.legacy_log.read_text() if args.legacy_log else None)
