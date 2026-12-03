#!/usr/bin/env python3
"""Offline CLI regression; every compared image is a complete frame."""
import json
from pathlib import Path
import subprocess
import struct
import sys
import tempfile

binary = Path(sys.argv[1]).resolve()

def run(*args, code=0):
    result = subprocess.run([str(binary), *map(str, args)], text=True, capture_output=True)
    assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
    return result.stdout

with tempfile.TemporaryDirectory(prefix="taau-cli-") as temporary:
    root = Path(temporary)
    inputs = root / "inputs"
    run("synthetic", inputs, 3)
    frames = sorted(inputs.glob("*.gtau"))
    assert len(frames) == 3
    for name in ["a", "b"]:
        run("run", "--out-dir", root / name, *frames)
    rows = [json.loads(line) for line in (root / "a/manifest.jsonl").read_text().splitlines()]
    assert [row["frame_id"] for row in rows] == [0, 1, 2]
    assert rows[0]["history_reset"] == "producer-reset"
    assert rows[1]["history_used"] > 0
    for i in range(3):
        name = f"output-{i:06}.xrgb"
        report = json.loads(run("compare", 1280, 720, root / "a" / name, root / "b" / name))
        assert report["pixels"] == 921600 and report["different_pixels"] == 0
        assert (root / "a" / name).stat().st_size == 921600 * 4
    source = root / "a/output-000000.xrgb"
    altered = bytearray(source.read_bytes())
    # The last complete-frame pixel must be checked (not only a crop or prefix).
    altered[-4] ^= 0x7f
    mismatch = root / "mismatch.xrgb"
    mismatch.write_bytes(altered)
    report = json.loads(run("compare", 1280, 720, source, mismatch, code=1))
    assert report["different_pixels"] == 1 and report["different_channels"] == 1
    altered = bytearray(source.read_bytes())
    altered[3::4] = bytes([255]) * 921600
    mismatch.write_bytes(altered)
    assert json.loads(run("compare", 1280, 720, source, mismatch))["different_pixels"] == 0
    mismatch.write_bytes(altered[:-1])
    run("compare", 1280, 720, source, mismatch, code=2)
    run("run", "--out-dir", root / "a", *frames, code=2)  # Never overwrite retained captures/results.
    run("vectors", root / "vectors", 100)
    assert len((root / "vectors.resolve.txt").read_text().splitlines()) == 100
    assert len((root / "vectors.bilinear.txt").read_text().splitlines()) == 100
    assert len((root / "vectors.resolve.txt").read_text().splitlines()[0].split()) == 15
    assert len((root / "vectors.bilinear.txt").read_text().splitlines()[0].split()) == 8
    run("synthetic", root / "invalid", 1, 0, 1, 1, 1, code=2)
    run("run", "--out-dir", root / "bad-weight", "--history-weight", 257, *frames, code=2)
    color = root / "color.xrgb"
    color.write_bytes(struct.pack("<I", 0x00ff0000) * (640 * 360))
    depth = root / "depth.s32"
    depth.write_bytes(struct.pack("<i", 8388608) * (640 * 360))
    packed = root / "packed.gtau"
    pack_args = ["pack", "--color", color]
    # Resolution options are gone, including the previously accepted 5:2 mode.
    for option in ("--width", "--height", "--output-width", "--output-height"):
        run(*pack_args, option, 1600, "--output", root / "unsupported.gtau", code=2)
    run(*pack_args, "--output", packed)
    rejected = bytearray(packed.read_bytes())
    struct.pack_into("<II", rejected, 20, 1600, 900)
    (root / "wrong-geometry.gtau").write_bytes(rejected)
    run("run", "--out-dir", root / "wrong-geometry", "--spatial", root / "wrong-geometry.gtau", code=2)
    run("run", "--out-dir", root / "packed-spatial", "--spatial", packed)
    run("run", "--out-dir", root / "packed-invalid-temporal", packed, code=2)
    temporal = root / "static.gtau"
    run(*pack_args, "--depth", depth, "--static", "--output", temporal,
        "--frame-id", 1, "--previous-frame-id", 0, "--jitter-x", -16384)
    run("run", "--out-dir", root / "packed-temporal", temporal)
    run(*pack_args, "--output", packed, code=2)
    color.write_bytes(color.read_bytes()[:-1])
    run(*pack_args, "--output", root / "short.gtau", code=2)
print("PASS: CLI sequences, deterministic full-frame comparison, malformed lengths, overwrite protection, RTL vectors")
