#!/usr/bin/env python3
"""Check production varying setup fed by the actual producer simulation.

All coefficient and perspective expectations use Python rational arithmetic.
Input fractions are read from the real compact/viewport results, not rebuilt
by a copy of their RTL. The original trace fixture remains unchanged.
"""
import argparse
import json
from fractions import Fraction as F
from pathlib import Path

from check_vertex_varying_precision import MIN32, MAX32, make_cases, nearest


def generate(producer_log, directory):
    producers, screens = {}, {}
    for line in producer_log.read_text().splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] in ("COMPACT", "VIEWPORT"):
            enabled, epoch, index, error, valid, *attrs = map(int, fields[1:])
            if enabled == 1 and epoch == 0:
                producers[fields[0], index] = (valid, attrs)
        elif fields[0] == "SCREEN":
            enabled, epoch, index, x, y = map(int, fields[1:])
            if enabled == 1 and epoch == 0:
                screens[index] = [x, y]
    ids = {case["name"]: i for i, case in enumerate(make_cases())}
    cases = []

    def source(name, producer, vertices, marker=None, positions=None):
        records = [producers[producer, i] for i in vertices]
        assert all(record[0] for record in records)
        cases.append(dict(name=name, xy=positions or [screens[i] for i in vertices],
                          attrs=[records[i][1][a] for a in (1, 2, 0) for i in range(3)],
                          fractions=[records[i][1][a] for a in (4, 5, 3) for i in range(3)],
                          valid=1 if marker is None else marker, texture=1))

    source("compact-constant-witness", "COMPACT", [0, 0, 0],
           positions=[[0, 0], [160, 0], [0, 160]])
    source("viewport-constant-witness", "VIEWPORT", [0, 0, 0],
           positions=[[0, 0], [160, 0], [0, 160]])
    triangle = [ids[f"draw972-v{i}"] for i in (0, 3, 4)]
    source("draw972-triangle2", "COMPACT", triangle)
    source("draw972-triangle2-reversed", "COMPACT", triangle[::-1])
    source("draw972-triangle2-clipped-producer", "VIEWPORT", triangle)
    source("draw972-triangle2-invalid-fractions", "VIEWPORT", triangle, marker=0)
    source("draw972-triangle3", "COMPACT", [ids[f"draw972-v{i}"] for i in (0, 4, 5)])

    def synthetic(name, attrs, fractions, valid=1, texture=1):
        cases.append(dict(name=name, xy=[[0, 0], [16, 0], [0, 16]],
                          attrs=attrs, fractions=fractions, valid=valid, texture=texture))

    synthetic("range-corner-fallback", [0, 20, 1, 0, -1, -1, 1024, 1024, 1024],
              [128, -128, 127, -128, 128, -1, 0, 0, 0])
    synthetic("negative-constant-fallback", [-32768]*3 + [0]*3 + [1]*3,
              [-128]*3 + [0]*6)
    synthetic("signed17-positive-and-negative", [100]*3 + [-100]*3 + [100]*3,
              [65000]*3 + [-65000]*3 + [0]*3)
    synthetic("invalid-signed17-is-ignored", [100]*3 + [-100]*3 + [100]*3,
              [65000]*3 + [-65000]*3 + [0]*3, valid=0)
    synthetic("untextured-ignores-fractions", [100]*3 + [-100]*3 + [100]*3,
              [65000]*3 + [-65000]*3 + [0]*3, texture=0)
    words = [len(cases)]
    for case in cases:
        row = [v for xy in case["xy"] for v in xy] + case["attrs"] + case["fractions"]
        row += [case["valid"], case["texture"]]
        words.extend(row + [0] * (32-len(row)))
    (directory / "varying_fraction_setup.mem").write_text(
        "\n".join(f"{word & 0xffffffff:08x}" for word in words) + "\n")
    (directory / "varying_fraction_setup.json").write_text(json.dumps(cases, indent=2) + "\n")
    print(f"Generated {len(cases)} real-producer/fallback setup cases")


def plane_values(case, boosted, input_enabled):
    if not case["texture"]:
        return [0] * 9
    (x0, y0), (x1, y1), (x2, y2) = case["xy"]
    area = (x1-x0)*(y2-y0) - (x2-x0)*(y1-y0)
    assert area
    fraction_bits = 16 if boosted else 8
    attrs = [F(a) + (F(f, 256) if boosted and input_enabled and case["valid"] else 0)
             for a, f in zip(case["attrs"], case["fractions"])]
    values = []
    for a0, a1, a2 in zip(attrs[::3], attrs[1::3], attrs[2::3]):
        dx = nearest(((a1-a0)*(y2-y0) - (a2-a0)*(y1-y0)) * (1 << (fraction_bits+4)) / area)
        dy = nearest(((x1-x0)*(a2-a0) - (x2-x0)*(a1-a0)) * (1 << (fraction_bits+4)) / area)
        c = nearest((a0*(1 << (fraction_bits+4)) - dx*x0 - dy*y0) / 16)
        c += nearest(F(dx+dy, 2))
        values.extend((dx, dy, c))
    return values


def fits(values):
    return all(MIN32 <= v <= MAX32 for v in values) and all(
        MIN32 <= c+dx*x+dy*y <= MAX32
        for dx, dy, c in zip(values[::3], values[1::3], values[2::3])
        for x in (0, 2048) for y in (0, 1024))


def check(log_path, directory):
    cases = json.loads((directory / "varying_fraction_setup.json").read_text())
    seen, boosts, pixels = {}, {}, []
    for line in log_path.read_text().splitlines():
        fields = line.split()
        if fields and fields[0] == "SETUP":
            enabled, epoch, index, boost, saturated, *values = map(int, fields[1:])
            key = enabled, epoch, index
            assert key not in seen
            seen[key] = values
            boosts[key] = boost
            case = cases[index]
            candidate = plane_values(case, True, enabled)
            eligible = case["texture"] and all(-32768 <= a <= 32767 for a in case["attrs"])
            expected_boost = int(eligible and fits(candidate))
            expected = candidate if expected_boost else plane_values(case, False, enabled)
            assert saturated == 0, (key, case["name"], "discarded saturation leaked")
            assert boost == expected_boost, (key, case["name"], boost, expected_boost)
            assert values == expected, (key, case["name"], values, expected)
        elif fields and fields[0] == "SETUP_PIXEL":
            pixels.append(list(map(int, fields[1:])))
    wanted = {(enabled, epoch, i) for enabled in (0, 1) for epoch in (0, 1) for i in range(len(cases))}
    assert seen.keys() == wanted, ("setup result coverage", wanted - seen.keys())
    assert len(pixels) == 2 * 2 * 7 * 3
    for enabled, epoch, index, x, y, actual_u, actual_v in pixels:
        values = seen[enabled, epoch, index]
        attrs = [c+dx*x+dy*y for dx, dy, c in zip(values[::3], values[1::3], values[2::3])]
        assert attrs[2] > 0
        expected = [nearest(F(a * 65536, attrs[2])) for a in attrs[:2]]
        assert abs(actual_u-expected[0]) <= 1 and abs(actual_v-expected[1]) <= 1, (
            enabled, epoch, index, "perspective", actual_u, actual_v, expected)
        if index == 0 and enabled:
            assert abs(F(actual_u, 32768) - F(327, 32768)) * 128 < F(1, 128), (
                "new producer fraction was discarded before perspective", actual_u)
    for enabled in (0, 1):
        for index in range(len(cases)):
            assert seen[enabled, 0, index] == seen[enabled, 1, index]
    assert seen[0, 0, 0] != seen[1, 0, 0], "constant witness must reject discarded fractions"
    for index in (7, 8, 10, 11):
        # A rejected corrected candidate can fall back to Q8 while the old
        # zero-fraction candidate still fits Q16. Compare their represented
        # planes, not unequal coefficient encodings of the same values.
        assert [F(v, 256 if boosts[0, 0, index] else 1) for v in seen[0, 0, index]] == [
            F(v, 256 if boosts[1, 0, index] else 1) for v in seen[1, 0, index]], (
            "fallback/invalid/untextured must preserve previous result", cases[index]["name"])
    print(f"PASS rational producer-to-setup planes: {len(seen)} results, {len(pixels)} perspective samples")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--generate", type=Path, help="producer simulation log")
    group.add_argument("--check", type=Path, help="setup simulation log")
    args = parser.parse_args()
    if args.generate:
        generate(args.generate, args.directory)
    else:
        check(args.check, args.directory)
