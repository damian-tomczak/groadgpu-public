#!/usr/bin/env python3
"""Render the GL1 lighting cases with simulated KU5P vertex colors."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from gl1_conformance import RGB_TOLERANCE, isolated_environment

ROOT = Path(__file__).resolve().parents[1]
BINS = ROOT / "host/linux/build/gl1"


def draw(binary, case, output, **env):
    output.mkdir()
    backend = "mesa" if binary.name == "groad_gl1_tests_mesa" else "software"
    run = subprocess.run([binary, "--case", case, "--output", output],
                         env={**isolated_environment(backend), **env}, text=True, capture_output=True,
                         timeout=30)
    (output / "draw.log").write_text(run.stdout + run.stderr)
    return run.returncode


def simulate(output):
    vivado = shutil.which(os.environ.get("VIVADO") or "vivado")
    if not vivado:
        raise FileNotFoundError("Set VIVADO or put vivado on PATH.")
    bindir = Path(vivado).resolve().parent
    env = os.environ.copy()
    compat = bindir.parent / "lib/lnx64.o/Ubuntu/24"
    if compat.is_dir():
        env["LD_LIBRARY_PATH"] = str(compat) + os.pathsep + env.get("LD_LIBRARY_PATH", "")
    unit_tests = ("tb_mygpu_vertex_lighting_alu", "tb_mygpu_vertex_lighting_limits",
                  "tb_mygpu_vertex_lighting_mmio")
    frame_test = "tb_mygpu_vertex_lighting_frames"
    multiplier = ROOT / "rtl/mygpu_dsp_mul_pipeline.v"
    with (output / "simulation.log").open("w") as log:
        def run(*cmd):
            subprocess.run(cmd, cwd=output, env=env, stdout=log,
                           stderr=subprocess.STDOUT, check=True, timeout=600)

        run(bindir / "xvlog", multiplier, ROOT / "rtl/mygpu_vertex_lighting_alu.v",
            ROOT / "rtl/mygpu_vertex_lighting.v", ROOT / "rtl/mygpu_vertex_lighting_mmio.v")
        run(bindir / "xvlog", "--sv",
            *(ROOT / "sim" / (top + ".sv") for top in (*unit_tests, frame_test)))
        for top in unit_tests:
            run(bindir / "xelab", top, "-mt", "2", "-s", top, "-R")
        # Exercise the actual registered DSP48E2 primitive in the frame test.
        run(bindir / "xvlog", "-d", "SYNTHESIS", multiplier,
            bindir.parent / "data/verilog/src/glbl.v")
        run(bindir / "xelab", frame_test, "glbl", "-L", "unisims_ver",
            "-mt", "2", "-s", "gl1_frames", "-R")
    transcript = (output / "simulation.log").read_text()
    for marker in ("PASS lighting ALU", "lighting sequencer range/handshake cases",
                   "PASS lighting MMIO:", "PASS GL1 lighting packets:"):
        if marker not in transcript:
            raise RuntimeError(f"Missing simulation result: {marker}")


def main():
    storage = ROOT / "build/diagnostics"
    storage.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="gl1-ku5p-lighting-", dir=storage))
    print("Output:", output, flush=True)
    binary = BINS / "lighting_rtl_frames"
    mesa = BINS / "groad_gl1_tests_mesa"
    listing = subprocess.check_output([binary, "--list"], text=True).splitlines()
    # The two query-only cases exercise no rendering. The unlit draw is
    # included to verify it opens no lighting transaction.
    cases = [s for s in listing if s.startswith("lighting.") and
             s not in ("lighting.state-queries", "lighting.errors")]
    cases.append("render.solid-quad")
    counts = {}
    with (output / "packets.hex").open("wb") as combined:
        for case in cases:
            work = output / case
            work.mkdir()
            packets = work / "record.hex"
            rc = draw(binary, case, work / "record", GL1_RTL_PACKETS=str(packets))
            # The capture pass deliberately returns black before RTL is run.
            if rc not in (0, 1):
                raise RuntimeError(f"Could not capture {case}")
            blob = packets.read_bytes() if packets.exists() else b""
            counts[case] = len(blob.splitlines())
            if bool(blob) != case.startswith("lighting."):
                raise RuntimeError(f"Unexpected lighting traffic in {case}")
            combined.write(blob)
    simulate(output)
    colors = (output / "colors.hex").read_text().splitlines()
    if len(colors) != sum(counts.values()):
        raise RuntimeError("Incomplete lighting responses")
    offset = 0
    results = {}
    for case, count in counts.items():
        work = output / case
        replies = work / "replies.hex"
        replies.write_text("\n".join(colors[offset:offset + count]) + "\n")
        offset += count
        replay = work / "replay.hex"
        if draw(binary, case, work / "rtl", GL1_RTL_PACKETS=str(replay),
                GL1_RTL_COLORS=str(replies)) or draw(mesa, case, work / "mesa"):
            raise RuntimeError(f"Full-frame assertion failed for {case}")
        if count and replay.read_bytes() != (work / "record.hex").read_bytes():
            raise RuntimeError(f"GL1 inputs changed between passes for {case}")
        if not count and replay.exists():
            raise RuntimeError(f"Unexpected replay lighting traffic in {case}")
        rtl = (work / "rtl/actual.ppm").read_bytes()
        ref = (work / "mesa/actual.ppm").read_bytes()
        # The established GL1 fixture writes RGB8, three header lines.
        *rh, rgb = rtl.split(b"\n", 3)
        *mh, reference = ref.split(b"\n", 3)
        if rh != mh or len(rgb) != len(reference) or len(rgb) != 128 * 128 * 3:
            raise RuntimeError(f"Image geometry mismatch for {case}")
        worst = max(abs(a - b) for a, b in zip(rgb, reference))
        results[case] = {"lighting_requests": count, "max_channel_delta": worst}
        print(f"{case}: {count} requests, max channel delta {worst}")
        if worst > RGB_TOLERANCE:
            raise RuntimeError(f"Mesa comparison exceeded {RGB_TOLERANCE}/255 for {case}")
    (output / "comparison.json").write_text(json.dumps(results, indent=2) + "\n")
    print(f"PASS {len(results)} whole frames, {len(colors)} simulated KU5P colors")


if __name__ == "__main__":
    main()
