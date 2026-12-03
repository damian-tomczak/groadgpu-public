#!/usr/bin/env python3
"""Check precision candidates against exact rational planes and signed range."""
import sys
from fractions import Fraction as F
from pathlib import Path


def nearest(value):
    sign = -1 if value < 0 else 1
    value = abs(value)
    return sign * ((2*value.numerator + value.denominator) // (2*value.denominator))


def planes(case, fraction):
    enabled, x0, y0, x1, y1, x2, y2, *attributes = case
    if not enabled:
        return [0]*9
    result = []
    area = (x1-x0)*(y2-y0) - (x2-x0)*(y1-y0)
    for attr0, attr1, attr2 in zip(attributes[::3], attributes[1::3], attributes[2::3]):
        dx = nearest(F(((attr1-attr0)*(y2-y0) - (attr2-attr0)*(y1-y0)) *
                       (1 << (fraction+4)), area))
        dy = nearest(F(((x1-x0)*(attr2-attr0) - (x2-x0)*(attr1-attr0)) *
                       (1 << (fraction+4)), area))
        c = nearest(F(attr0*(1 << (fraction+4)) - dx*x0 - dy*y0, 16))
        c += nearest(F(dx+dy, 2))
        result.extend((dx, dy, c))
    return result


def fits(coeff):
    return all(-(1 << 31) <= c+dx*x+dy*y < (1 << 31)
               for dx, dy, c in zip(coeff[::3], coeff[1::3], coeff[2::3])
               for x in (0, 2048) for y in (0, 1024))


def main():
    cases, results, fractions, colors, color_results = {}, {}, {}, {}, {}
    for line in Path(sys.argv[1]).read_text().splitlines():
        fields = line.split()
        if fields and fields[0] == 'CASE':
            cases[int(fields[1])] = list(map(int, fields[2:]))
        elif fields and fields[0] == 'FRACTIONS':
            fractions[int(fields[1])] = list(map(int, fields[2:]))
        elif fields and fields[0] == 'RESULT':
            results[int(fields[1])] = list(map(int, fields[2:]))
        elif fields and fields[0] == 'COLORCASE':
            colors[int(fields[1])] = list(map(int, fields[2:]))
        elif fields and fields[0] == 'COLORRESULT':
            color_results[int(fields[1])] = list(map(int, fields[2:]))
    assert (set(cases) == set(results) == set(fractions) == set(colors) ==
            set(color_results) == set(range(24)))
    for index, case in cases.items():
        boost, saturation, cycles, *actual = results[index]
        fraction_valid, *delta = fractions[index]
        candidate_case = case[:7] + [F(a*256 + (d if fraction_valid else 0), 256)
                                      for a, d in zip(case[7:], delta)]
        candidate = planes(candidate_case, 16)
        eligible = bool(case[0]) and all(-32768 <= a <= 32767 for a in case[7:])
        expected_boost = eligible and fits(candidate)
        expected = candidate if expected_boost else planes(case, 8)
        # All baseline cases intentionally fit. Saturation of a discarded
        # candidate must never leak as a rendering error on the accepted retry.
        assert all(-(1 << 31) <= a < (1 << 31) for a in expected), (index, expected)
        assert boost == expected_boost, (index, 'boost', boost, expected_boost)
        assert saturation == 0, (index, 'unexpected saturation event')
        assert actual == expected, (index, actual, expected)
        if boost:
            assert fits(actual)
        # Color planes have independent mathematical inputs: byte-valued ARGB,
        # no perspective correction. Check the entire transported plane and
        # the single half-unit bias required before the raster's final shift.
        color_case = [1] + case[1:7] + [
            (argb >> shift) & 255 for shift in (24, 16, 8, 0)
            for argb in colors[index]]
        color_candidate = planes(color_case, 8)
        expected_fractional = all(
            -(1 << 15) <= dx < (1 << 15) and
            -(1 << 15) <= dy < (1 << 15) and
            -(1 << 29) <= c < (1 << 29)
            for dx, dy, c in zip(color_candidate[::3],
                                 color_candidate[1::3],
                                 color_candidate[2::3]))
        expected_color = color_candidate if expected_fractional else planes(color_case, 0)
        if expected_fractional:
            expected_color = [value + (128 if field % 3 == 2 else 0)
                              for field, value in enumerate(expected_color)]
        actual_fractional, *actual_color = color_results[index]
        assert actual_fractional == expected_fractional, (index, 'color flag')
        assert actual_color == expected_color, (index, 'color plane',
                                                actual_color, expected_color)
        print(f'case {index}: UV Q{16 if boost else 8}, '
              f'color Q{8 if actual_fractional else 0}, {cycles} setup cycles')
    assert results[0] == results[11], 'reset must restore identical behavior'
    assert results[0] == results[13], 'invalid fractions must all be ignored'
    # A color retry must neither degrade accepted UV precision nor resurrect
    # a rejected UV candidate. Compare coefficients without timing assumptions.
    for index, baseline in ((20, 0), (21, 0), (22, 2), (23, 0)):
        assert results[index][:2] == results[baseline][:2], (index, 'UV flags')
        assert results[index][3:] == results[baseline][3:], (index, 'UV retry leak')
    assert [color_results[i][0] for i in range(20, 24)] == [1, 0, 0, 1]
    assert color_results[20] == color_results[23], 'color state leaked after retries'
    assert color_results[21] == color_results[22], 'UV retry changed color plane'
    print('PASS independent color/UV retries, mode transitions and rational RGBA planes')
    print('PASS rational precision, signed range, fallback, and reset checks')


if __name__ == '__main__':
    main()
