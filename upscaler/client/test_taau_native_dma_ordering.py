#!/usr/bin/env python3
"""Compile/run an isolated software model; never opens a hardware device."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=HERE / "taau_native_dma.c")
    parser.add_argument("--expect-baseline-failure", action="store_true")
    parser.add_argument("--unsupported-contract", action="store_true",
                        help="allow unbounded stale IDLE after an ordered BAR read; this is not the qualified image contract")
    parser.add_argument("--expect-unsupported-counterexample", action="store_true")
    parser.add_argument("--tail-ns", type=int, default=40,
                        help="injected header-to-RAM tail; not a hardware timing claim")
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--sanitize", action="store_true")
    parser.add_argument("--batch", action="store_true",
                        help="negotiate the existing grouped descriptor and posting-flush ioctl")
    parser.add_argument("--submit-flush-witness", action="store_true",
                        help="measure immediate-completion ioctl/read counts across capability limits")
    parser.add_argument("--require-submit-flush", action="store_true",
                        help="require one native H2C flush and two further ordered IDLE reads")
    parser.add_argument("--h2c-bundle", action="store_true", help="negotiate the separate read-only H2C status bundle")
    parser.add_argument("--h2c-fallback", action="store_true", help="READ_STREAM build with the old-driver ENOTTY discovery fallback")
    args = parser.parse_args()
    if args.require_submit_flush and not args.submit_flush_witness:
        parser.error("require-submit-flush needs submit-flush-witness")
    if not 0 <= args.tail_ns < 1_000_000:
        parser.error("tail must be between 0 and 999999 ns")
    if args.expect_unsupported_counterexample and (
            (not args.unsupported_contract and args.tail_ns <= 40) or args.expect_baseline_failure):
        parser.error("counterexample requires unsupported acceptance or a tail above 40 ns, and no baseline flag")
    if args.output_dir:
        args.output_dir.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory(prefix="taau-native-ordering-") as tmp:
        binary = Path(tmp) / "ordering"
        command = [*shlex.split(os.environ.get("CC", "cc")), "-std=c11",
                   "-O1" if args.sanitize else "-O2", "-g", "-Wall", "-Wextra",
                   "-Werror", "-Wpedantic", "-Wconversion", "-Wshadow"]
        if args.sanitize:
            command += ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]
        if args.h2c_bundle or args.h2c_fallback:
            command += ["-DTAAU_NATIVE_READ_STREAM=1"]
        command += ["-I", str(HERE), str(HERE / "test_taau_native_dma_ordering.c"),
                    str(args.source.resolve()), "-o", str(binary)]
        build = subprocess.run(command, text=True, capture_output=True, check=False)
        if build.returncode:
            print(build.stdout + build.stderr, end="")
            raise SystemExit(build.returncode)
        execution = [str(binary), f"--tail-ns={args.tail_ns}"]
        if args.expect_baseline_failure:
            execution.append("--expect-baseline-failure")
        if args.unsupported_contract:
            execution.append("--unsupported-contract")
        if args.expect_unsupported_counterexample:
            execution.append("--expect-unsupported-counterexample")
        if args.batch:
            execution.append("--batch")
        if args.h2c_bundle:
            execution.append("--h2c-bundle")
        if args.submit_flush_witness:
            execution.append("--submit-flush-witness")
        if args.require_submit_flush:
            execution.append("--require-submit-flush")
        run = subprocess.run(execution, text=True, capture_output=True, check=False)
        print(run.stdout + run.stderr, end="")
        if args.output_dir:
            (args.output_dir / "stdout.log").write_text(run.stdout)
            (args.output_dir / "stderr.log").write_text(run.stderr)
            (args.output_dir / "result.json").write_text(json.dumps({
                "schema": "groad-native-independent-ordering-model-v1",
                "source": str(args.source.resolve()),
                "source_sha256": hashlib.sha256(args.source.read_bytes()).hexdigest(),
                "model_sha256": hashlib.sha256((HERE / "test_taau_native_dma_ordering.c").read_bytes()).hexdigest(),
                "compiler_command": command[:-2] + ["-o", "<temporary-binary>"],
                "baseline_expected_failure": args.expect_baseline_failure,
                "contract": "unsupported-acceptance-or-tail" if args.unsupported_contract or args.tail_ns != 40 else
                    "ordered-BAR-flushes-acceptance-and-bounded-RAM-tail",
                "ordered_acceptance_flush_model_enabled": not args.unsupported_contract,
                "unsupported_counterexample_expected": args.expect_unsupported_counterexample,
                "injected_tail_ns": args.tail_ns, "returncode": run.returncode,
                "sanitized": args.sanitize,
                "grouped_submit": args.batch,
                "submit_flush_witness": args.submit_flush_witness,
                "required_submit_flush": args.require_submit_flush,
                "h2c_bundle": args.h2c_bundle,
                "h2c_fallback": args.h2c_fallback,
                "hardware_executed": False,
                "limitation": "Deterministic injected independent channel schedules; no PCIe timing or real-image RAM-ready guarantee.",
            }, indent=2) + "\n")
        raise SystemExit(run.returncode)


if __name__ == "__main__":
    main()
