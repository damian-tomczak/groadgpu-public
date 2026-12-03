#!/usr/bin/env python3
"""Independent rational vectors for the signed quotient and its Q8 residual."""
import json
from pathlib import Path
import random


def nearest(numerator, denominator):
    magnitude = (2 * abs(numerator) + denominator) // (2 * denominator)
    return -magnitude if numerator < 0 else magnitude


def generate():
    operands = []
    for denominator in (1, 2, 3, 127, 128, 129, 255, 256, 257, 32767,
                        32768, 32769, 65535, 65536, 65537, 131072,
                        73398272, 0x7fffffff):
        for numerator in (0, 1, -1, 2, -2, 127, -127, 31872, -31872,
                          65536, -65536, 0x7fffffff, -0x80000000):
            operands.append((numerator, denominator))
    random_source = random.Random(0xd317a)
    for _ in range(4096):
        operands.append((random_source.randrange(-(1 << 31), 1 << 31),
                         random_source.randrange(1, 1 << 31)))

    words = []
    deltas = set()
    saturated_count = 0

    def append(numerator, denominator, reciprocal, exponent, quotient,
               delta, usable, saturated, error):
        word = ((numerator & 0xffffffff) | (denominator << 32) |
                (reciprocal << 64) | (exponent << 97) |
                ((quotient & 0xffffffff) << 102) | ((delta & 511) << 134) |
                (int(usable) << 143) | (int(saturated) << 144) |
                (int(error) << 145))
        words.append(f"{word:040x}")

    for numerator, denominator in operands:
        exponent = denominator.bit_length() - 1
        reciprocal = nearest(1 << (32 + exponent), denominator)
        raw = nearest(numerator << 16, denominator)
        quotient = max(-(1 << 31), min((1 << 31) - 1, raw))
        saturated = quotient != raw
        delta = 0 if saturated else nearest(numerator << 24, denominator) - (quotient << 8)
        assert -128 <= delta <= 128
        deltas.add(delta)
        saturated_count += saturated
        append(numerator, denominator, reciprocal, exponent, quotient,
               delta, not saturated, saturated, False)

    # An intentionally broken reciprocal exceeds the existing +/-1 repair
    # bound. Both configurations must preserve the legacy error/saturation,
    # and the extended lane must not publish a usable fractional correction.
    append(65536, 65536, 0, 16, 0x7fffffff, 0, False, True, True)
    # Denominator zero is rejected by the transform upstream. This direct
    # lane test only requires the extension to refuse invalid remainder data;
    # it deliberately preserves the legacy lane's existing zero-input result.
    append(0, 0, 0, 0, 0, 0, False, False, False)
    assert min(deltas) == -128 and max(deltas) == 128
    Path("quotient_precision_cases.mem").write_text("\n".join(words) + "\n")
    Path("quotient_precision_cases.vh").write_text(f"localparam integer CASE_COUNT = {len(words)};\n")
    Path("quotient_precision_reference.json").write_text(json.dumps({
        "cases": len(words), "seed": "0xd317a", "saturated": saturated_count,
        "delta_min": min(deltas), "delta_max": max(deltas),
        "reference": "Exact rational nearest rounding, ties away from zero",
    }, indent=2) + "\n")


if __name__ == "__main__":
    generate()
