"""Run the 50 prebuilt Piglit OpenGL 1.0 tests on a KU5P render node."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import zipfile

from gl1_conformance import file_sha256
from run_piglit_gl10 import MANIFEST_SHA256, add_run_options, profile_cases, run_profile


def unique_entries(pairs):
    entries = dict(pairs)
    if len(entries) != len(pairs):
        raise ValueError("Duplicate case ID in the binary index")
    return entries


def release_catalog(archive):
    members = archive.namelist()
    if len(members) != len(set(members)):
        raise ValueError("Duplicate release archive member")
    manifest = archive.read("gl10-manifest.json")
    if sha256(manifest).hexdigest() != MANIFEST_SHA256:
        raise ValueError("The embedded Piglit source manifest differs from the pinned profile")
    cases = profile_cases(json.loads(manifest))
    index_data = archive.read("binary-sha256.json")
    index = json.loads(index_data, object_pairs_hook=unique_entries)
    if not isinstance(index, dict) or set(index) != {case["id"] for case in cases}:
        raise ValueError("The binary index must cover every pinned case")
    if not all(isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value)
               for value in index.values()):
        raise ValueError("Invalid SHA-256 in the binary index")
    expected = {f"bin/piglit-gl10-{name}-fpga" for name in index}
    if expected != {name for name in members if name.startswith("bin/") and name != "bin/"}:
        raise ValueError("The archive must contain exactly the 50 indexed test programs")
    return cases, index, sha256(index_data).hexdigest()


def extract_programs(archive, directory, index):
    for name, expected_digest in index.items():
        filename = f"piglit-gl10-{name}-fpga"
        program = directory / filename
        with archive.open(f"bin/{filename}") as source, program.open("xb") as target:
            if source.read(4) != b"\x7fELF":
                raise ValueError(f"Invalid ELF test program: {filename}")
            target.write(b"\x7fELF")
            shutil.copyfileobj(source, target)
        if file_sha256(program) != expected_digest:
            raise ValueError(f"Test program SHA-256 mismatch: {filename}")
        program.chmod(0o700)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list", action="store_true", help="list all test IDs and exit")
    add_run_options(parser, "${XDG_STATE_HOME:-~/.local/state}/groadgpu/piglit/piglit-gl10-<run>")
    args = parser.parse_args(argv)
    executable = Path(sys.argv[0]).resolve(strict=True)
    with zipfile.ZipFile(executable) as archive:
        cases, index, index_sha256 = release_catalog(archive)
        if args.list:
            for case in cases:
                print(case["id"])
            return 0
        with tempfile.TemporaryDirectory(prefix="piglit-gl10-") as temp:
            bins = Path(temp).resolve()
            extract_programs(archive, bins, index)
            release = {"sha256": file_sha256(executable), "binary_index_sha256": index_sha256}
            state = Path(os.environ.get("XDG_STATE_HOME", ""))
            if not state.is_absolute():
                state = Path.home() / ".local/state"
            return run_profile(cases, bins, MANIFEST_SHA256, args, state / "groadgpu/piglit",
                               release=release)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, KeyError, ValueError, TypeError, zipfile.BadZipFile) as exc:
        print(f"Piglit GL1.0 release: {exc}", file=sys.stderr)
        sys.exit(2)
