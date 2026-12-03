#!/usr/bin/env python3
"""Run the selected GL1 checks locally, without a display or deployment actions.

This is a project regression runner, not an OpenGL certification suite. FPGA
checks must run on the machine containing the FPGA. A failed hardware execution
is an ERROR; it never falls back to a software backend.
"""

import argparse
import ast
from collections import Counter
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import signal
import subprocess
import sys
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]
STATUSES = ("PASS", "FAIL", "UNSUPPORTED", "ERROR")
EXIT_CODES = {"PASS": 0, "FAIL": 1, "UNSUPPORTED": 77, "ERROR": 2}
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,159}\Z")
MAX_LOG_BYTES = 8 * 1024 * 1024
MAX_PPM_BYTES = 128 * 1024 * 1024
RGB_TOLERANCE = 2


def file_sha256(path):
    with Path(path).open("rb") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def isolated_environment(backend, source=None, render_node=None):
    """Drop inherited captures, probes, overrides and display selection."""
    source = os.environ if source is None else source
    env = {key: value for key, value in source.items()
           if not key.startswith(("GROAD_", "MESA_", "PIGLIT_"))
           and key not in {"DISPLAY", "WAYLAND_DISPLAY", "EGL_PLATFORM",
                           "LIBGL_ALWAYS_SOFTWARE", "LIBGL_DRIVERS_PATH",
                           "__EGL_VENDOR_LIBRARY_FILENAMES",
                           "__EGL_VENDOR_LIBRARY_DIRS", "GALLIUM_DRIVER"}}
    env["LC_ALL"] = "C"
    if backend == "fpga":
        node = render_node or source.get("GROAD_DRM_RENDER_NODE")
        if node:
            env["GROAD_DRM_RENDER_NODE"] = node
    if backend == "mesa":
        env.update(LIBGL_ALWAYS_SOFTWARE="1", EGL_PLATFORM="surfaceless",
                   GALLIUM_DRIVER="llvmpipe")
        # Avoid accidentally choosing a proprietary vendor for the independent
        # software reference. Keep discovery portable if this file is absent.
        vendor = Path("/usr/share/glvnd/egl_vendor.d/50_mesa.json")
        if vendor.is_file():
            env["__EGL_VENDOR_LIBRARY_FILENAMES"] = str(vendor)
    return env


def run_logged(command, directory, backend, timeout, render_node=None, *, environment=None,
               cwd=None):
    """Keep complete stdout/stderr; terminate the process group on timeout."""
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=False)
    result = {"command": [str(arg) for arg in command],
              "stdout": str(directory / "stdout.log"),
              "stderr": str(directory / "stderr.log")}
    started = time.monotonic()
    try:
        with (directory / "stdout.log").open("xb") as stdout, \
                (directory / "stderr.log").open("xb") as stderr:
            process = subprocess.Popen(command, stdout=stdout, stderr=stderr,
                                       cwd=ROOT if cwd is None else cwd, start_new_session=True,
                                       env=(environment if environment is not None else
                                            isolated_environment(backend, render_node=render_node)))
            try:
                result["returncode"] = process.wait(timeout=timeout)
            except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    process.wait(timeout=0.2)
                except subprocess.TimeoutExpired:
                    pass
                # Descendants may still hold log descriptors after the parent
                # exited; kill the original group as well as waiting for it.
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
                if isinstance(exc, KeyboardInterrupt):
                    raise
                result["error"] = f"test exceeded {timeout:g} seconds"
                result["timed_out"] = True
                result["returncode"] = process.returncode
    except OSError as exc:
        result["error"] = f"{type(exc).__name__}: {exc}"
    result["elapsed_seconds"] = round(time.monotonic() - started, 6)
    return result


def read_log(path):
    path = Path(path)
    if path.stat().st_size > MAX_LOG_BYTES:
        raise ValueError("result log exceeds parser limit; full log retained")
    return path.read_text(encoding="utf-8", errors="replace")


def parse_result(execution, case, backend, suite):
    if execution.get("error"):
        return {"status": "ERROR", "detail": execution["error"]}
    try:
        text = read_log(execution["stdout"])
        prefix = "GL1_RESULT" if suite == "own" else "PIGLIT:"
        lines = [line[len(prefix):].strip() for line in text.splitlines()
                 if line.startswith(prefix)]
        if len(lines) != 1:
            raise ValueError(f"expected exactly one {prefix} result marker")
        value = json.loads(lines[0]) if suite == "own" else ast.literal_eval(lines[0])
        if not isinstance(value, dict):
            raise ValueError("result marker must contain an object")
        if suite == "own":
            if value.get("name") != case or value.get("backend") != backend:
                raise ValueError("result case/backend does not match command")
            status = value.get("status")
            detail = value.get("detail", "")
        else:
            status = {"pass": "PASS", "fail": "FAIL", "skip": "UNSUPPORTED",
                      "error": "ERROR"}.get(value.get("result"))
            detail = value.get("detail", value.get("note", "upstream Piglit result"))
        if status not in STATUSES or not isinstance(detail, str):
            raise ValueError("invalid status/detail in result marker")
        if execution.get("returncode") != EXIT_CODES[status]:
            raise ValueError(f"{status} marker disagrees with exit code "
                             f"{execution.get('returncode')}")
        return {"status": status, "detail": detail, "result": value}
    except (ValueError, SyntaxError, TypeError, OSError) as exc:
        return {"status": "ERROR", "detail": f"invalid result: {exc}"}


def read_ppm(path):
    """Read complete RGB8 P6 frames, preserving whitespace-valued first pixels."""
    path = Path(path)
    if path.stat().st_size > MAX_PPM_BYTES:
        raise ValueError("PPM exceeds size limit")
    data = path.read_bytes()
    position = 0

    def token():
        nonlocal position
        while position < len(data):
            if data[position] in b" \t\r\n\v\f":
                position += 1
            elif data[position] == 35:
                end = data.find(b"\n", position)
                if end < 0:
                    raise ValueError("unterminated PPM comment")
                position = end + 1
            else:
                break
        start = position
        while position < len(data) and data[position] not in b" \t\r\n\v\f#":
            position += 1
        if start == position:
            raise ValueError("missing PPM token")
        return data[start:position]

    if token() != b"P6":
        raise ValueError("expected binary P6 PPM")
    width, height, maximum = int(token()), int(token()), int(token())
    if width <= 0 or height <= 0 or width * height * 3 > MAX_PPM_BYTES or maximum != 255:
        raise ValueError("invalid PPM dimensions or non-RGB8 data")
    if position >= len(data) or data[position] not in b" \t\r\n\v\f":
        raise ValueError("missing PPM raster separator")
    position += 2 if data[position:position + 2] == b"\r\n" else 1
    pixels = data[position:]
    if len(pixels) != width * height * 3:
        raise ValueError("PPM raster length does not match full frame")
    return width, height, pixels


def compare_frames(reference, actual, diff):
    rw, rh, expected = read_ppm(reference)
    aw, ah, observed = read_ppm(actual)
    if (rw, rh) != (aw, ah):
        return {"status": "FAIL", "detail": "full-frame dimensions differ",
                "reference_size": [rw, rh], "actual_size": [aw, ah]}
    differences = bytes(abs(a - b) for a, b in zip(expected, observed))
    changed = sum(any(differences[i + channel] > RGB_TOLERANCE for channel in range(3))
                  for i in range(0, len(differences), 3))
    exact_changed = sum(any(differences[i:i + 3]) for i in range(0, len(differences), 3))
    with Path(diff).open("xb") as stream:
        stream.write(f"P6\n{rw} {rh}\n255\n".encode("ascii") + differences)
    return {"status": "FAIL" if changed else "PASS",
            "detail": "whole-frame RGB comparison against Mesa software",
            "width": rw, "height": rh, "pixels": rw * rh,
            "different_pixels": changed, "exact_different_pixels": exact_changed,
            "max_channel_error": max(differences, default=0),
            "channel_tolerance": RGB_TOLERANCE,
            "reference_sha256": file_sha256(reference),
            "actual_sha256": file_sha256(actual), "diff": str(diff)}


def aggregate_status(statuses):
    values = set(statuses)
    for status in ("ERROR", "FAIL", "UNSUPPORTED"):
        if status in values:
            return status
    return "PASS" if values else "ERROR"


def own_cases(binary, backend, directory, timeout, render_node):
    execution = run_logged([str(binary), "--list"], directory, backend, timeout,
                           render_node)
    if execution.get("error") or execution.get("returncode") != 0:
        raise ValueError(f"cannot list {backend} cases: " +
                         execution.get("error", f"exit {execution.get('returncode')}"))
    names = read_log(execution["stdout"]).splitlines()
    if not names or len(names) > 512 or len(set(names)) != len(names) or \
            any(not NAME.fullmatch(name) for name in names):
        raise ValueError(f"invalid {backend} case list")
    return names


def piglit_cases(manifest):
    manifest = Path(manifest).resolve()
    value = json.loads(manifest.read_text())
    entries = value.get("files") if isinstance(value, dict) else None
    if not isinstance(entries, list) or not entries:
        raise ValueError("Piglit manifest has no files")
    names = [entry.get("id") for entry in entries if isinstance(entry, dict)]
    if len(names) != len(entries) or any(not isinstance(n, str) or not NAME.fullmatch(n)
                                        for n in names) or len(names) != len(set(names)):
        raise ValueError("invalid Piglit manifest case IDs")
    for entry in entries:
        relative = entry.get("path")
        expected = entry.get("sha256")
        if not isinstance(relative, str) or not relative or Path(relative).is_absolute() or \
                not isinstance(expected, str) or not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise ValueError(f"invalid source identity for Piglit {entry['id']}")
        source = (manifest.parent / relative).resolve()
        if not source.is_relative_to(manifest.parent):
            raise ValueError(f"source path escapes manifest directory: {relative}")
        actual = file_sha256(source)
        if actual != expected:
            raise ValueError(f"Piglit source SHA256 mismatch: {relative}; "
                             f"expected {expected}, actual {actual}")
    return names, value


def source_package_metadata(root):
    """Verify the source-only diagnostic snapshot without trusting a parent Git checkout."""
    root = Path(root).resolve()
    path = root / "SOURCE.json"
    if not path.exists() and not path.is_symlink():
        return None
    result = {"path": str(path), "status": "ERROR", "errors": [], "files": {}}
    try:
        if path.is_symlink():
            raise ValueError("SOURCE.json must be a regular file, not a symlink")
        result["sha256"] = file_sha256(path)
        if path.stat().st_size > MAX_LOG_BYTES:
            raise ValueError("SOURCE.json exceeds parser size limit")
        manifest = json.loads(path.read_text(encoding="utf-8"))
        result["manifest"] = manifest
        if not isinstance(manifest, dict) or type(manifest.get("schema_version")) is not int \
                or manifest["schema_version"] != 1 or manifest.get("source_only") is not True:
            raise ValueError("invalid SOURCE.json schema_version/source_only")
        created = manifest.get("created_utc")
        if not isinstance(created, str):
            raise ValueError("SOURCE.json has no created_utc timestamp")
        timestamp = datetime.fromisoformat(created.replace("Z", "+00:00"))
        if timestamp.utcoffset() is None or timestamp.utcoffset().total_seconds() != 0:
            raise ValueError("SOURCE.json created_utc must include UTC timezone")
        git = manifest.get("git")
        if "git" in manifest:
            if not isinstance(git, dict) or not isinstance(git.get("head"), str) or \
                    not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", git["head"]) or \
                    not isinstance(git.get("branch"), str) or not git["branch"] or \
                    not isinstance(git.get("status_porcelain"), str):
                raise ValueError("invalid source Git identity in SOURCE.json")
        elif not isinstance(manifest.get("git_error"), str) or not manifest["git_error"]:
            raise ValueError("SOURCE.json must record git identity or explicit git_error")
        files = manifest.get("files")
        if not isinstance(files, dict) or not files:
            raise ValueError("SOURCE.json must contain a nonempty files/hash map")
        for relative, expected in sorted(files.items()):
            item = {"status": "ERROR", "expected_sha256": expected}
            result["files"][relative] = item
            try:
                if not relative or Path(relative).is_absolute() or \
                        not isinstance(expected, str) or not re.fullmatch(r"[0-9a-f]{64}", expected):
                    raise ValueError("invalid relative source path or SHA256")
                source = (root / relative).resolve()
                if not source.is_relative_to(root):
                    raise ValueError("source path escapes package directory")
                item["actual_sha256"] = file_sha256(source)
                if item["actual_sha256"] != expected:
                    raise ValueError("source SHA256 mismatch")
                item["status"] = "PASS"
            except (OSError, ValueError, RuntimeError) as exc:
                item["error"] = f"{type(exc).__name__}: {exc}"
                result["errors"].append(f"{relative}: {item['error']}")
        if not result["errors"]:
            result["status"] = "PASS"
    except (OSError, ValueError, RuntimeError) as exc:
        result["errors"].append(f"{type(exc).__name__}: {exc}")
    return result


def snapshot_metadata(bin_dir, backends, output, timeout, render_node):
    metadata = {"kernel": platform.uname()._asdict(), "binaries": {},
                "hardware_validation": "FPGA results require execution on the FPGA host; "
                                       "software results do not validate hardware"}
    source = source_package_metadata(ROOT)
    if source is not None:
        metadata["source_package"] = source
        if source["status"] != "PASS":
            return metadata
        manifest = source["manifest"]
        metadata["git_identity_origin"] = "SOURCE.json"
        if "git" in manifest:
            metadata["git_head"] = manifest["git"]["head"]
            metadata["git_branch"] = manifest["git"]["branch"]
            metadata["git_status"] = manifest["git"]["status_porcelain"]
        else:
            metadata["git_error"] = manifest["git_error"]
    for binary in sorted(bin_dir.glob("*")):
        if binary.is_file() and (binary.name.startswith("groad_gl1_tests_") or
                                 binary.name.startswith("piglit-")):
            metadata["binaries"][binary.name] = file_sha256(binary)
    if source is None:
        try:
            metadata["git_head"] = subprocess.run(
                ["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True,
                text=True, timeout=5, check=True).stdout.strip()
            dirty = subprocess.run(["git", "status", "--porcelain"], cwd=ROOT,
                                   capture_output=True, text=True, timeout=5, check=True)
            metadata["git_status"] = dirty.stdout
        except (OSError, subprocess.SubprocessError) as exc:
            metadata["git_error"] = str(exc)
    if "fpga" in backends:
        metadata["requested_render_node"] = render_node
        metadata["pci_render_nodes"] = []
        for node in sorted(Path("/sys/class/drm").glob("renderD*")):
            if render_node and node.name != Path(render_node).name:
                continue
            device = node / "device"
            record = {"node": "/dev/dri/" + node.name,
                      "sysfs_device": str(device.resolve())}
            for field in ("vendor", "device", "class", "revision"):
                try:
                    record[field] = (device / field).read_text().strip()
                except OSError:
                    pass
            if (device / "driver").exists():
                record["kernel_driver"] = (device / "driver").resolve().name
            metadata["pci_render_nodes"].append(record)
        candidates = (bin_dir / "groad_drm_info", ROOT / "host/linux/groad_drm_info",
                      ROOT / "bin/groad_drm_info")
        executable = next((path for path in candidates if path.is_file()), None)
        if executable is None:
            metadata["device_info"] = {"status": "unavailable",
                                       "detail": "groad_drm_info executable missing"}
        else:
            command = [str(executable)] + ([render_node] if render_node else [])
            metadata["device_info"] = run_logged(command, output / "device-info",
                                                  "fpga", min(timeout, 10), render_node)
            metadata["device_info"]["binary_sha256"] = file_sha256(executable)
    return metadata


def write_report(output, report):
    report["counts"] = dict(Counter({status: 0 for status in STATUSES}))
    for result in report["cases"]:
        report["counts"][result["status"]] += 1
    statuses = [case["status"] for case in report["cases"]]
    if report["errors"]:
        statuses.append("ERROR")
    report["status"] = aggregate_status(statuses)
    report["finished_utc"] = datetime.now(timezone.utc).isoformat()
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    lines = ["# GL1 regression report", "", f"Result: **{report['status']}**", "",
             "This is the selected project/upstream regression subset, not OpenGL certification.",
             "Software execution does not confirm FPGA behavior.", "",
             "Backend: `" + report["backend"] + "`; whole-frame RGB tolerance: 2/channel.", "",
             " | ".join(f"{status}: {report['counts'][status]}" for status in STATUSES), "",
             f"Infrastructure/discovery errors: {len(report['errors'])}", ""]
    for error in report["errors"]:
        lines.extend([f"- ERROR: {error}"])
    lines.extend(["", "| Suite | Case | Result | Backend results |",
                  "| --- | --- | --- | --- |"])
    for result in report["cases"]:
        details = "; ".join(f"{backend}: {outcome['status']} — {outcome.get('detail', '')}"
                            for backend, outcome in result["backends"].items())
        details = details.replace("|", "\\|").replace("\n", " ").replace("\r", " ")
        lines.append(f"| {result['suite']} | {result['name']} | {result['status']} | {details} |")
    lines.extend(["", "Details, commands, identities and individual outcomes: `report.json`.",
                  "Complete process logs and available full-frame images are retained in each case directory.", ""])
    (output / "REPORT.md").write_text("\n".join(lines))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend", choices=("software", "fpga", "mesa", "compare"),
                        default="software")
    parser.add_argument("--suite", choices=("own", "piglit", "all"), default="all")
    parser.add_argument("--case", action="append", dest="selected_cases")
    parser.add_argument("--bin-dir", type=Path, default=ROOT / "host/linux/build/gl1")
    parser.add_argument("--manifest", type=Path,
                        default=ROOT / "tests/gl1/piglit/upstream-manifest.json")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--timeout", type=float, default=30)
    parser.add_argument("--render-node", help="explicit GROAD DRM render node on this host")
    args = parser.parse_args(argv)
    args.render_node = args.render_node or os.environ.get("GROAD_DRM_RENDER_NODE")
    if not math.isfinite(args.timeout) or args.timeout <= 0:
        parser.error("--timeout must be finite and greater than zero")
    if args.selected_cases and any(not NAME.fullmatch(name) for name in args.selected_cases):
        parser.error("invalid --case name")
    output = (args.output or ROOT / "build/diagnostics" /
              ("gl1-" + datetime.now().strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:8])).resolve()
    try:
        output.mkdir(parents=True, exist_ok=False)
    except OSError as exc:
        print(f"Cannot create new output directory: {exc}", file=sys.stderr)
        return 2
    print(f"GL1 results: {output}", flush=True)
    report = {"schema_version": 1, "backend": args.backend, "suite": args.suite,
              "started_utc": datetime.now(timezone.utc).isoformat(),
              "cases": [], "errors": [], "output": str(output),
              "timeout_seconds": args.timeout, "render_node": args.render_node}
    backends = ("mesa", "fpga") if args.backend == "compare" else (args.backend,)
    bins = args.bin_dir.resolve()
    catalog = {}
    try:
        report["metadata"] = snapshot_metadata(bins, backends, output, args.timeout,
                                               args.render_node)
        package = report["metadata"].get("source_package")
        if package is not None and package.get("status") != "PASS":
            raise ValueError("SOURCE.json source validation failed: " +
                             "; ".join(package.get("errors", [])))
        if args.suite in ("own", "all"):
            for backend in backends:
                try:
                    names = own_cases(bins / f"groad_gl1_tests_{backend}", backend,
                                      output / "discovery" / backend, args.timeout,
                                      args.render_node)
                    for name in names:
                        catalog.setdefault(("own", name), set()).add(backend)
                except (OSError, ValueError) as exc:
                    report["errors"].append(str(exc))
        if args.suite in ("piglit", "all"):
            try:
                names, manifest = piglit_cases(args.manifest)
                report["piglit_manifest"] = manifest
                report["piglit_manifest_sha256"] = file_sha256(args.manifest)
                report["piglit_sources_verified"] = True
                for name in names:
                    catalog[("piglit", name)] = set(backends)
            except (OSError, ValueError) as exc:
                report["errors"].append(f"Piglit manifest: {exc}")
        if args.selected_cases:
            missing = set(args.selected_cases) - {name for _, name in catalog}
            report["errors"].extend(f"unknown requested case: {name}" for name in sorted(missing))
            catalog = {key: value for key, value in catalog.items()
                       if key[1] in args.selected_cases}
        if not catalog:
            report["errors"].append("no test cases were available")
        for (suite, name), available in sorted(catalog.items()):
            entry = {"suite": suite, "name": name, "backends": {}}
            case_dir = output / "cases" / suite / name
            for backend in backends:
                if backend not in available:
                    entry["backends"][backend] = {
                        "status": "ERROR", "detail": "case absent from backend --list"}
                    continue
                binary = bins / (f"groad_gl1_tests_{backend}" if suite == "own"
                                 else f"piglit-{name}-{backend}")
                directory = case_dir / backend
                command = [str(binary)] + (["--case", name] if suite == "own" else [])
                command += ["--output", str(directory)]
                execution = run_logged(command, directory, backend, args.timeout,
                                       args.render_node)
                result = parse_result(execution, name, backend, suite)
                entry["backends"][backend] = {**result, "execution": execution}
            statuses = [result["status"] for result in entry["backends"].values()]
            if args.backend == "compare":
                reference, actual = case_dir / "mesa/actual.ppm", case_dir / "fpga/actual.ppm"
                if reference.exists() or actual.exists():
                    try:
                        comparison = compare_frames(reference, actual, case_dir / "diff.ppm")
                    except (OSError, ValueError) as exc:
                        comparison = {"status": "ERROR", "detail": f"frame comparison: {exc}"}
                    entry["comparison"] = comparison
                    statuses.append(comparison["status"])
                else:
                    entry["comparison"] = {"status": "not-applicable",
                                           "detail": "neither backend emitted a frame"}
            entry["status"] = aggregate_status(statuses)
            report["cases"].append(entry)
            print(f"{suite}/{name}: {entry['status']}", flush=True)
    except KeyboardInterrupt:
        report["errors"].append("interrupted; remaining cases were not executed")
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        report["errors"].append(f"runner error: {type(exc).__name__}: {exc}")
    write_report(output, report)
    print(f"GL1 {report['status']}: {report['counts']}; report: {output / 'REPORT.md'}")
    return EXIT_CODES[report["status"]]


if __name__ == "__main__":
    raise SystemExit(main())
