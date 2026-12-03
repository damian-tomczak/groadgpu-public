#!/usr/bin/env python3
"""Test prefix orchestration with mocked replay and real image/geometry comparators."""

import json
import csv
import os
from pathlib import Path
import shlex
import struct
import subprocess
import sys
import tempfile


def mock_replay():
    args = sys.argv[2:]
    prefix = int(args[args.index("--draw-limit") + 1]) if "--draw-limit" in args else 6
    for name in ("GROAD_TRACE_CAPTURE", "GROAD_TRACE_FRAME", "GROAD_TRACE_AND_EXIT",
                 "GROAD_TEXTURE_FORCE_MIP", "GROAD_REPLAY_RENDER_SCALE",
                 "GROAD_DESCRIPTOR_TRACE", "GROAD_DUMP_LIMIT", "GROAD_DUMP_SKIP",
                 "GROAD_BENCHMARK_FRAMES", "GROAD_BENCHMARK_SKIP_FRAMES"):
        assert name not in os.environ, name
    if "--info-only" in args:
        print("GROAD UMD trace: size=8x8 draws=6 hash=0x123456")
        print(f"GROAD replay prefix: draws={prefix}/6 vertices={prefix * 3} triangles={prefix}")
        print(f"GROAD replay last draw: index={prefix - 1} pipeline=0x00000230")
        return 0
    backend = args[args.index("--backend") + 1]
    case = os.environ["PREFIX_TEST_CASE"]
    scale = int(os.environ["PREFIX_TEST_SCALE"])
    probe = os.environ.get("GROAD_FRAGMENT_PROBE")
    assert prefix > 0, "Real UMD/KMD reject an empty EXEC"
    assert "--no-wait" in args
    assert os.environ["GROAD_PROFILE"] == "off"
    assert os.environ["GROAD_LOG"] == "info"
    assert os.environ["GROAD_DUMP"] == "first"
    assert os.environ["GROAD_DUMP_AND_EXIT"] == "1"
    if backend == "software":
        assert args[args.index("--render-scale") + 1] == str(scale)
    with open("calls.jsonl", "a") as stream:
        stream.write(json.dumps({"backend": backend, "prefix": prefix,
                                 "probe": probe, "args": args}) + "\n")
    if case == backend + "-error" and prefix == 1:
        return 3
    if case == "probe-error" and probe and backend == "software":
        return 1

    vertex = struct.pack("<hhiiiiIII", 10, 20, 100, 0, 0, 65536, 0xFFFFFFFF, 0, 0)
    payload = (vertex * 3 + struct.pack("<IIII", 0x230, 0xFFFFFFFF, 1, 0)) * prefix
    digest = 1469598103934665603
    for byte in payload:
        digest = ((digest ^ byte) * 1099511628211) & ((1 << 64) - 1)
    actual_scale = 3 - scale if case == "scale-changed" and prefix == 1 else scale
    header = struct.pack("<IHH6IQQ4I", 0x4F454747, 3, 64,
                         2 if backend == "fpga" else 1, 0, 112, 8, 8, prefix,
                         1, digest, actual_scale, 8 // actual_scale, 8 // actual_scale, 0)
    if case == "metadata-error" and prefix == 1 and backend == "fpga":
        header = header[:48] + bytes(16)
    geometry = header + payload
    if case == "geometry-corrupt" and prefix == 1 and backend == "software":
        geometry = geometry[:-1]
    Path(os.environ["GROAD_GEOMETRY_TRACE"]).write_bytes(geometry)

    divergent = prefix in (2, 4, 5, 6)
    if case == "pass":
        divergent = False
    elif case == "hidden":
        divergent = prefix == 2
    elif case == "draw-zero":
        divergent = prefix >= 1
    pixel = 17 if divergent and backend == "fpga" else 0
    if case == "passivity" and probe:
        pixel += 1
    directory = Path(os.environ["GROAD_DUMP_DIR"])
    if case == "repeat-changed" and directory.name.startswith("result-"):
        pixel += 1
    pixels = bytearray([pixel]) * 192
    if case in ("watch-late", "watch-hidden", "watch-never", "watch-tolerance",
                "watch-passivity"):
        pixels = bytearray([prefix * 3]) * 192
        divergent = prefix >= 4
        if case == "watch-hidden":
            divergent = prefix == 2
        elif case == "watch-never":
            divergent = False
        if backend == "fpga":
            # Unrelated UI error precedes the watched pixel's first difference.
            if case != "watch-hidden" or prefix < 6:
                pixels[0:3] = b"\xff\xff\xff"
            if divergent:
                offset = (2 * 8 + 4) * 3
                pixels[offset:offset + 3] = bytes([prefix * 3 + 17]) * 3
        if case == "watch-passivity" and probe:
            pixels[3:6] = b"\xfe\xfe\xfe"
    ppm = b"P6\n8 8\n255\n" + pixels
    if case == "frame-corrupt" and prefix == 1 and backend == "fpga":
        ppm = b"invalid ppm\n"
    (directory / (backend + "-frame-000000.ppm")).write_bytes(ppm)
    if probe:
        x, y = probe.split(",")
        if not (case == "probe-missing" and backend == "software"):
            print(f"GROAD fragment probe: backend={backend} x={x} y={y} valid=1")
        if backend == "fpga":
            available = int(case != "pin1-missing")
            fault = int(case == "pin1-fault")
            valid = int(case != "pin1-unwritten")
            associated = valid if case != "pin1-unassociated" else 0
            print(f"GROAD pixel inputs: format=PIN1 available={available} "
                  f"valid={valid} fault={fault} associated={associated}")
    return 0


def run_case(root, case, scale, target="trace-first-draw"):
    watched = target == "trace-pixel-history"
    sequential = target != "trace-draw-bisect"
    with tempfile.TemporaryDirectory(prefix="groad-prefix-") as tmp:
        work = Path(tmp)
        (work / "bin").mkdir()
        for name in ("groad_frame_compare", "groad_geometry_compare"):
            (work / "bin" / name).symlink_to(root / "host/linux" / name)
        (work / "bin/groad_trace_bisect").symlink_to(root / "host/linux/groad_trace_bisect.sh")
        replay = work / "bin/groad_trace_replay"
        replay.write_text("#!/bin/sh\nexec " + shlex.join(
            [sys.executable, str(Path(__file__).resolve()), "--mock"]) + ' "$@"\n')
        replay.chmod(0o755)
        trace = work / "preserved.gtrace"
        trace.write_bytes(b"immutable regression input\n")
        env = {**os.environ, "MAKEFLAGS": "", "MFLAGS": "",
               "PREFIX_TEST_CASE": case, "PREFIX_TEST_SCALE": str(scale),
               "GROAD_TRACE_CAPTURE": "unwanted.gtrace", "GROAD_TRACE_FRAME": "1",
               "GROAD_TRACE_AND_EXIT": "1", "GROAD_TEXTURE_FORCE_MIP": "3",
               "GROAD_REPLAY_RENDER_SCALE": "1", "GROAD_FRAGMENT_PROBE": "bad",
               "GROAD_BENCHMARK_FRAMES": "1", "GROAD_BENCHMARK_SKIP_FRAMES": "5",
               "GROAD_DUMP_LIMIT": "1", "GROAD_DUMP_SKIP": "20",
               "GROAD_DESCRIPTOR_TRACE": "unwanted.gdesc"}
        command = ["make", "--no-print-directory", "-f", str(root / "deploy/Makefile"),
                   target, "TRACE_FILE=preserved.gtrace", "TRACE_FIRST_DRAW_PROBES=1",
                   "-o", "require-drm"]
        if watched:
            command += ["TRACE_PIXEL=" + ("8,2" if case == "watch-oob" else "4,2")]
        if case == "watch-tolerance":
            command += ["TRACE_BISECT_CHANNEL_TOLERANCE=255"]
        result = subprocess.run(command, cwd=work, env=env, text=True,
                                capture_output=True, timeout=60)
        message = result.stdout + result.stderr
        files = list(work.glob("dumps/*/result.txt"))
        assert len(files) == 1, message
        evidence = files[0].parent
        fields = dict(line.split("=", 1) for line in files[0].read_text().splitlines())
        if case in ("pass", "watch-never"):
            assert (result.returncode == 0) == (case == "pass"), message
            assert fields["status"] == ("watched-pixel-prefixes-match" if watched else
                                         "all-prefixes-match" if sequential else
                                         "full-frame-match"), message
            if case == "watch-never":
                assert fields["any_frame_mismatch"] == "1", message
        elif case in ("nonmonotonic", "hidden", "draw-zero", "pin1-unwritten",
                      "watch-late", "watch-hidden", "watch-tolerance"):
            assert fields["status"] == "divergent", message
            prefix = (1 if case == "draw-zero" else
                      4 if case in ("watch-late", "watch-tolerance") else
                      2 if sequential else 4)
            assert fields["first_divergent_prefix"] == str(prefix), message
            assert fields["candidate_draw_index"] == str(prefix - 1), message
            assert fields["render_scale"] == str(scale), message
            assert fields["last_matching_prefix"] == (
                "unavailable" if case == "draw-zero" else str(prefix - 1)), message
            assert fields["empty_prefix"] == "unsupported-by-current-exec", message
            if sequential:
                assert result.returncode != 0, message
                assert len(list(evidence.glob("pixel-*/*probe-passivity.log"))) == (
                    2 if case == "draw-zero" else 4), message
            assert (evidence / "candidate-draw.log").is_file()
            if case == "watch-late":
                assert fields["matching_endpoint_frame_compare_rc"] == "1", message
            if case == "watch-tolerance":
                assert fields["candidate_frame_compare_rc"] == "0", message
        else:
            assert result.returncode != 0 and fields["status"] == "incomplete", message
        assert trace.read_bytes() == b"immutable regression input\n"
        assert not (work / "unwanted.gtrace").exists()
        assert (evidence / "trace.sha256").is_file()
        calls = [json.loads(line) for line in (work / "calls.jsonl").read_text().splitlines()]
        assert calls[0]["backend"] == "fpga" and calls[0]["prefix"] == 6
        if watched and fields["status"] != "incomplete":
            assert fields["criterion"] == "watched-pixel", message
            assert fields["watch_pixel"] == "4,2", message
            assert fields["watch_channel_tolerance"] == "0", message
            with (evidence / "pixel-history.tsv").open() as stream:
                rows = list(csv.DictReader(stream, delimiter="\t"))
            assert len(rows) == len(calls) // 2, message
            for row in rows:
                assert (row["x"], row["y"]) == ("4", "2"), message
                assert row["render_scale"] == str(scale), message
                assert (evidence / row["directory"] / "frame-compare.log").is_file()
            if case == "watch-hidden":
                assert rows[0]["different"] == "0" and rows[0]["frame_rc"] == "0", message
            probes = [call for call in calls if call["probe"]]
            assert all(call["probe"] == "4,2" for call in probes), message
        if case in ("nonmonotonic", "hidden", "draw-zero", "pass", "watch-late",
                    "watch-hidden", "watch-never", "watch-tolerance"):
            plain = [call for call in calls if not call["probe"] and call["backend"] == "fpga"]
            if sequential:
                end = (7 if case in ("pass", "watch-never") else
                       2 if case == "draw-zero" else
                       5 if case in ("watch-late", "watch-tolerance") else 3)
                expected = [6] + list(range(1, end))
                assert [call["prefix"] for call in plain[:len(expected)]] == expected, message
            assert len(calls) % 2 == 0
            for fpga, software in zip(calls[::2], calls[1::2]):
                assert (fpga["backend"], software["backend"]) == ("fpga", "software")
                assert fpga["prefix"] == software["prefix"]
        # Existing output must never be reused, even on an interrupted run.
        saved = files[0].read_bytes()
        repeated = subprocess.run(["bash", str(root / "host/linux/groad_trace_bisect.sh"),
                                   "--trace", str(trace), "--output", str(evidence)],
                                  cwd=work, env=env, capture_output=True, timeout=10)
        assert repeated.returncode != 0 and files[0].read_bytes() == saved
        print(f"PASS {target} scale={scale} case={case}")


def test_pixel_report(root):
    comparator = str(root / "host/linux/groad_frame_compare")
    with tempfile.TemporaryDirectory(prefix="groad-watch-report-") as tmp:
        work = Path(tmp)
        header = b"P6\n8 8\n255\n"
        sw = work / "sw.ppm"
        fpga = work / "fpga.ppm"
        sw.write_bytes(header + bytes(192))
        altered = bytearray(192)
        altered[0] = 50
        altered[-3:] = b"\x01\x02\x03"
        fpga.write_bytes(header + altered)
        for i, (point, extra, expected_rc, expected_delta) in enumerate((
                ("4,2", [], 1, 0),
                ("7,7", [], 1, 3),
                ("7,7", ["--channel-tolerance", "255"], 0, 3),
                ("7,7", ["--pixel-limit", "64"], 0, 3))):
            output = work / f"observation-{i}.tsv"
            command = [comparator, "--watch-pixel", point, "--watch-output", str(output),
                       *extra, str(sw), str(fpga)]
            result = subprocess.run(command, text=True, capture_output=True, timeout=10)
            assert result.returncode == expected_rc, result.stderr
            with output.open() as stream:
                row, = csv.DictReader(stream, delimiter="\t")
            assert row["max_delta"] == str(expected_delta), row
            assert row["different"] == str(int(expected_delta != 0)), row
            assert "Frame delta: size=8x8" in result.stdout
            saved = output.read_bytes()
            assert subprocess.run(command, capture_output=True).returncode == 2
            assert output.read_bytes() == saved
        for point in ("", "-1,0", "0,-1", "+1,0", "1,", "1,1junk", "1,2,3",
                      "8,0", "0,8", "4294967296,0", "18446744073709551616,0"):
            result = subprocess.run([comparator, "--watch-pixel", point,
                                     str(sw), str(fpga)], capture_output=True, timeout=10)
            assert result.returncode == 2, point
        # No sidecar may silently overwrite image input or exist without a coordinate.
        saved = fpga.read_bytes()
        for options in (["--watch-output", str(fpga)],
                        ["--watch-pixel", "1,1", "--watch-output", str(fpga)]):
            assert subprocess.run([comparator, *options, str(sw), str(fpga)],
                                  capture_output=True).returncode == 2
            assert fpga.read_bytes() == saved
        print("PASS watched pixel report: bounds, exact RGB, unchanged frame result, no overwrite")


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--mock":
        sys.exit(mock_replay())
    root = Path(__file__).resolve().parents[1]
    test_pixel_report(root)
    for scale in (1, 2):
        for case in ("pass", "nonmonotonic", "hidden", "draw-zero",
                     "fpga-error", "software-error", "metadata-error", "scale-changed",
                     "geometry-corrupt", "frame-corrupt", "probe-error", "probe-missing",
                     "pin1-missing", "pin1-fault", "pin1-unassociated", "pin1-unwritten",
                     "passivity", "repeat-changed"):
            run_case(root, case, scale)
        for case in ("pass", "nonmonotonic"):
            run_case(root, case, scale, "trace-draw-bisect")
        for case in ("pass", "watch-late", "watch-hidden", "watch-never", "draw-zero",
                     "watch-oob", "watch-tolerance", "fpga-error", "software-error",
                     "metadata-error", "scale-changed", "probe-missing", "pin1-missing",
                     "pin1-unassociated", "watch-passivity", "repeat-changed"):
            run_case(root, case, scale, "trace-pixel-history")
