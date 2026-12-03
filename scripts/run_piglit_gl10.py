#!/usr/bin/env python3
"""Run the pinned Piglit OpenGL 1.0 profile against the GROAD hardware adapter."""

import argparse
from collections import Counter
from datetime import datetime, timezone
from functools import lru_cache
import json
import math
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import uuid

from gl1_conformance import file_sha256, isolated_environment, read_log, run_logged

ROOT = Path(__file__).resolve().parents[1]
PIN = "cff53d1a1054e50b75348c8fd686d77947a26bc9"
MANIFEST_SHA256 = "8d4e3f5866f5926bb186ad263e990040d06b2dbfa0d7bd37dee0781e0ec7fc38"
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
DEVICE = re.compile(r"^GROAD DRM: node=(\S+) uapi=(\S+) raster=(0x[0-9a-fA-F]+)", re.M)
OUTCOMES = ("PASS", "FAIL", "UNSUPPORTED", "FIXTURE_UNSUPPORTED", "SKIP", "WARN", "ERROR", "TIMEOUT")


def utc():
    return datetime.now(timezone.utc).isoformat()


def profile_cases(data):
    cases = data["cases"]
    if (data["upstream_commit"] != PIN or data["upstream_group"] != "spec/!opengl 1.0"
            or data["upstream_profile"] != "tests/opengl.py" or len(cases) != 50):
        raise ValueError("Expected the pinned 50-case upstream profile")
    names = set()
    for case in cases:
        name = case["id"]
        if not NAME.fullmatch(name) or name in names:
            raise ValueError(f"Invalid or duplicated test name: {name}")
        names.add(name)
    return cases


def read_manifest(path):
    data = json.loads(path.read_text())
    cases = profile_cases(data)
    for case in [*cases, *data["support_files"]]:
        source = (path.parent / case["path"]).resolve(strict=True)
        if not source.is_relative_to(path.parent) or file_sha256(source) != case["sha256"]:
            raise ValueError(f"Source identity mismatch for {case['path']}")
    return cases


@lru_cache(maxsize=None)
def library_digest(path):
    return file_sha256(path)


def shared_drivers(binary, environment):
    lookup = subprocess.run(["ldd", str(binary)], capture_output=True, text=True, timeout=10,
                            check=True, env=environment).stdout
    if re.search(r"^\s*lib(?:GL|EGL|OpenGL|OSMesa|glapi)[^\s]* =>", lookup, re.M):
        raise ValueError("Unexpected system OpenGL provider in GROAD Piglit process")
    drivers = {}
    for key, soname in (("adapter", "libgroadgl1.so.1"), ("umd", "libgroadumd.so.1")):
        match = re.search(r"^\s*" + re.escape(soname) + r" => (/[^\n]+?) \(0x[0-9a-fA-F]+\)",
                          lookup, re.M)
        if not match:
            raise ValueError(f"Cannot resolve installed {soname}")
        path = Path(match[1]).resolve(strict=True)
        drivers[key] = {"type": "shared", "path": str(path), "sha256": library_digest(path)}
    return drivers


def first_marker(log, prefix):
    for line in log.splitlines():
        if line.startswith(prefix):
            return line[len(prefix):].strip()
    return ""


def interpret(row, stdout, stderr, render_node):
    log = stdout + "\n" + stderr
    device = DEVICE.search(log)
    row["device"] = None if not device else dict(zip(("node", "uapi", "raster"), device.groups()))
    row["hardware_context"] = bool(device and re.search(
        r"^GL1_CONTEXT backend=fpga vendor=GROAD renderer=KU5P\b", log, re.M))
    row["entered_upstream_body"] = bool(re.search(r"^GROAD_PIGLIT_BODY\b", log, re.M))
    # The current fixture samples the completed-fence counter once per case.
    # Older releases emitted a separate marker after each explicit submission.
    fences = re.search(r"^GROAD_PIGLIT_FENCES completed=([0-9]+)$", stdout, re.M)
    row["hardware_submissions_logged"] = (int(fences[1]) if fences else
                                          len(re.findall(r"^GROAD_PIGLIT_SUBMIT\b", log, re.M)))
    if row.get("timed_out"):
        return "TIMEOUT", row["error"]
    if row.get("error"):
        return "ERROR", row["error"]
    if render_node and device and Path(device[1]).resolve() != Path(render_node).resolve():
        return "ERROR", f"Unexpected render node {device[1]}"
    markers = [json.loads(line[len("PIGLIT:"):].strip()) for line in stdout.splitlines()
               if line.startswith("PIGLIT:")]
    results = [m for m in markers if "result" in m]
    if len(results) != 1:
        return "ERROR", f"Process exited {row['returncode']} with {len(results)} Piglit results"
    row["piglit"] = results[0]
    subtests = [m["subtest"] for m in markers if "subtest" in m]
    if subtests:
        row["subtests"] = subtests
    raw = results[0]["result"]
    codes = {"pass": (0,), "fail": (1,), "skip": (0, 77), "warn": (0, 1), "error": (2,)}
    if raw not in codes or row["returncode"] not in codes[raw]:
        return "ERROR", f"Piglit result {raw} with exit {row['returncode']}"
    if raw != "error" and not row["hardware_context"]:
        return "ERROR", "KU5P render-node and hardware context were not confirmed"
    unsupported = first_marker(log, "GROAD_UNSUPPORTED:")
    fixture = first_marker(log, "GROAD_FIXTURE_UNSUPPORTED:")
    if raw == "skip":
        if unsupported:
            return "UNSUPPORTED", unsupported
        if fixture:
            return "FIXTURE_UNSUPPORTED", fixture
    if unsupported or fixture:
        return "ERROR", "An unsupported operation was reported without a Piglit skip verdict"
    detail = results[0].get("detail") or results[0].get("note") or ""
    if raw == "skip" and not detail:
        detail = next((line.strip() for line in log.splitlines() if line.startswith("Requires ")), "")
    if raw == "error":
        return "ERROR", detail or first_marker(log, "PIGLIT_FIXTURE_ERROR:") or "Fixture error"
    if raw in ("pass", "fail", "warn") and not row["entered_upstream_body"]:
        return "ERROR", "The original upstream test callback was not confirmed"
    if raw == "fail" and not detail:
        detail = next((line.strip()[:300] for line in log.splitlines()
                      if re.search(r"\b(fail(?:ed|ure)?|expected|unexpected|error at)\b", line, re.I)
                      and not line.startswith("PIGLIT:")), "")
    return raw.upper(), str(detail)


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n")


def write_report(directory, report):
    rows = report["cases"]
    counts = Counter(r["status"] for r in rows)
    report["counts"] = {s: counts[s] for s in OUTCOMES}
    report["complete"] = len(rows) == 50
    report["finished_utc"] = utc()
    write_json(directory / "report.json", report)
    lines = [
        "# KU5P — Piglit OpenGL 1.0", "",
        f"Upstream `{PIN}`, grupa `spec/!opengl 1.0`. Wyniki {len(rows)}/50 przypadków.", "",
        " | ".join(f"{s} {counts[s]}" for s in OUTCOMES), "",
        "UNSUPPORTED oznacza brak funkcji adaptera, FIXTURE_UNSUPPORTED ograniczenie "
        "środowiska testowego, a ERROR błąd wykonania. Licznik wysłań pochodzi "
        "ze znaczników udanych zgłoszeń sprzętowych. Test stanu API może nie wysyłać geometrii.", "",
        "| Przypadek | Wynik | Kontekst KU5P | Wejście do testu | Wysłania | Szczegóły |",
        "|---|---|---|---|---:|---|",
    ]
    def yes(value):
        return "tak" if value else "—"
    for r in rows:
        detail = r["detail"].replace("|", "\\|").replace("\n", " ").replace("\r", " ")
        lines.append(f"| [{r['id']}](cases/{r['id']}/result.json) | {r['status']} | "
                     f"{yes(r.get('hardware_context'))} | {yes(r.get('entered_upstream_body'))} | "
                     f"{r.get('hardware_submissions_logged', 0)} | {detail} |")
    (directory / "REPORT.md").write_text("\n".join(lines) + "\n")


def positive_timeout(value):
    seconds = float(value)
    if not math.isfinite(seconds) or seconds <= 0:
        raise argparse.ArgumentTypeError("timeout must be positive and finite")
    return seconds


def add_run_options(parser, default_output):
    parser.add_argument("--output", type=Path,
                        help=f"new results directory (default: {default_output})")
    parser.add_argument("--timeout", type=positive_timeout, default=30,
                        help="seconds per test (default: 30)")
    parser.add_argument("--render-node", default=os.environ.get("GROAD_DRM_RENDER_NODE"),
                        help="GROAD DRM render node (default: auto-detect)")


def run_profile(cases, bins, manifest_sha256, args, default_output_parent, *, release=None):
    run_name = "piglit-gl10-" + datetime.now().strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:8]
    output = (args.output or default_output_parent / run_name).resolve()
    output.mkdir(parents=True, exist_ok=False)
    report = {"upstream_commit": PIN, "manifest_sha256": manifest_sha256,
              "profile": "spec/!opengl 1.0", "started_utc": utc(),
              "requested_render_node": args.render_node, "host": platform.uname()._asdict(),
              "timeout_seconds": args.timeout, "cases": []}
    if release is not None:
        report["release"] = release
    binaries = {c["id"]: bins / f"piglit-gl10-{c['id']}-fpga" for c in cases}
    environment = isolated_environment("fpga", render_node=args.render_node)
    for key in ("LD_PRELOAD", "LD_AUDIT", "LD_LIBRARY_PATH"):
        environment.pop(key, None)
    try:
        for c in cases:
            name = c["id"]
            case_dir = output / "cases" / name
            program = binaries[name]
            row = {"id": name, "source": c["path"], "source_sha256": c["sha256"]}
            try:
                row["binary_sha256"] = file_sha256(program)
                row.update(shared_drivers(program, environment))
            except (OSError, subprocess.SubprocessError, ValueError) as exc:
                case_dir.mkdir(parents=True, exist_ok=False)
                row.update(status="ERROR", detail=f"Could not start test: {exc}")
                (case_dir / "stdout.log").touch()
                (case_dir / "stderr.log").write_text(row["detail"] + "\n")
            else:
                row.update(run_logged([str(program), "--output", str(case_dir)], case_dir,
                                      "fpga", args.timeout, args.render_node,
                                      environment=environment,
                                      cwd=case_dir if release is not None else None))
                try:
                    stdout = read_log(row["stdout"])
                    stderr = read_log(row["stderr"])
                    row["status"], row["detail"] = interpret(row, stdout, stderr, args.render_node)
                except (ValueError, KeyError, TypeError, OSError) as exc:
                    row.update(status="ERROR", detail=f"Invalid test evidence: {exc}")
            row["stdout"] = "stdout.log"
            row["stderr"] = "stderr.log"
            write_json(case_dir / "result.json", row)
            report["cases"].append(row)
            print(f"{name}: {row['status']} {row['detail']}", flush=True)
    finally:
        write_report(output, report)
    print(f"Report: {output / 'REPORT.md'}")
    return 0 if all(r["status"] == "PASS" for r in report["cases"]) else 1


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=ROOT / "tests/gl1/piglit/gl10-manifest.json")
    parser.add_argument("--bin-dir", type=Path, required=True)
    add_run_options(parser, "build/diagnostics/piglit-gl10-<run>")
    args = parser.parse_args(argv)
    manifest = args.manifest.resolve()
    cases = read_manifest(manifest)
    return run_profile(cases, args.bin_dir.resolve(strict=True), file_sha256(manifest),
                       args, ROOT / "build/diagnostics")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, KeyError, TypeError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit(f"Piglit GL1.0 runner: {exc}")
