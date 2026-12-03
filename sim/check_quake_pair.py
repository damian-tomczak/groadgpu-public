#!/usr/bin/env python3
"""Check TMU data against original pixels and fragment writes against equations.

The fixture is extracted by the production trace parser. This oracle does not
decode tiled memory, consume DUT texture addresses or call RTL sampling code.
"""
import collections
import contextlib
import io
import json
import sys


def channels(color):
    return [(color >> b) & 255 for b in (0, 8, 16, 24)]


def pack(values):
    return sum(v << (i * 8) for i, v in enumerate(values))


def lerp(a, b, fraction):
    return pack([(x * (256 - fraction) + y * fraction + 128) // 256
                 for x, y in zip(channels(a), channels(b))])


def sample(texture, u, v):
    assert len(texture["levels"]) == 1 and texture["min"] == texture["mag"]
    assert texture["wrap_s"] == texture["wrap_t"] == 10497  # REPEAT
    w, h = texture["width"], texture["height"]
    pixels = texture["levels"][0]
    su, sv = (u % 32768) * w, (v % 32768) * h
    x, y = su // 32768, sv // 32768
    if texture["min"] == 9728:
        return pixels[y * w + x]
    assert texture["min"] == 9729
    # Current Fury RTL convention: linear taps start at floor(u*width),
    # not the software GL half-texel offset. Report that distinction, do not
    # silently treat this stage check as GL sampling equivalence.
    fx, fy = (su % 32768) // 128, (sv % 32768) // 128
    top = lerp(pixels[y*w+x], pixels[y*w+(x+1) % w], fx)
    bottom = lerp(pixels[((y+1) % h)*w+x], pixels[((y+1) % h)*w+(x+1) % w], fx)
    return lerp(top, bottom, fy)


def blend(src, dst, state):
    assert state in (0x550233, 0x552239)
    if not state & 8:
        return src
    assert (state >> 12) & 7 == 2  # ZERO, ONE_MINUS_SRC_COLOR
    return pack([(d * (255-s) + 127) // 255 for s, d in
                 zip(channels(src)[:3], channels(dst)[:3])] + [255])


def coord(bank, address):
    return 240 + (address % 8)*2 + bank % 2, 176 + (address // 8)*2 + bank // 2


def covered(vertices, x, y):
    p = x * 16 + 8, y * 16 + 8
    edges = [(b[0]-a[0])*(p[1]-a[1]) - (b[1]-a[1])*(p[0]-a[0])
             for a, b in zip(vertices, vertices[1:] + vertices[:1])]
    assert all(edges), "fixture has an edge tie; implement top-left rule first"
    return all(e > 0 for e in edges)


def check(reference, log):
    pending = collections.deque()
    requests, responses, fragments, writes = ({} for _ in range(4))
    colors, expected_output = {}, {}
    pixel_results = {}
    planes, max_uv_error = {}, [0, 0]
    for line in log.splitlines():
        words = line.split()
        if not words or not words[0].startswith("PAIR_"):
            continue
        kind = words[0]
        run, draw = map(int, words[1:3])
        triangle = reference["triangles"][draw]
        texture = reference["textures"][(triangle["flags"] >> 4) & 4095]
        if kind == "PAIR_SETUP":
            values = list(map(int, words[3:-1])) + [int(words[-1], 16)]
            if values[-1] & 0x80000000:
                values[-1] -= 1 << 32
            planes[run, draw] = values
        elif kind == "PAIR_REQUEST":
            addr, mask = int(words[3]), int(words[4], 16)
            uv = list(map(int, words[5:]))
            expected = []
            for bank in range(4):
                key = run, draw, bank, addr
                x, y = coord(bank, addr)
                assert bool(mask & (1 << bank)) == covered(triangle["vertices"], x, y), (
                    "coverage/early-Z mismatch", key, mask)
                expected.append(sample(texture, *uv[bank*2:bank*2+2]) if mask & (1 << bank) else 0)
                if mask & (1 << bank):
                    assert key not in requests, ("duplicate request", key)
                    requests[key] = expected[-1]
                    _, _, _, udx, udy, uc, vdx, vdy, vc, idx, idy, ic = planes[run, draw]
                    den = ic + idx*x + idy*y
                    for axis, (dx, dy, c) in enumerate(((udx, udy, uc), (vdx, vdy, vc))):
                        exact = (c + dx*x + dy*y) * 65536 / den
                        max_uv_error[axis] = max(max_uv_error[axis], abs(exact-uv[bank*2+axis]))
            pending.append((run, draw, addr, mask, expected))
        elif kind == "PAIR_RESPONSE":
            r, d, addr, mask, expected = pending.popleft()
            assert (run, draw) == (r, d), "response associated with another draw"
            actual = [int(w, 16) for w in words[3:]]
            assert actual == expected, ("TMU texel", run, draw, addr,
                                       [hex(c) for c in actual], [hex(c) for c in expected])
            for bank in range(4):
                if mask & (1 << bank):
                    responses[run, draw, bank, addr] = actual[bank]
        elif kind == "PAIR_FRAGMENT":
            bank, addr = map(int, words[3:5])
            primary, dst, texel = (int(w, 16) for w in words[5:])
            key = run, draw, bank, addr
            assert key in responses and key not in fragments, ("fragment association", key)
            assert primary == 0xffffffff and texel == responses[key], ("fragment texel/primary", key)
            assert dst == colors.get((run, bank, addr), reference["clear"]), ("stale destination", key)
            expected_output[key] = blend(texel, dst, triangle["state"])
            fragments[key] = texel
        elif kind == "PAIR_WRITE":
            bank, addr = map(int, words[3:5])
            color, depth = (int(w, 16) for w in words[5:])
            key = run, draw, bank, addr
            assert key not in writes and color == expected_output.get(key), ("ROP/write", key, hex(color))
            colors[run, bank, addr] = color
            writes[key] = color
        elif kind == "PAIR_PIXEL":
            pixel_results[run, draw] = tuple(int(w, 16) for w in words[3:])
    assert not pending and requests.keys() == responses.keys() == fragments.keys() == writes.keys()
    for run in range(2):
        for draw in range(2):
            for addr in range(64):
                for bank in range(4):
                    assert ((run, draw, bank, addr) in writes) == covered(
                        reference["triangles"][draw]["vertices"], *coord(bank, addr))
        assert pixel_results[run, 0][1] == pixel_results[run, 1][1], "lightmap changed Z"
        assert pixel_results[run, 0][0] != pixel_results[run, 1][0], "lightmap missing"
    assert pixel_results[0, 0] == pixel_results[1, 0] and pixel_results[0, 1] == pixel_results[1, 1]
    assert max(max_uv_error) <= 1.0, ("perspective divide differs from setup plane ratio", max_uv_error)
    print(f"PASS independent Quake pair: {len(writes)} pixel paths, texture lookup, association, destination, blend and write")
    print("UV diagnostic maximum Q17.15 error against setup plane ratio:", max_uv_error)
    for draw in range(2):
        print(f"Pair pixel (249,178) triangle={reference['triangles'][draw]['id']}: "
              f"color=0x{pixel_results[0, draw][0]:08x} depth={pixel_results[0, draw][1]}")
    print("Scope: current Fury tap convention; GL software uses half-texel-centred linear taps.")


def negative_controls(reference, log):
    # Mutate observations, not RTL, to verify the oracle cannot pass by
    # accepting the last write or by comparing a texel with itself.
    cases = (("TMU texel", "PAIR_RESPONSE", 3),
             ("stale destination", "PAIR_FRAGMENT", 6),
             ("ROP/write", "PAIR_WRITE", 5))
    for expected, prefix, field in cases:
        lines = log.splitlines()
        index = next(i for i, line in enumerate(lines) if line.startswith(prefix + " "))
        words = lines[index].split()
        words[field] = f"{int(words[field], 16) ^ 1:08x}"
        lines[index] = " ".join(words)
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                check(reference, "\n".join(lines))
        except AssertionError as error:
            assert expected in str(error), ("unrelated negative-control failure", expected, error)
        else:
            raise AssertionError(("negative control went undetected", expected))
    lines = log.splitlines()
    index = next(i for i, line in enumerate(lines) if line.startswith("PAIR_WRITE "))
    del lines[index]
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            check(reference, "\n".join(lines))
    except AssertionError:
        pass
    else:
        raise AssertionError("missing write went undetected")
    print("PASS pair oracle negative controls: texel, destination, color and lost write")


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as f:
        reference = json.load(f)
    with open(sys.argv[2], encoding="utf-8") as f:
        log = f.read()
    check(reference, log)
    negative_controls(reference, log)
