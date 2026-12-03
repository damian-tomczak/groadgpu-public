#!/usr/bin/env python3
"""Independent rational oracle for early perspective quantization.

The enabled producers must retain round(exact quotient * 256), represented
as their legacy integer plus a signed residual. Compact uses signed9 because
its legacy integer is already the exact rounded quotient; clipped viewport
uses signed17 and a range guard to preserve its correlated-reciprocal integer.
This checker never uses the DUT reciprocal approximation or its correction logic.
The saved Quake draw is geometry/state only, extracted from the identified
full-frame trace; it does not replace the required full-frame hardware replay.
"""
import argparse
import json
import random
from fractions import Fraction as F
from pathlib import Path

MIN32, MAX32 = -(1 << 31), (1 << 31) - 1
FIXTURE = Path(__file__).with_name("fixtures") / "quake_draw972.json"


def nearest(value):
    value = F(value)
    sign = -1 if value < 0 else 1
    value = abs(value)
    return sign * ((2 * value.numerator + value.denominator) //
                   (2 * value.denominator))


def clamp(value):
    return min(MAX32, max(MIN32, value))


def clip(matrix, vertex):
    position = [*vertex[:3], 65536]
    return [clamp(nearest(F(sum(matrix[4*r+k] * position[k]
                               for k in range(4)), 65536)))
            for r in range(4)]


def make_cases():
    fixture = json.loads(FIXTURE.read_text())
    cases = []

    def add(name, vertex, matrix, viewport=(0, 0, 1600, 900)):
        cases.append(dict(name=name, vertex=vertex[:5], matrix=matrix[:],
                          viewport=list(viewport), clip=clip(matrix, vertex)))

    def direct(name, w, u, v, xyz=(0, 0, 0)):
        matrix = [0] * 16
        for r, value in enumerate([*xyz, w]):
            matrix[r * 4 + 3] = value
        add(name, [0, 0, 0, u, v], matrix)

    # A constant plane proves vertex quantization loss without gradient loss.
    direct("constant-plane-witness", 1024 * 65536, 327, 983)
    for index, vertex in enumerate(fixture["vertices"]):
        add(f"draw972-v{index}", vertex, fixture["matrix_q16"], fixture["viewport"])
        for delta in (-65536, -1, 1, 65536):
            moved = vertex[:]
            moved[1] += delta
            add(f"draw972-v{index}-w{delta:+d}", moved,
                fixture["matrix_q16"], fixture["viewport"])
        mirrored = vertex[:]
        mirrored[3:5] = [-vertex[3], -vertex[4]]
        add(f"draw972-v{index}-negative-uv", mirrored,
            fixture["matrix_q16"], fixture["viewport"])

    for w in (1, 2, 3, 65535, 65536, 65537, 131071, 131072, 131073,
              131328, 196608, 1048575, 1048576, 67108864, 73400320,
              MAX32 - 1, MAX32, 0, -1, MIN32):
        for u, v in ((0, 0), (1, -1), (255, -255), (32767, -32769),
                     (MAX32, MIN32)):
            direct(f"limits-w{w}-u{u}", w, u, v)

    # Inputs to the clipped-vertex viewport path at each clipping plane.
    # These are independently interpolated homogeneous vertices, including
    # attributes, then rounded to the existing Q16/Q17.15 clipping contract.
    # Sending the same exact clip tuple through compact identity translation
    # also checks the two producers agree where clipped/unclipped paths meet.
    for axis in range(3):
        for side in (-1, 1):
            a = [0, 0, 0, 32 * 65536, -70123, 30001]
            b = [0, 0, 0, 1024 * 65536, 90017, -70003]
            a[axis] = side * 48 * 65536
            b[axis] = side * 700 * 65536
            da, db = a[3] - side * a[axis], b[3] - side * b[axis]
            t = F(da, da - db)
            cut = [nearest(x + t * (y - x)) for x, y in zip(a, b)]
            direct(f"clip-plane-{axis}-{side}", cut[3], cut[4], cut[5], cut[:3])

    # Deterministic diverse denominators exercise exponent/limb boundaries and
    # context FIFO reuse without making a software renderer the reference.
    rng = random.Random(0xC8190972)
    for index in range(80):
        w = rng.randint(1, MAX32)
        u, v = (rng.randint(MIN32, MAX32) for _ in range(2))
        direct(f"random-{index}", w, u, v,
               tuple(rng.randint(-w, w) for _ in range(3)))
    return cases


def generate(directory):
    cases = make_cases()
    words = [len(cases)]
    for case in cases:
        words.extend([*case["vertex"], *case["matrix"], *case["viewport"],
                      0, 65536, *case["clip"], 0])
    assert len(words) == 1 + 32 * len(cases)
    (directory / "varying_precision_cases.mem").write_text(
        "\n".join(f"{word & 0xffffffff:08x}" for word in words) + "\n")
    (directory / "varying_precision_cases.json").write_text(json.dumps(cases, indent=2) + "\n")
    print(f"Generated {len(cases)} vertex cases, trace c819e4c3 draw 972")


def exact_attributes(case):
    w = case["clip"][3]
    if w <= 0:
        return None
    u, v = case["vertex"][3:5]
    return [F(1 << 32, w), F(u * 65536, w), F(v * 65536, w)]


def check(log_path):
    cases = make_cases()
    seen = {}
    fractions = set()
    marked, invalid = 0, 0
    range_rejected, extended_viewport = 0, 0
    for line in log_path.read_text().splitlines():
        fields = line.split()
        if not fields or fields[0] not in ("COMPACT", "VIEWPORT"):
            continue
        producer = fields[0]
        enabled, epoch, index, error, marker, iw, uw, vw, fiw, fuw, fvw = map(int, fields[1:])
        key = (producer, enabled, epoch, index)
        assert key not in seen, ("duplicate/stale output", key)
        seen[key] = (iw, uw, vw, fiw, fuw, fvw, marker)
        case = cases[index]
        exact = exact_attributes(case)
        # Compact passes nonpositive-W vertices to clipping with outcode=63;
        # the standalone clipped viewport API instead reports invalid W.
        assert error == (exact is None and producer == "VIEWPORT"), (
            key, case["name"], "error", error)
        if exact is None:
            assert marker == 0, (key, "nonpositive W exposed fractions")
            invalid += 1
            continue
        rounded = list(map(nearest, exact))
        legacy_rounded = rounded[:]
        if producer == "VIEWPORT":
            legacy_rounded[1:] = [nearest(F(a * clamp(rounded[0]), 65536))
                                  for a in case["vertex"][3:5]]
        expected = list(map(clamp, legacy_rounded))
        assert [iw, uw, vw] == expected, (key, case["name"],
                                         [iw, uw, vw], expected)
        expected_fraction = [nearest(q * 256) - base * 256
                             for q, base in zip(exact, expected)]
        limits = (-65536, 65535) if producer == "VIEWPORT" else (-128, 128)
        expected_marker = int(bool(enabled) and
                              all(MIN32 <= q <= MAX32 for q in rounded + legacy_rounded) and
                              all(limits[0] <= f <= limits[1] for f in expected_fraction))
        if enabled and producer == "VIEWPORT" and all(
                MIN32 <= q <= MAX32 for q in rounded + legacy_rounded):
            range_rejected += any(not -65536 <= f <= 65535 for f in expected_fraction)
        assert marker == expected_marker, (key, case["name"], "valid", marker, expected_marker)
        if marker:
            assert [fiw, fuw, fvw] == expected_fraction, (key, case["name"],
                                                        [fiw, fuw, fvw], expected_fraction)
            fractions.update(expected_fraction)
            if producer == "VIEWPORT":
                extended_viewport += any(abs(f) > 128 for f in expected_fraction)
            # Bound actual quotient error against rational input, not RTL base.
            assert all(abs(F(base * 256 + frac, 256) - q) <= F(1, 512)
                       for base, frac, q in zip(expected, expected_fraction, exact))
            marked += 1
        else:
            invalid += 1

    wanted = {(producer, enabled, epoch, index)
              for producer in ("COMPACT", "VIEWPORT") for enabled in (0, 1)
              for epoch in (0, 1) for index in range(len(cases))}
    assert seen.keys() == wanted, ("missing/unexpected results", wanted - seen.keys(), seen.keys() - wanted)
    for index, case in enumerate(cases):
        for epoch in (0, 1):
            if case["clip"][3] > 0:
                a = seen["COMPACT", 1, epoch, index]
                b = seen["VIEWPORT", 1, epoch, index]
                if a[-1] and b[-1]:
                    assert [a[i] * 256 + a[i+3] for i in range(3)] == [
                        b[i] * 256 + b[i+3] for i in range(3)], (
                        "compact/clipped viewport reconstruction disagreement", case["name"])
                for producer in ("COMPACT", "VIEWPORT"):
                    assert seen[producer, 0, epoch, index][:3] == seen[producer, 1, epoch, index][:3], (
                        "enabled fraction changed legacy fallback", producer, case["name"])
        for producer in ("COMPACT", "VIEWPORT"):
            for enabled in (0, 1):
                if case["clip"][3] > 0:
                    assert seen[producer, enabled, 0, index] == seen[producer, enabled, 1, index], (
                        "reset/backpressure changed result", producer, enabled, case["name"])
    assert {-128, 0, 128}.issubset(fractions), ("missing half-residual coverage", fractions)
    assert range_rejected and extended_viewport, "signed17 acceptance and rejection need coverage"
    witness = seen["COMPACT", 1, 0, 0]
    iw, uw, vw, fiw, fuw, fvw, valid = witness
    assert valid and uw == 0 and fuw != 0
    old_error = abs(F(2 * uw, iw) - F(327, 32768)) * 128
    new_error = abs(F(2 * (uw * 256 + fuw), iw * 256 + fiw) - F(327, 32768)) * 128
    assert old_error > 1 and new_error < F(1, 128), (old_error, new_error)
    print(f"Early-quantization witness: old {float(old_error):.6f} texel; extended {float(new_error):.6f} texel")
    print(f"PASS independent quotient/residual oracle: {len(seen)} results, {marked} valid, {invalid} invalid/default")
    print(f"Viewport signed17 guard: {extended_viewport} accepted wide corrections, {range_rejected} rejected out-of-range corrections")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--generate", type=Path)
    group.add_argument("--check", type=Path)
    options = parser.parse_args()
    if options.generate:
        generate(options.generate)
    else:
        check(options.check)
