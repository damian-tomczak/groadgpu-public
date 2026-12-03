#!/usr/bin/env python3
"""Compile and run the live client's pure transport peer; never open hardware."""
import argparse
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    output = args.output or Path(tempfile.mkdtemp(prefix="taau-live-client-test-"))
    output.mkdir(parents=True, exist_ok=True)
    binary = output / "test_taau_live"
    subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", "-O2", "-g",
                    "-Wall", "-Wextra", "-Wpedantic", "-Wconversion", "-Wshadow", "-Werror",
                    str(root / "taau_live.c"), str(root / "test_taau_live.c"),
                    "-o", str(binary)], check=True)
    subprocess.run([str(binary.resolve())], check=True)
    subprocess.run([sys.executable, '-B', str(root / 'test_taau_source_reuse.py'),
                    '--output', str((output / 'source-row-reuse').resolve())], check=True)


if __name__ == "__main__":
    main()
