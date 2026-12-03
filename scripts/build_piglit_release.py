#!/usr/bin/env python3
"""Pack the 50 pinned KU5P Piglit executables and runner in one Linux ELF."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import stat
import subprocess
import sys
import tempfile
import zipfile

from run_piglit_gl10 import MANIFEST_SHA256, read_manifest


SCRIPTS = Path(__file__).resolve().parent
PIGLIT = SCRIPTS.parent / "tests/gl1/piglit"
MANIFEST = PIGLIT / "gl10-manifest.json"


def inspect_elf(path, *, case=False):
    def inspect(*command):
        result = subprocess.run([*command, str(path)], text=True, capture_output=True,
                                check=True, env={**os.environ, "LC_ALL": "C"})
        return result.stdout

    header = inspect("readelf", "-hlW")
    if (not re.search(r"^\s*Class:\s+ELF64$", header, re.M)
            or not re.search(r"^\s*Machine:\s+Advanced Micro Devices X86-64$", header, re.M)
            or not re.search(r"^\s*Type:\s+(?:EXEC|DYN)\b", header, re.M)
            or not re.search(r"^\s*INTERP\s", header, re.M)):
        raise ValueError(f"{path}: expected an x86-64 Linux executable")
    if not case:
        return
    dynamic = inspect("readelf", "-dW")
    needed = re.findall(r"\(NEEDED\).*?\[([^\]]+)\]", dynamic)
    for required in ("libgroadgl1.so.1", "libgroadumd.so.1"):
        if required not in needed:
            raise ValueError(f"{path}: requires a direct dependency on {required}")
    for library in needed:
        if "/" in library or re.match(r"lib(?:GL|EGL|OpenGL|OSMesa|glapi)", library):
            raise ValueError(f"{path}: unexpected library dependency {library}")
    if re.search(r"\((?:RPATH|RUNPATH)\)", dynamic):
        raise ValueError(f"{path}: release executable contains an RPATH or RUNPATH")

    symbols = inspect("nm", "-D", "--format=posix")
    if (not re.search(r"^groad_context_use_fpga U\s", symbols, re.M)
            or re.search(r"^groad_context_use_software\b", symbols, re.M)):
        raise ValueError(f"{path}: expected the shared FPGA context entry point")
    for line in symbols.splitlines():
        name, kind = line.split()[:2]
        if kind not in ("U", "w") and re.match(r"gl[A-Z]", name):
            raise ValueError(f"{path}: executable defines OpenGL entry point {name}")
        if re.match(r"(?:egl[A-Z]|OSMesa)", name):
            raise ValueError(f"{path}: unexpected graphics entry point {name}")
    if not re.search(r"^groad_gl1_attach_test_framebuffer U\s", symbols, re.M):
        raise ValueError(f"{path}: expected the shared GL1 framebuffer entry point")


def notices(profile):
    sections = []
    sources = [PIGLIT / entry["path"] for entry in [*profile["cases"], *profile["support_files"]]
               if Path(entry["path"]).suffix in (".c", ".h")]
    sources.extend(sorted((PIGLIT / "gl10").glob("*.[ch]")))
    for path in sources:
        comments = re.findall(rb"/\*.*?\*/", path.read_bytes(), re.S)
        headers = [comment for comment in comments if re.search(
            rb"copyright|license|permission is hereby|public domain", comment, re.I)]
        section = b"\n\n".join(headers) or b"No per-file license notice."
        sections.append(str(path.relative_to(PIGLIT)).encode() + b"\n" + section)
    return b"\n\n".join(sections) + b"\n"


def write_member(archive, name, data, mode=0o644):
    # ZIP stores local timestamps and permissions by default. Fix both for
    # repeatable releases regardless of checkout times, timezone and umask.
    info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
    info.create_system = 3
    info.external_attr = (stat.S_IFREG | mode) << 16
    archive.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)


def build(bin_dir, output, compiler):
    cases = read_manifest(MANIFEST)
    manifest = MANIFEST.read_bytes()
    if hashlib.sha256(manifest).hexdigest() != MANIFEST_SHA256:
        raise ValueError("Piglit source manifest differs from the pinned release profile")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".piglit-") as directory:
        executable = Path(directory) / "piglit"
        subprocess.run([*shlex.split(compiler), "-std=c11", "-O2", "-Wall", "-Wextra",
                        "-o", str(executable), str(PIGLIT / "release_bootstrap.c")], check=True)
        inspect_elf(executable)
        with zipfile.ZipFile(executable, "a") as archive:
            write_member(archive, "__main__.py", (PIGLIT / "release_main.py").read_bytes())
            for script in ("run_piglit_gl10.py", "gl1_conformance.py"):
                write_member(archive, script, (SCRIPTS / script).read_bytes())
            write_member(archive, "gl10-manifest.json", manifest)
            for license_file in (PIGLIT / "upstream/COPYING", PIGLIT / "COPYING.LGPL-2.1"):
                write_member(archive, f"licenses/{license_file.name}", license_file.read_bytes())
            write_member(archive, "licenses/NOTICES", notices(json.loads(manifest)))

            hashes = {}
            for case in cases:
                case_id = case["id"]
                path = bin_dir / f"piglit-gl10-{case_id}-fpga"
                binary = path.read_bytes()
                # Inspect the same bytes we archive, even during a concurrent rebuild.
                snapshot = Path(directory) / path.name
                snapshot.write_bytes(binary)
                inspect_elf(snapshot, case=True)
                snapshot.unlink()
                hashes[case_id] = hashlib.sha256(binary).hexdigest()
                write_member(archive, "bin/" + path.name, binary, 0o755)
            write_member(archive, "binary-sha256.json",
                         (json.dumps(hashes, indent=2, sort_keys=True) + "\n").encode())
        executable.chmod(0o755)
        executable.replace(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin-dir", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--cc", default="cc")
    args = parser.parse_args()
    try:
        build(args.bin_dir, args.output, args.cc)
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Piglit release: {exc}")


if __name__ == "__main__":
    main()
