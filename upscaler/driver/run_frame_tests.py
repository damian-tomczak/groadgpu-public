#!/usr/bin/env python3
"""Local module compile, frame validators, compat ABI and marker checks; no device access."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
DRIVER = ROOT / "driver"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="New evidence directory; never overwritten")
    parser.add_argument("--kernel-dir", type=Path,
                        default=Path("/lib/modules") / os.uname().release / "build")
    args = parser.parse_args()
    if args.output:
        out = args.output.resolve()
        out.mkdir(parents=True, exist_ok=False)
    else:
        (ROOT / "build").mkdir(exist_ok=True)
        stamp = datetime.now(timezone.utc).strftime("%Y%m%d")
        out = Path(tempfile.mkdtemp(prefix=f"taau-frame-driver-{stamp}-", dir=ROOT / "build"))
    sources = [DRIVER / name for name in (
        "taau_transport.c", "Makefile", "taau_frame_regs.h",
        "taau_frame_validate.h", "test_frame_validation.c", "test_frame_abi.c", "run_frame_tests.py")]
    sources += [ROOT / "include" / name for name in (
        "taau_control.h", "taau_transport.h", "taau_frame_transport.h", "taau_geometry.h")]
    sources += [ROOT / "sim/control/marker_checks.c", ROOT / "rtl/transport/taau_frame_control.sv",
                ROOT / "rtl/taau_history_control.sv"]
    identity = {str(path.relative_to(ROOT)): sha(path) for path in sources}
    for path in sources:
        snapshot = out / "sources" / path.relative_to(ROOT)
        snapshot.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, snapshot)
    report = {
        "result": "running", "source_root": str(ROOT), "source_sha256": identity,
        "kernel_dir": str(args.kernel_dir.resolve()), "commands": [],
        "hardware_executed": False, "module_loaded": False, "physical_build_executed": False,
        "scope": "Kernel module compilation and pure userspace validation only; no probe/ioctl/remove execution",
    }
    started = time.monotonic()

    def run(name, command):
        report["commands"].append({"name": name, "argv": command})
        proc = subprocess.run(command, cwd=out, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=180)
        (out / f"{name}.log").write_text(proc.stdout)
        print(proc.stdout, end="", flush=True)
        if proc.returncode:
            raise RuntimeError(f"{name} failed with exit {proc.returncode}")
        return proc.stdout

    try:
        make = ["make", "-C", str(DRIVER), f"KDIR={args.kernel_dir.resolve()}"]
        run("kernel-clean", make + ["clean"])
        run("kernel-build", make + ["-j2"])
        module = DRIVER / "taau_transport.ko"
        shutil.copy2(module, out / module.name)
        metadata = run("modinfo", ["modinfo", str(module)])
        aliases = run("module-aliases", ["modinfo", "-F", "alias", str(module)])
        if aliases.strip():
            raise RuntimeError("Unexpected module autoload alias")
        report["module_sha256"] = sha(out / module.name)
        report["module_vermagic"] = re.search(r"(?m)^vermagic:\s*(.+)$", metadata).group(1)
        report["module_autoload_aliases"] = []
        cc = ["gcc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2"]
        run("validator-compile", cc + [str(DRIVER / "test_frame_validation.c"), "-o", "frame-validation"])
        output = run("validator", [str(out / "frame-validation")])
        match = re.search(r"PASS frame validation checks=(\d+)", output)
        if not match or int(match.group(1)) != 367:
            raise RuntimeError("Missing complete frame validator result")
        report["frame_validation_checks"] = int(match.group(1))
        abi = DRIVER / "test_frame_abi.c"
        assertions = len(re.findall(r"(?m)^A\(", abi.read_text()))
        if assertions != 22:
            raise RuntimeError("Unexpected ABI assertion count")
        run("abi-native-compile", cc + [str(abi), "-o", "abi-native"])
        run("abi-native", [str(out / "abi-native")])
        run("abi-compat-compile", cc + ["-m32", "-I/usr/include/x86_64-linux-gnu", "-c", str(abi),
                                         "-o", "abi-compat.o"])
        if (out / "abi-native").read_bytes()[:5] != b"\x7fELF\x02" or \
           (out / "abi-compat.o").read_bytes()[:5] != b"\x7fELF\x01":
            raise RuntimeError("ABI outputs are not ELF64/ELF32 respectively")
        report["abi_assertions"] = {"native_64": assertions, "compat_32": assertions}
        report["ioctl_values"] = {"transport_xfer": "0xc0205401", "frame_config": "0x40505410",
                                  "frame_exec": "0xc0785411", "frame_release": "0x40105412"}
        run("marker-compile", cc + [str(ROOT / "sim/control/marker_checks.c"), "-o", "marker-checks"])
        output = run("marker", [str(out / "marker-checks")])
        if not re.search(r"PASS marker checks=296\b", output):
            raise RuntimeError("Missing complete marker result")
        report["marker_checks"] = 296
        for name, digest in identity.items():
            if sha(ROOT / name) != digest or sha(out / "sources" / name) != digest:
                raise RuntimeError(f"Source changed during tests: {name}")
        report["result"] = "pass"
    except Exception as exc:
        report.update(result="fail", error=str(exc))
        raise
    finally:
        report["elapsed_seconds"] = round(time.monotonic() - started, 3)
        (out / "result.json").write_text(json.dumps(report, indent=2) + "\n")
        print(out / "result.json", flush=True)


if __name__ == "__main__":
    main()
