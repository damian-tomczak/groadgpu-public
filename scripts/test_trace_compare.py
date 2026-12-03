#!/usr/bin/env python3
"""Exercise the host comparison target without a GPU or a Wayland session."""

import json
import os
from pathlib import Path
import shlex
import struct
import subprocess
import sys
import tempfile


def mock_quake():
    # Record real Make recipe arguments/environment without starting the game.
    with open("launch.json", "w") as stream:
        json.dump({"args": sys.argv[2:], "env": {
            k: v for k, v in os.environ.items() if k.startswith("GROAD_")}}, stream)
    trace = os.environ.get("GROAD_TRACE_CAPTURE")
    if trace:
        Path(trace).write_bytes(b"mock captured frame\n")
    if os.environ.get("GROAD_DUMP") == "all":
        dump = Path(os.environ["GROAD_DUMP_DIR"])
        for i in range(int(os.environ["GROAD_DUMP_LIMIT"])):
            (dump / f"mock-{i:06d}.ppm").write_bytes(b"P6\n1 1\n255\n\0\0\0")
    return 0


def test_quake_launch():
    root = Path(__file__).resolve().parents[1]
    targets = ("quake-fpga", "quake-software", "quake-trace-capture",
               "quake-fpga-dump", "quake-software-dump")
    for map_name in (None, "e1m1"):
        expected_map = map_name or "start"
        for target in targets:
            with tempfile.TemporaryDirectory(prefix="groad-quake-launch-") as tmp:
                work = Path(tmp)
                (work / "bin").mkdir()
                for name in ("tyr-glquake", "tyr-glquake-software"):
                    executable = work / "bin" / name
                    executable.write_text("#!/bin/sh\nexec " + shlex.join(
                        [sys.executable, str(Path(__file__).resolve()), "--mock-quake"])
                        + ' "$@"\n')
                    executable.chmod(0o755)
                command = ["make", "--no-print-directory", "-f",
                           str(root / "deploy/Makefile"), target, "QUAKE_CPU_BOOST=0",
                           "GROAD_CPU_BOOST_SCRIPT=" + str(root / "deploy/run_cpu_boost.py"),
                           "QUAKE_BASEDIR=game-data", "QUAKE_WIDTH=1024", "QUAKE_HEIGHT=512",
                           "TRACE_FILE=traces/map-frame.gtrace", "QUAKE_TRACE_FRAME=30",
                           "QUAKE_DUMP_FRAMES=1", "QUAKE_DUMP_SKIP_FRAMES=30"]
                if map_name:
                    command += ["QUAKE_MAP=" + map_name]
                for name in ("drm", "quake", "quake-software", "quake-resolution"):
                    command += ["-o", "require-" + name]
                env = {**os.environ, "MAKEFLAGS": "", "MFLAGS": "",
                       "GROAD_FRAGMENT_PROBE": "1,1", "GROAD_TEXTURE_FORCE_MIP": "3",
                       "GROAD_GEOMETRY_TRACE": "unwanted.ggeo", "GROAD_DESCRIPTOR_TRACE": "unwanted.gdesc",
                       "GROAD_BENCHMARK_FRAMES": "1",
                       "GROAD_TRACE_CAPTURE": "unwanted.gtrace", "GROAD_DUMP_AND_EXIT": "1"}
                result = subprocess.run(command, cwd=work, env=env,
                                        capture_output=True, text=True, timeout=15)
                assert result.returncode == 0, result.stdout + result.stderr
                launch = json.loads((work / "launch.json").read_text())
                expected_args = ["-basedir", str(work / "game-data"),
                                 "-width", "1024", "-height", "512", "-window",
                                 "+m_freelook", "1"]
                if target in ("quake-fpga", "quake-software"):
                    expected_args += ["+viewsize", "100"]
                expected_args += ["+map", expected_map]
                assert launch["args"] == expected_args, launch
                assert launch["env"]["GROAD_WINDOW_WIDTH"] == "1600", launch
                assert launch["env"]["GROAD_WINDOW_HEIGHT"] == "900", launch
                assert launch["env"]["GROAD_REQUIRE_NATIVE_TARGET"] == "1", launch
                for key in ("GROAD_FRAGMENT_PROBE", "GROAD_TEXTURE_FORCE_MIP",
                            "GROAD_GEOMETRY_TRACE", "GROAD_DESCRIPTOR_TRACE", "GROAD_BENCHMARK_FRAMES"):
                    assert key not in launch["env"], launch
                if target == "quake-trace-capture":
                    assert launch["env"]["GROAD_TRACE_CAPTURE"] == "traces/map-frame.gtrace"
                    assert launch["env"]["GROAD_TRACE_FRAME"] == "30"
                    assert launch["env"]["GROAD_TRACE_AND_EXIT"] == "1"
                    assert launch["env"]["GROAD_DUMP"] == "off"
                    assert (work / "traces/map-frame.gtrace").is_file()
                else:
                    assert "GROAD_TRACE_CAPTURE" not in launch["env"], launch
                if target.endswith("-dump"):
                    assert launch["env"]["GROAD_DUMP"] == "all"
                    assert launch["env"]["GROAD_DUMP_SKIP"] == "30"
                    assert launch["env"]["GROAD_DUMP_LIMIT"] == "1"
                if target.endswith("-dump") or target == "quake-trace-capture":
                    assert f"map={expected_map}" in result.stdout, result.stdout
                assert not (work / "unwanted.gtrace").exists()
                print(f"PASS {target} gameplay launch map={expected_map}")


def test_quake_resolution_presets():
    root = Path(__file__).resolve().parents[1]
    makefile = root / "deploy/Makefile"
    with tempfile.TemporaryDirectory(prefix="groad-quake-modes-") as tmp:
        work = Path(tmp)
        (work / "bin").mkdir()
        executable = work / "bin/tyr-glquake"
        executable.write_text("#!/bin/sh\nexec " + shlex.join(
            [sys.executable, str(Path(__file__).resolve()), "--mock-quake"])
            + ' "$@"\n')
        executable.chmod(0o755)
        base = ["make", "--no-print-directory", "-f", str(makefile), "QUAKE_CPU_BOOST=0",
                "GROAD_CPU_BOOST_SCRIPT=" + str(root / "deploy/run_cpu_boost.py")]
        env = {**os.environ, "MAKEFLAGS": "", "MFLAGS": "",
               "GROAD_WINDOW_WIDTH": "1920", "GROAD_WINDOW_HEIGHT": "1080"}
        for resolution in (None, "640x360", "800x450", "960x540",
                           "1280x720", "1600x900"):
            command = base + ["quake-fpga", "-o", "require-drm",
                              "-o", "require-quake"]
            if resolution:
                command += ["QUAKE_RESOLUTION=" + resolution]
            result = subprocess.run(command, cwd=work, env=env,
                                    capture_output=True, text=True, timeout=15)
            assert result.returncode == 0, result.stdout + result.stderr
            launch = json.loads((work / "launch.json").read_text())
            width, height = (resolution or "640x360").split("x")
            args = launch["args"]
            assert args[args.index("-width") + 1] == width, launch
            assert args[args.index("-height") + 1] == height, launch
            assert args[args.index("+viewsize") + 1] == "100", launch
            assert launch["env"]["GROAD_WINDOW_WIDTH"] == "1600", launch
            assert launch["env"]["GROAD_WINDOW_HEIGHT"] == "900", launch
            assert launch["env"]["GROAD_REQUIRE_NATIVE_TARGET"] == "1", launch
        for invalid in ("320x180", "1920x1080", "1600x912", "800", "800x450x2"):
            result = subprocess.run(base + ["require-quake-resolution",
                                    "QUAKE_RESOLUTION=" + invalid],
                                    cwd=work, env=env, capture_output=True,
                                    text=True, timeout=15)
            assert result.returncode != 0, invalid
    print("PASS Quake native presets, default, fixed window, HUD and invalid modes")


def mock_replay():
    args = sys.argv[2:]
    backend = args[args.index("--backend") + 1]
    case = os.environ["COMPARE_TEST_CASE"]
    scale = int(os.environ["COMPARE_TEST_SCALE"])
    scan = os.environ["COMPARE_TEST_TARGET"] == "trace-fragment-scan"
    probe = os.environ.get("GROAD_FRAGMENT_PROBE")
    if backend == "software":
        assert args[args.index("--render-scale") + 1] == str(scale)
    if scan:
        assert "--draw-limit" not in args, args
        for key in ("GROAD_TRACE_CAPTURE", "GROAD_TRACE_FRAME", "GROAD_TRACE_AND_EXIT",
                    "GROAD_TEXTURE_FORCE_MIP", "GROAD_BENCHMARK_FRAMES",
                    "GROAD_DESCRIPTOR_TRACE", "GROAD_REPLAY_RENDER_SCALE"):
            assert key not in os.environ, key
        assert os.environ["GROAD_LOG"] == "info"
        assert os.environ["GROAD_PROFILE"] == "off"
        if probe:
            assert "--no-wait" in args
            assert os.environ["GROAD_DUMP"] == "off"
            assert "GROAD_GEOMETRY_TRACE" not in os.environ
        else:
            assert os.environ["GROAD_DUMP"] == "first"
    if os.environ["COMPARE_TEST_TARGET"] == "quake-fragment-probe":
        assert os.environ["GROAD_FRAGMENT_PROBE"] == "646,348"
        assert args[args.index("--draw-limit") + 1] == "212"
    with open("calls.jsonl", "a") as stream:
        stream.write(json.dumps(args) + "\n")
    if case == backend + "-error":
        return 1
    if scan and probe:
        if case == "probe-error" and backend == "fpga":
            return 1
        if not (case == "probe-missing" and backend == "fpga"):
            x, y = probe.split(",")
            mode = " mode=passive-PXP1" if backend == "fpga" else ""
            print(f"GROAD fragment probe: backend={backend} x={x} y={y} valid=1{mode}")
        return 0
    if os.environ["COMPARE_TEST_TARGET"] == "quake-fragment-probe" and not (
            case == "probe-missing" and backend == "fpga"):
        print(f"GROAD fragment probe: backend={backend} x=646 y=348 valid=1")

    vertex = struct.pack("<hhiiiiIII", 10, 20, 100, 0, 0, 65536,
                         0xFFFFFFFF, 0, 0)
    if case == "geometry-error" and backend == "fpga":
        vertex = struct.pack("<hhiiiiIII", 30, 20, 100, 0, 0, 65536,
                             0xFFFFFFFF, 0, 0)
    payload = vertex * 3 + struct.pack("<IIII", 0x1234, 0xFFFFFFFF, 1, 0)
    digest = 1469598103934665603
    for byte in payload:
        digest = ((digest ^ byte) * 1099511628211) & ((1 << 64) - 1)
    header = struct.pack("<IHH6IQQ4I", 0x4F454747, 3, 64,
                         2 if backend == "fpga" else 1, 0, 112, 8, 8, 1,
                         1, digest, scale, 8 // scale, 8 // scale, 0)
    if case == "metadata-error" and backend == "fpga":
        header = header[:48] + bytes(16)
    Path(os.environ["GROAD_GEOMETRY_TRACE"]).write_bytes(header + payload)
    descriptor_path = os.environ.get("GROAD_DESCRIPTOR_TRACE")
    if descriptor_path:
        assert backend == "fpga"
        capture = bytearray(0x31100)
        struct.pack_into("<IHHIiQQQIIIIQ", capture, 0,
                         0x53454447, 1, 64, 15, 0, 1, 0xc0000000, 0xc0100000,
                         1, 1, 256, 0xf0099, 0)
        desc = struct.pack("<QHHI", 0xc0100000, 64, 64, 0x80010001)
        for offset in (0x1000, 0x11000, 0x21000, 0x31090):
            capture[offset:offset + 16] = desc
        capture[0x3100c] = 2
        if case == "setup-error":
            struct.pack_into("<Ii", capture, 8, 7, -5)
            struct.pack_into("<I", capture, 48, 0)
            capture = capture[:0x31000]
        elif case == "setup-short":
            capture = capture[:-1]
        elif case == "descriptor-mismatch":
            capture[0x31090] ^= 1
        elif case == "descriptor-before":
            capture[0x11000] ^= 1
        elif case == "descriptor-after":
            capture[0x21000] ^= 1
        elif case == "descriptor-cookie":
            struct.pack_into("<Q", capture, 16, 2)
        if case != "descriptor-missing":
            Path(descriptor_path).write_bytes(capture)
    different = case == "frame-error" or (scan and case != "pass")
    pixels = bytes([255 if different and backend == "fpga" else 0]) * 192
    dump = Path(os.environ["GROAD_DUMP_DIR"])
    ppm = b"P6\n8 8\n255\n" + pixels
    if scan and case == "compare-error" and backend == "fpga":
        ppm = b"invalid ppm\n"
    (dump / (backend + "-frame-000000.ppm")).write_bytes(ppm)
    return 0


def test_target(target):
    root = Path(__file__).resolve().parents[1]
    cases = ("pass", "geometry-error", "frame-error", "fpga-error",
             "software-error", "metadata-error") if target in ("trace-compare-dump", "trace-setup-dump") else (
                 "pass", "fpga-error", "software-error", "metadata-error", "probe-missing")
    if target == "trace-setup-dump":
        cases += ("setup-error", "setup-short", "descriptor-mismatch", "descriptor-before",
                  "descriptor-after", "descriptor-cookie", "descriptor-missing")
    scan = target == "trace-fragment-scan"
    if scan:
        cases = ("pass", "frame-error", "geometry-error", "fpga-error", "software-error",
                 "metadata-error", "probe-error", "probe-missing", "selection-empty",
                 "compare-error")
    for scale in (1, 2):
        for case in cases:
            with tempfile.TemporaryDirectory(prefix="groad-compare-") as tmp:
                work = Path(tmp)
                (work / "bin").mkdir()
                for name in ("groad_geometry_compare", "groad_frame_compare"):
                    (work / "bin" / name).symlink_to(root / "host/linux" / name)
                replay = work / "bin/groad_trace_replay"
                replay.write_text("#!/bin/sh\nexec " +
                                  '"' + sys.executable + '" "' +
                                  str(Path(__file__).resolve()) +
                                  '" --mock "$@"\n')
                replay.chmod(0o755)
                if target == "trace-setup-dump":
                    (work / "bin/groad_descriptor_compare.py").symlink_to(
                        root / "host/linux/groad_descriptor_compare.py")
                for forbidden in ("sudo", "dma_from_device"):
                    stub = work / "bin" / forbidden
                    stub.write_text('#!/bin/sh\necho forbidden-diagnostic-command >&2\nexit 1\n')
                    stub.chmod(0o755)
                command = ["make", "--no-print-directory", "-f",
                           str(root / "deploy/Makefile"), target, "QUAKE_CPU_BOOST=0",
                           "GROAD_CPU_BOOST_SCRIPT=" + str(root / "deploy/run_cpu_boost.py"),
                           "FRAGMENT_PROBE=646,348", "FRAGMENT_PROBE_DRAW_LIMIT=212"]
                if scan:
                    (work / "preserved.gtrace").write_bytes(b"immutable regression input\n")
                    command += ["TRACE_FILE=preserved.gtrace", "FRAGMENT_SCAN_COUNT=4",
                                "FRAGMENT_SCAN_THRESHOLD=" + ("255" if case == "selection-empty" else "16")]
                for name in ("drm", "trace-replay", "geometry-compare",
                             "frame-compare", "trace-file"):
                    command += ["-o", "require-" + name]
                env = {**os.environ, "COMPARE_TEST_CASE": case,
                       "COMPARE_TEST_SCALE": str(scale), "MAKEFLAGS": "",
                       "COMPARE_TEST_TARGET": target,
                       "GROAD_DESCRIPTOR_TRACE": "unwanted.gdesc"}
                if scan:
                    env.update({"GROAD_FRAGMENT_PROBE": "unwanted",
                                "GROAD_TEXTURE_FORCE_MIP": "3", "GROAD_REPLAY_RENDER_SCALE": "1",
                                "GROAD_TRACE_CAPTURE": "unwanted.gtrace", "GROAD_TRACE_FRAME": "1",
                                "GROAD_TRACE_AND_EXIT": "1", "GROAD_BENCHMARK_FRAMES": "1",
                                "GROAD_GEOMETRY_TRACE": "unwanted.ggeo"})
                env["PATH"] = str(work / "bin") + os.pathsep + env["PATH"]
                result = subprocess.run(command, cwd=work, env=env,
                                        capture_output=True, text=True, timeout=15)
                if (result.returncode == 0) != (case == "pass"):
                    raise AssertionError(result.stdout + result.stderr)
                calls = [json.loads(line) for line in
                         (work / "calls.jsonl").read_text().splitlines()]
                expected = 1 if case in ("fpga-error", "metadata-error") else 2
                if scan and case in ("frame-error", "geometry-error", "probe-error", "probe-missing"):
                    expected += 8
                assert len(calls) == expected, result.stdout
                assert calls[0][calls[0].index("--backend") + 1] == "fpga"
                if len(calls) == 2:
                    assert calls[0][calls[0].index("--trace") + 1] == \
                        calls[1][calls[1].index("--trace") + 1]
                if scan:
                    for i, call in enumerate(calls):
                        assert call[call.index("--trace") + 1] == "preserved.gtrace"
                        assert call[call.index("--backend") + 1] == ("fpga" if i % 2 == 0 else "software")
                        assert "--draw-limit" not in call
                    assert (work / "preserved.gtrace").read_bytes() == b"immutable regression input\n"
                    assert "pixel_limit=18446744073709551615" not in result.stdout
                    if expected > 2:
                        assert "pixel_limit=0 channel_tolerance=0" in result.stdout
                        assert "compare=1" in result.stdout
                        assert "Selected fragment pixels: 4" in result.stdout
                        assert "PIN1 adds UV, texel, mip/LOD and ROP inputs" in result.stdout
                    assert not (work / "unwanted.gtrace").exists()
                if target == "trace-setup-dump":
                    setup_files = list(work.glob("dumps/*/fpga-setup.bin"))
                    expect_complete = case not in ("fpga-error", "setup-error", "setup-short", "descriptor-missing")
                    assert len(setup_files) == int(expect_complete), result.stdout
                    if setup_files:
                        assert setup_files[0].stat().st_size == 256
                    if case == "setup-error":
                        assert list(work.glob("dumps/*/fpga-descriptors-before.bin"))
                        assert "setup NOT CAPTURED" in result.stdout
                else:
                    assert not list(work.glob("dumps/*/*.gdesc")), result.stdout
                assert "forbidden-diagnostic-command" not in result.stderr + result.stdout
                print(f"PASS {target} target scale={scale} case={case}")


if __name__ == "__main__":
    if sys.argv[1:] and sys.argv[1] == "--mock":
        sys.exit(mock_replay())
    if sys.argv[1:] and sys.argv[1] == "--mock-quake":
        sys.exit(mock_quake())
    test_quake_launch()
    test_quake_resolution_presets()
    test_target("trace-compare-dump")
    test_target("quake-fragment-probe")
    test_target("trace-setup-dump")
    test_target("trace-fragment-scan")
