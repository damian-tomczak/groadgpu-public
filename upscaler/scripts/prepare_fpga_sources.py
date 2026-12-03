#!/usr/bin/env python3
"""Assemble a Tang Gowin project from the shared v6 tree and a variant overlay."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import xml.etree.ElementTree as ET


FPGA = Path(__file__).resolve().parents[1] / "fpga"
BASE = FPGA / "quake-read-stream"
DEFAULT_PROJECT = "quake_taau_1d35.gprj"
PROJECTS = {
    "quake-read-stream": DEFAULT_PROJECT,
    "memory-read-probe": DEFAULT_PROJECT,
    "memory-read-stream": DEFAULT_PROJECT,
    "pcie-ddr-pair": "pcie_ddr_island.gprj",
}
SUPPORT = (
    "build.tcl",
    "configure.tcl",
    "generated/top_define.v",
    "vendor/pcie/pcie_gen2(5G)/src/serdes/serdes.csr",
    "vendor/ddr/UPSTREAM-LICENSE",
    "vendor/pcie/UPSTREAM-LICENSE",
)


def project_inputs(project):
    root = ET.parse(project)
    entries = root.findall("./FileList/File")
    names = [entry.attrib["path"] for entry in entries if entry.get("enable") != "0"]
    if not names or len(set(names)) != len(names):
        raise ValueError(f"Empty or duplicate inputs in {project.name}")
    for name in names:
        path = Path(name)
        if path.is_absolute() or ".." in path.parts or path.as_posix() != name:
            raise ValueError(f"Invalid source path {name!r} in {project.name}")
    return names


def prepare(variant, output):
    name = PROJECTS[variant]
    overlay = BASE if variant == "quake-read-stream" else FPGA / "variants" / variant
    active = project_inputs(overlay / name)
    sources = {}
    for path in (name, *SUPPORT, *active):
        source = overlay / path
        if not source.is_file():
            source = BASE / path
        if not source.is_file():
            raise FileNotFoundError(f"{variant}: missing input {path}")
        sources[path] = source

    output.mkdir(parents=True)
    try:
        for path, source in sources.items():
            destination = output / path
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, destination)
        manifest = {
            "variant": variant,
            "project": name,
            "active_inputs": active,
            "sha256": {
                path: hashlib.sha256((output / path).read_bytes()).hexdigest()
                for path in sorted(sources)
            },
        }
        (output / "source-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    except BaseException:
        shutil.rmtree(output)
        raise
    return output / name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--variant", choices=PROJECTS, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        project = prepare(args.variant, args.output)
    except (OSError, ValueError, ET.ParseError) as error:
        parser.exit(1, f"Source preparation: {error}\n")
    print(project)


if __name__ == "__main__":
    main()
