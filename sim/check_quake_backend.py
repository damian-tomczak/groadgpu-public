#!/usr/bin/env python3
"""Check the captured pixel across the pair and full backend boundaries."""
import sys


def fields(line):
    return dict(word.split("=", 1) for word in line.split()[1:])


def check(pair_log, backend_log):
    expected = None
    for line in pair_log.splitlines():
        if line.startswith("PAIR_PIXEL 0 1 "):
            expected = int(line.split()[3], 16)
    assert expected is not None, "missing isolated lightmap result"
    lightmap_writes = []
    result = None
    for line in backend_log.splitlines():
        if line.startswith("BACKEND_WRITE "):
            event = fields(line)
            if event["tri"] == "112":
                lightmap_writes.append(int(event["color"], 16))
        elif line.startswith("BACKEND_RESULT "):
            result = fields(line)
    assert result is not None, "backend did not finish"
    if int(result["triangles"]) < 113:
        print("SKIP selected lightmap comparison: prefix ends before triangle 112")
        return
    assert lightmap_writes == [expected], (
        "missing or incorrect lightmap bank write", lightmap_writes, hex(expected))
    assert int(result["pixel"], 16) == expected, (
        "backend pixel differs from isolated pair", result["pixel"], hex(expected))
    print(f"PASS captured backend pixel (249,178): lightmap 112 written, ARGB {expected:08x}")
    print("Scope: selected pixel, not full software-image equivalence")


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as f:
        pair = f.read()
    with open(sys.argv[2], encoding="utf-8") as f:
        backend = f.read()
    check(pair, backend)
