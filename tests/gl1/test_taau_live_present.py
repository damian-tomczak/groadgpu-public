#!/usr/bin/env python3
"""Compile the actual live GL1/presentation glue against pure ownership peers."""
import argparse
import json
import os
from pathlib import Path
import shlex
import subprocess
import struct
import sys
import tempfile


def check_launch_geometry(root):
    # Inspect the actual generated launch command, without connecting to either
    # FPGA. Generic Quake and obsolete Tang settings cannot change this target.
    overrides = ["QUAKE_RESOLUTION=1600x900", "QUAKE_WIDTH=1600", "QUAKE_HEIGHT=900",
                 "QUAKE_WINDOW_WIDTH=1920", "QUAKE_WINDOW_HEIGHT=1080",
                 "TANG_OUTPUT_WIDTH=1920", "TANG_OUTPUT_HEIGHT=1080"]
    for target in ("quake-fpga-upscaler", "quake-fpga-upscaler-fast",
                   "quake-fpga-upscaler-read-stream"):
        command = subprocess.run(["make", "--just-print", "-f", str(root / "deploy/Makefile"),
                                  target, *overrides], cwd=root, text=True,
                                 capture_output=True, check=True).stdout
        assert "GROAD_WINDOW_WIDTH=1280 GROAD_WINDOW_HEIGHT=720" in command
        assert "-width 640 -height 360 -window" in command
        assert 'GROAD_WINDOW_WIDTH="1920"' not in command
        assert 'GROAD_WINDOW_HEIGHT="1080"' not in command
        assert "GROAD_TANG_OUTPUT_WIDTH=" not in command
        assert "GROAD_TANG_OUTPUT_HEIGHT=" not in command


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--dmabuf", action="store_true",
                        help="Exercise the direct DMA-BUF presenter and buffer ownership peers")
    parser.add_argument("--read-stream", action="store_true",
                        help="Exercise v6 DMA-BUF with the explicit synchronous control setting")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    check_launch_geometry(root)
    output = args.output or Path(tempfile.mkdtemp(prefix="groad-live-present-test-"))
    output.mkdir(parents=True, exist_ok=True)
    binary = output / "taau_live_present"
    compile_command = [*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-O2", "-g",
                    "-Wall", "-Wextra", "-Wpedantic", "-Werror", "-ffast-math",
                    "-ffunction-sections", "-fdata-sections", "-Wl,--gc-sections",
                    "-DGROAD_TANG_LIVE", "-I" + str(root / "host/linux"),
                    "-I" + str(root / "tyrquake/common"),
                    "-I" + str(root / "upscaler/client"),
                    "-I" + str(root / "upscaler/include"),
                    "-pthread",
                    str(root / "tests/gl1/taau_live_present.c"),
                    str(root / "tyrquake/common/groad_gl1_compat.c"),
                    str(root / "tyrquake/common/groad_gl1_lighting_math.c"),
                    str(root / "tyrquake/common/groad_gl1_lighting_dispatch.c"),
                    str(root / "tyrquake/common/groad_tang_present.c"),
                    str(root / "tyrquake/common/groad_tang_capture.c"),
                    "-lm", "-o", str(binary)]
    if args.dmabuf or args.read_stream:
        compile_command.insert(1, "-DGROAD_TANG_DMABUF")
    if args.read_stream:
        compile_command.insert(1, "-DGROAD_TANG_READ_STREAM")
    subprocess.run(compile_command, check=True)
    captures = output / "captures"
    captures.mkdir()
    environment = os.environ.copy()
    environment.pop("GROAD_TANG_PROFILE", None)
    environment.pop("GROAD_TANG_HW_PROFILE", None)
    environment["GROAD_TANG_ASYNC"] = "0"
    baseline = subprocess.run([str(binary.resolve()), str(captures.resolve())], check=True,
                              env=environment, text=True, capture_output=True)
    (output / "baseline.stdout").write_text(baseline.stdout)
    (output / "baseline.stderr").write_text(baseline.stderr)
    assert "TAAU_PROFILE " not in baseline.stderr
    capture = captures / "capture"
    assert sorted(p.name for p in capture.iterdir()) == [
        "capture.json", "complete.json", "frame-000000-input.xrgb",
        "frame-000000-output.xrgb", "frame-000000.json",
        "frame-000001-input.xrgb", "frame-000001-output.xrgb", "frame-000001.json"]
    expected_input = [0x123456 + i for i in range(640 * 360)]
    expected_input[-1] = 0xFEF001
    expected_output = [expected_input[i % (640 * 360)] ^ 0x876543 ^ i
                       for i in range(1280 * 720)]
    for index, frame_id in enumerate((2, 3)):
        metadata = json.loads((capture / f"frame-{index:06d}.json").read_text())
        assert metadata["complete"] is True and metadata["frame_id"] == frame_id
        assert metadata["groad_source_frame_index"] == frame_id - 1
        assert metadata["flags"] == 1 and metadata["temporal"] is False
        assert metadata["depth_valid"] is False and metadata["motion_valid"] is False
        assert metadata["presentation_verified"] is False
        assert metadata["input"]["width"] == 640 and metadata["input"]["height"] == 360
        assert metadata["output"]["width"] == 1280 and metadata["output"]["height"] == 720
        assert (capture / metadata["input"]["file"]).read_bytes() == struct.pack("<230400I", *expected_input)
        assert (capture / metadata["output"]["file"]).read_bytes() == struct.pack("<921600I", *expected_output)
    failure = captures / "failure"
    assert sorted(p.name for p in failure.iterdir()) == [
        "capture.json", "failure.json", "frame-000000-input.xrgb"]
    assert json.loads((failure / "failure.json").read_text())["partial_input"] is True
    # Exercise the real presenter with timing enabled and with a failed clock.
    # Both must retain every byte, call order, cancellation and original errno.
    for clock_failure in (False, True):
        name = "profile-clock-failure" if clock_failure else "profile"
        selected_binary = binary
        if clock_failure:
            selected_binary = output / "taau_live_present_clock_failure"
            subprocess.run(compile_command[:-2] + ["-DGROAD_TEST_PROFILE_CLOCK_FAILURE",
                           "-o", str(selected_binary)], check=True)
        selected_captures = output / (name + "-captures")
        selected_captures.mkdir()
        enabled = dict(environment, GROAD_TANG_PROFILE="1")
        attempt = subprocess.run([str(selected_binary.resolve()), str(selected_captures.resolve())],
                                 check=True, env=enabled, text=True, capture_output=True)
        (output / (name + ".stdout")).write_text(attempt.stdout)
        (output / (name + ".stderr")).write_text(attempt.stderr)
        assert attempt.stdout == baseline.stdout
        planes = {str(p.relative_to(captures)): p.read_bytes() for p in captures.rglob("*.xrgb")}
        assert planes == {str(p.relative_to(selected_captures)): p.read_bytes()
                          for p in selected_captures.rglob("*.xrgb")}
        rows = [json.loads(line[len("TAAU_PROFILE "):]) for line in attempt.stderr.splitlines()
                if line.startswith("TAAU_PROFILE ")]
        assert rows and any(row["result"] == "success" for row in rows)
        assert any(row["result"] == "error" and row["errno"] == 110 for row in rows)
        for row in rows:
            assert row["schema"] == "groad-taau-present-profile-v1"
            assert row["timing_valid"] is (not clock_failure)
            assert all(type(n) is int and n >= 0 for n in row["phases_ns"].values())
            if row["timing_valid"]:
                assert sum(row["phases_ns"].values()) == row["total_ns"]
            assert row["errno"] == 0 if row["result"] == "success" else row["errno"] > 0
    print("PASS live Tang capture: complete byte-identical input/output, bounded skip/count, exclusive output and failed-Tang partial input retained.")
    print("PASS optional presentation profiling: disabled silence, full-frame/order/errno equivalence, phase accounting and clock failure.")
    subprocess.run([sys.executable, "-B", str(root / "tests/gl1/test_taau_async_present.py"),
                    "--output", str(output / "async")], check=True)


if __name__ == "__main__":
    main()
