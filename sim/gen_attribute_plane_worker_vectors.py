#!/usr/bin/env python3
"""Independent scalar oracle for exact attribute-plane worker regression.

The RTL interface permits signed32 deltas/attributes and a signed64
denominator. Preserve the current modulo-width behavior, the effective
unsigned33 denominator and the existing saturation diagnostics, including
out-of-geometry-domain vectors that check the shortcut's guard.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import random

MASK64 = (1 << 64) - 1
MIN32 = -(1 << 31)
MAX32 = (1 << 31) - 1


def signed(value: int, bits: int) -> int:
    value &= (1 << bits) - 1
    return value - (1 << bits) if value & (1 << (bits - 1)) else value


def clamp32(value: int) -> tuple[int, bool]:
    return min(MAX32, max(MIN32, value)), not MIN32 <= value <= MAX32


def plane_oracle(inputs: tuple[int, ...]) -> tuple[int, ...]:
    (enable, fractional, x0, y0, dx10, dy10, dx20, dy20,
     denominator, attr0, attr1, attr2) = inputs
    if not enable:
        return 0, 0, 0, 0, 0, 0
    delta10, delta20 = attr1 - attr0, attr2 - attr0
    saturated = not MIN32 <= delta10 <= MAX32 or not MIN32 <= delta20 <= MAX32
    da10, da20 = signed(delta10, 32), signed(delta20, 32)
    if denominator == 0:
        return int(saturated), 0, 0, 0, 0, 0
    numerators = (signed(da10 * dy20 - da20 * dy10, 64),
                  signed(dx10 * da20 - dx20 * da10, 64))
    effective_denominator = abs(denominator) & ((1 << 33) - 1)
    gradients = []
    saved_iterations = 0
    shift = 4 + (8 if fractional else 0)
    for numerator in numerators:
        magnitude = abs(numerator)
        shifted = magnitude << shift
        rounded = shifted + effective_denominator // 2
        if shifted > MASK64 or rounded > MASK64:
            rounded = MASK64
            saturated = True
        # Restoring division by effective zero sets every quotient bit. That
        # legacy out-of-domain behavior is deliberately preserved by the guard.
        quotient = (rounded // effective_denominator
                    if effective_denominator else MASK64)
        negative = (numerator < 0) != (denominator < 0)
        gradient, overflow = clamp32(-quotient if negative else quotient)
        gradients.append(gradient)
        saturated |= overflow
        if numerator == 0 and effective_denominator:
            saved_iterations += 64
    dx, dy = gradients
    attr0_scaled = attr0 << shift
    intercept = signed(attr0_scaled - dx * x0, 64)
    intercept = signed(intercept - dy * y0, 64)
    # Round ties away from zero without prematurely wrapping the 65-bit sum.
    rounded_c = (intercept + (7 if intercept < 0 else 8)) >> 4
    gradient_sum = dx + dy
    center_bias = (gradient_sum + (0 if gradient_sum < 0 else 1)) >> 1
    c, c_overflow = clamp32(signed(rounded_c + center_bias, 64))
    saturated |= c_overflow
    return int(saturated), dx, dy, c, 128, 128 - saved_iterations


def vectors() -> list[tuple[str, tuple[int, ...]]]:
    cases: list[tuple[str, tuple[int, ...]]] = []
    geometry = (-7, 13, 16, 0, 0, 16)
    attributes = (0, 1, -1, 255, -255, MAX32, MIN32)
    denominators = (1, 2, 3, (1 << 32) - 1, (1 << 33) - 1,
                    1 << 33, (1 << 33) + 1, 1 << 62,
                    -(1 << 63), (1 << 63) - 1, 0)
    for fractional in (0, 1):
        for ai, attribute in enumerate(attributes):
            for di, denominator in enumerate(denominators):
                for negative in (0, 1):
                    den = signed(-denominator if negative else denominator, 64)
                    cases.append((f"constant-f{fractional}-a{ai}-d{di}-s{negative}",
                                  (1, fractional, *geometry, den,
                                   attribute, attribute, attribute)))
        cases.extend([
            (f"only-dx-zero-f{fractional}", (1, fractional, *geometry, 256, 10, 10, 20)),
            (f"only-dy-zero-f{fractional}", (1, fractional, *geometry, 256, 10, 20, 10)),
            (f"nonconstant-cancellation-f{fractional}",
             (1, fractional, -7, 13, 1, 1, 3, 2, -1, 10, 15, 20)),
            (f"zero-with-delta-overflow-f{fractional}",
             (1, fractional, -7, 13, 16, 0, 0, 0, 256, MAX32, MIN32, MAX32)),
            (f"nonzero-extreme-saturation-f{fractional}",
             (1, fractional, *geometry, 1, 0, MAX32, MIN32)),
            (f"disabled-f{fractional}", (0, fractional, *geometry, 1, 0, MAX32, MIN32)),
        ])
    rng = random.Random(0x59E01A20)
    for index in range(96):
        coords = tuple(signed(rng.getrandbits(32), 32) for _ in range(6))
        a0 = signed(rng.getrandbits(32), 32)
        attrs = ((a0, a0, a0) if index % 3 == 0 else
                 (a0, signed(rng.getrandbits(32), 32), signed(rng.getrandbits(32), 32)))
        den = denominators[index % len(denominators)]
        den = signed(-den if index & 2 else den, 64)
        cases.append((f"random-{index}", (1, index & 1, *coords, den, *attrs)))
    return cases


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    cases = vectors()
    widths = (1, 1, 32, 32, 32, 32, 32, 32, 64, 32, 32, 32, 1, 32, 32, 32, 8, 8)
    lines = []
    labels = []
    for label, inputs in cases:
        expected = plane_oracle(inputs)
        labels.append({"name": label, "inputs": inputs, "expected": expected})
        values = (*inputs, *expected)
        lines.append(" ".join(f"{value & ((1 << width) - 1):0{(width + 3) // 4}x}"
                              for value, width in zip(values, widths, strict=True)))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(str(len(lines)) + "\n" + "\n".join(lines) + "\n")
    args.output.with_suffix(".json").write_text(json.dumps({
        "cases": len(cases), "fraction_bits": 8, "screen_fraction_bits": 4,
        "oracle": "independent scalar integer operations, preserving existing widths and flags",
        "vectors": labels,
    }, indent=2) + "\n")
    print(f"Generated {len(cases)} independent worker vectors: {args.output}")


if __name__ == "__main__":
    main()
