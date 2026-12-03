#!/usr/bin/env python3
"""Functional RTL regressions for the source set used by the Tang Gowin project."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET


HERE = Path(__file__).resolve().parent
PROJECT = HERE.parents[1] / "fpga/quake-read-stream"
MODEL_SDPB = HERE / "gowin_sdpb_model.sv"
MODEL_LUT = HERE / "gowin_lut1_model.sv"
OPAQUE_VENDOR_LEAVES = {
    "CLKDIV", "D3_400", "Gowin_PLL", "PLL", "SerDes_Top", "cc_ctrl",
    "tl_tx_mux_if", "tlp_bar_demux", "tlp_cmd_if_mult_chn", "tlp_cpld_dec",
    "tlp_dec", "tlp_rc_ctrl", "tlp_rq_ctrl",
}


def project_sources(directory=PROJECT, name="quake_taau_1d35.gprj"):
    project = ET.parse(directory / name)
    seen = set()
    sources = []
    for entry in project.findall("./FileList/File"):
        if entry.get("enable") == "0":
            continue
        path = Path(entry.attrib["path"])
        if path.is_absolute() or ".." in path.parts or path in seen:
            raise RuntimeError(f"Invalid or duplicate Gowin project input: {path}")
        source = directory / path
        if not source.is_file():
            raise RuntimeError(f"Missing Gowin project input: {source}")
        seen.add(path)
        if entry.get("type") == "file.verilog":
            # The BAR0 ID adapter is plaintext, unlike the neighboring vendor IP.
            if not path.is_relative_to("vendor") or path.name == "bar0_completer_id_fix.v":
                sources.append(source)
    return sources


def run_command(command, directory, label):
    log = directory / (label + ".log")
    with log.open("w") as stream:
        result = subprocess.run(
            command, cwd=directory, stdout=stream, stderr=subprocess.STDOUT, timeout=180,
        )
    return result.returncode, log.read_text(errors="replace")


def elaborate_top(compiler, output, sources, directory=PROJECT, required=None):
    image = output / "top.vvp"
    command = [*compiler, "-g2012", "-s", "top", "-I", directory / "generated",
               "-o", image, *sources, MODEL_SDPB, MODEL_LUT]
    status, transcript = run_command(command, output, "top-vendor-leaves")
    missing = set(re.findall(r"error: Unknown module type: (\w+)", transcript))
    errors = re.findall(r"^.*(?:error:|sorry:).*$", transcript, re.MULTILINE)
    if not status or not missing or missing - OPAQUE_VENDOR_LEAVES or any(
        "Unknown module type:" not in error for error in errors
    ):
        raise RuntimeError("Unexpected top elaboration result; see top-vendor-leaves.log")
    if required is None and missing != OPAQUE_VENDOR_LEAVES:
        raise RuntimeError("Unexpected v6 vendor leaf set; see top-vendor-leaves.log")

    # Ignore the verified list of opaque leaves for structural checking only.
    status, transcript = run_command([*command, "-i"], output, "top-elaborate")
    if status or re.search(r"^.*(?:error:|sorry:)", transcript, re.MULTILINE):
        raise RuntimeError("Top elaboration failed; see top-elaborate.log")
    elaborated = image.read_text()
    modules = required if required is not None else (
        "taau_native_h2c_completion", "taau_pcie_tx_elastic",
        "taau_read_batch_burst_island", "taau_read_batch_live_service",
        "taau_read_batch_frame_service", "taau_read_batch_packet_service",
        "taau_read_batch_mailbox_ram", "taau_mailbox_burst_adapter",
        "taau_read_batch_burst_memory", "taau_read_stream_integration",
        "taau_dma_read_stream", "taau_spatial_stream_engine",
    )
    for module in modules:
        if f'"{module}"' not in elaborated:
            raise RuntimeError(f"Required module missing from the elaborated top: {module}")
    print(f"PASS Tang top elaboration with {len(missing)} opaque vendor leaves", flush=True)


def simulate(compiler, runtime, output, label, top, sources, marker,
             options=(), expected_failure=False, arguments=()):
    case = output / label
    case.mkdir()
    image = case / "bench.vvp"
    status, _ = run_command([*compiler, "-g2012", "-s", top, "-o", image, *options, *sources],
                            case, "compile")
    if status:
        raise RuntimeError(f"{label} compile failed; see {case / 'compile.log'}")
    status, transcript = run_command([*runtime, image, *arguments], case, "simulate")
    matched = [line for line in transcript.splitlines() if marker in line]
    fatal = any(line.startswith(("FATAL:", "ERROR:")) for line in transcript.splitlines())
    if bool(status) != expected_failure or len(matched) != 1 or fatal != expected_failure:
        raise RuntimeError(f"{label} simulation failed; see {case / 'simulate.log'}")
    print(f"PASS {label}: {marker}" if expected_failure else matched[0], flush=True)


def simulation_tools(parser):
    iverilog = shutil.which(os.environ.get("IVERILOG", "iverilog"))
    vvp = shutil.which(os.environ.get("VVP", "vvp"))
    if not iverilog or not vvp:
        parser.error("install Icarus Verilog or set IVERILOG and VVP to its executables")
    compiler = [Path(iverilog).resolve()]
    runtime = [Path(vvp).resolve()]
    lib = os.environ.get("IVERILOG_LIB_DIR")
    if lib:
        compiler.extend(("-B", Path(lib).resolve()))
        runtime.extend(("-M", Path(lib).resolve()))
    return compiler, runtime


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="directory to create for test logs and simulation outputs")
    args = parser.parse_args()
    compiler, runtime = simulation_tools(parser)
    output = args.output.resolve() if args.output else Path(tempfile.mkdtemp(prefix="taau-read-stream-"))
    if args.output:
        output.mkdir(parents=True)
    print(f"Tang regression logs: {output}", flush=True)

    sources = project_sources()
    elaborate_top(compiler, output, sources)
    tx_rtl = PROJECT / "rtl/transport/taau_pcie_tx_elastic.sv"
    h2c_rtl = PROJECT / "rtl/native_live/taau_native_h2c_completion.sv"
    stream_rtl = (
        PROJECT / "rtl/read_stream/taau_dma_read_stream.sv",
        PROJECT / "rtl/native_live/taau_native_sdpb32.sv",
        PROJECT / "rtl/bulk_live/taau_bulk_crc256.sv",
    )
    for source in (tx_rtl, h2c_rtl, *stream_rtl):
        if source not in sources:
            raise RuntimeError(f"Test source is not enabled in the Gowin project: {source}")

    tx_sources = (tx_rtl, HERE / "tb_taau_pcie_tx_elastic.sv", MODEL_LUT)
    simulate(compiler, runtime, output, "pcie-tx-elastic", "tb_taau_pcie_tx_elastic",
             tx_sources, "PASS taau_pcie_tx_elastic")
    simulate(compiler, runtime, output, "pcie-tx-bypass-negative", "tb_taau_pcie_tx_elastic",
             tx_sources, "INPUT_WAIT_MISMATCH", options=("-DNEGATIVE_BYPASS",),
             expected_failure=True)

    for name in ("completion", "budget", "first_fault"):
        simulate(compiler, runtime, output, f"h2c-{name}", f"tb_native_h2c_{name}",
                 (h2c_rtl, HERE / f"tb_{name}.sv"), f"NATIVE_H2C_{name.upper()}_PASS")

    stream_sources = (*stream_rtl, HERE / "tb_dma_read_stream.sv", MODEL_SDPB)
    for mode in (*range(1, 24), 0):
        simulate(compiler, runtime, output, f"read-stream-{mode}", "tb_dma_read_stream",
                 stream_sources, f"READ_STREAM_PASS mode={mode} ",
                 options=(f"-Ptb_dma_read_stream.MODE={mode}",))


if __name__ == "__main__":
    main()
