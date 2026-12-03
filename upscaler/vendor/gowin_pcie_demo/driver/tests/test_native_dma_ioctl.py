#!/usr/bin/env python3
"""Exercise the actual narrow ioctl functions with local fake MMIO only."""
from pathlib import Path
import os
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
FUNCTIONS = (
    "frame_session", "bar_read", "descriptor_owned", "bar_write",
    "native_submit_locked", "native_status_locked", "native_h2c_status_read_locked",
    "native_c2h_submit_status_locked", "native_dma_ioctl",
)


def function_text(source, name):
    match = re.search(r"^static [^\n]+\b" + name + r"\(", source, re.MULTILINE)
    if match is None:
        raise AssertionError("driver function missing: " + name)
    start = source.index("{", match.end())
    depth = 1
    end = start + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[match.start():end] + "\n"


def main():
    source = (ROOT / "gowin_demo_drv.c").read_text()
    with tempfile.TemporaryDirectory(prefix="gowin-native-ioctl-") as temporary:
        directory = Path(temporary)
        (directory / "native_dma_driver_functions.h").write_text(
            "\n".join(function_text(source, name) for name in FUNCTIONS))
        binary = directory / "native_dma_checks"
        subprocess.run([
            os.environ.get("HOSTCC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror",
            "-I", str(directory), str(ROOT / "tests/native_dma_checks.c"),
            "-o", str(binary),
        ], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    main()
