#!/usr/bin/env python3
"""Functional tests for the Tang mailbox and optional firmware variants."""

import argparse
from functools import partial
from pathlib import Path
import sys
import tempfile

from run_tests import (
    HERE, MODEL_LUT, MODEL_SDPB, elaborate_top, project_sources,
    simulate, simulation_tools,
)

sys.path.insert(0, str(HERE.parents[1] / "scripts"))
from prepare_fpga_sources import PROJECTS, prepare


STRUCTURES = {
    "memory-read-probe": (
        "taau_read_batch_live_service", "taau_read_batch_frame_service",
        "taau_mailbox_burst_adapter", "frame_dma_ddr",
    ),
    "memory-read-stream": (
        "taau_read_batch_live_service", "taau_read_batch_frame_service",
        "taau_dma_read_stream", "taau_read_stream_integration", "frame_dma_ddr",
    ),
    "pcie-ddr-pair": (
        "pcie_ddr_island", "pcie_ddr_pair_bist", "pcie_ddr_pair_capture",
        "frame_dma_ddr",
    ),
}


def mailbox_test(run, sources):
    models = (MODEL_SDPB, MODEL_LUT, HERE / "prefetch_engine_fixture.sv")
    modules = [path for path in sources if path.name != "taau_spatial_stream_engine.sv"]
    for mode in range(8):
        run(f"mailbox-{mode}", "tb_stream_control",
            [*modules, *models, HERE / "tb_stream_control.sv"],
            f"READ_STREAM_CONTROL_PASS full_taau mode={mode} ",
            options=("-DREAD_BATCH_FALLING_CDC", "-DREAD_BATCH_PREFETCH_DISABLED"),
            arguments=(f"+mode={mode}",))


def ddr_pair_tests(run, project):
    rtl = project / "rtl/memory"
    run("pair-bist", "tb_pair_bist",
        (rtl / "pcie_ddr_pair_bist.sv", rtl / "frame_dma_ddr.sv", HERE / "tb_pair_bist.sv"),
        "PASS pcie_ddr_pair cases=24")
    run("pair-capture", "tb_pair_capture",
        (rtl / "pcie_ddr_pair_capture.sv", HERE / "tb_pair_capture.sv"),
        "PASS pcie_ddr_pair_capture ")


def memory_probe_tests(run, sources):
    models = (MODEL_SDPB, MODEL_LUT, HERE / "prefetch_engine_fixture.sv")
    modules = [path for path in sources if path.name != "taau_spatial_stream_engine.sv"]
    for mode in (0, 1, 2, 3, 4, 5, 10, 11):
        run(f"probe-{mode}", "tb_memory_read_probe",
            [*modules, *models, HERE / "tb_memory_read_probe.sv"],
            f"PASS memory_read_probe mode={mode} ", arguments=(f"+mode={mode}",))
    run("probe-low-memory", "tb_memory_read_probe_low_memory",
        [*modules, *models, HERE / "tb_memory_read_probe.sv"],
        "PASS memory_read_probe mode=6 low_memory=1 ", arguments=("+mode=6",))


def memory_stream_tests(run, project):
    rtl = project / "rtl"
    stream_sources = (
        rtl / "read_stream/taau_dma_read_stream.sv",
        rtl / "native_live/taau_native_sdpb32.sv",
        rtl / "bulk_live/taau_bulk_crc256.sv", MODEL_SDPB,
        HERE / "tb_dma_read_stream.sv",
    )
    for mode in (*range(1, 24), 0):
        run(f"stream-{mode}", "tb_dma_read_stream", stream_sources,
            f"READ_STREAM_PASS mode={mode} ", options=(f"-Ptb_dma_read_stream.MODE={mode}",))

    for mode, depth in [(1, 1), (1, 4), (1, 8), *((case, 2) for case in range(17))]:
        run(f"ddr-mode{mode}-depth{depth}", "tb_read_pipeline",
            (rtl / "memory/frame_dma_ddr.sv", HERE / "tb_read_pipeline.sv"),
            f"MEMORY_READ_PIPELINE_PASS mode={mode} depth={depth} ",
            options=(f"-Ptb_read_pipeline.DEPTH={depth}",
                     f"-Ptb_read_pipeline.TEST_TIMEOUT={1 if mode == 16 else 100}"),
            arguments=(f"+mode={mode}",))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--variant", choices=PROJECTS, required=True)
    parser.add_argument("--output", type=Path, help="directory to create for test logs")
    args = parser.parse_args()
    compiler, runtime = simulation_tools(parser)
    output = args.output.resolve() if args.output else Path(
        tempfile.mkdtemp(prefix=f"taau-{args.variant}-"))
    if args.output:
        output.mkdir(parents=True)
    print(f"Tang {args.variant} logs: {output}", flush=True)
    project = prepare(args.variant, output / "project").parent
    sources = project_sources(project, PROJECTS[args.variant])
    run = partial(simulate, compiler, runtime, output)
    if args.variant in STRUCTURES:
        elaborate_top(compiler, output, sources, project, STRUCTURES[args.variant])
    rtl = [path for path in sources if path.is_relative_to(project / "rtl")]
    if args.variant == "quake-read-stream":
        mailbox_test(run, rtl)
    elif args.variant == "memory-read-probe":
        memory_probe_tests(run, rtl)
    elif args.variant == "memory-read-stream":
        memory_stream_tests(run, project)
    else:
        ddr_pair_tests(run, project)


if __name__ == "__main__":
    main()
