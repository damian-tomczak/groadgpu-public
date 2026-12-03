#!/usr/bin/env python3
"""Exercise build acceptance and MCS failure paths without FPGA tools.

MCS runs in a temporary repository with recording stubs. Bitstream tests
execute only the actual post-build shell block, with a recovery stub, so
project generation, synthesis and implementation cannot run.
"""

import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parent
PROJECT_NAME = "ku5p_xdma_ddr4_linux"


class BuildGuards(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="verilog build guards ")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.fixture_scripts = self.root / "scripts"
        self.fixture_scripts.mkdir()
        self.project = self.root / "project"
        self.run = self.project / (PROJECT_NAME + ".runs") / "impl_1"
        self.run.mkdir(parents=True)
        self.bit = self.run / "design_1_wrapper.bit"
        self.dcp = self.run / "design_1_wrapper_routed.dcp"
        self.report = self.run / "design_1_wrapper_timing_summary_routed.rpt"
        self.calls = self.root / "calls"
        self.vivado = self.root / "vendor" / "bin" / "vivado"
        self.vivado.parent.mkdir(parents=True)
        self.vivado.write_text(
            '#!/bin/bash\nprintf "vivado:%s\\n" "${LD_LIBRARY_PATH:-}" >> "$TEST_CALLS"\nexit 93\n'
        )
        self.vivado.chmod(0o755)
        self.env = dict(os.environ)
        for name in ("GROAD_BUILD_LIMITED", "FORCE_MCS", "ALLOW_TIMING_FAIL", "LD_LIBRARY_PATH"):
            self.env.pop(name, None)
        self.env.update(VIVADO=str(self.vivado), TEST_CALLS=str(self.calls))
        shutil.copyfile(SCRIPTS / "build_mcs.sh", self.fixture_scripts / "build_mcs.sh")
        (self.fixture_scripts / "limit_build_resources.sh").write_text(
            '#!/bin/bash\nprintf "limit:%s\\n" "$*" >> "$TEST_CALLS"\n'
            'if [[ "$1" == --check-only ]]; then exit 0; fi\n'
            'export GROAD_BUILD_LIMITED=1\nexec "$@"\n'
        )
        # A regression to the old implicit BIT fallback must fail in this stub.
        (self.fixture_scripts / "build_bitstream.sh").write_text(
            '#!/bin/bash\necho forbidden-build >> "$TEST_CALLS"\nexit 92\n'
        )
        (self.fixture_scripts / "build_bitstream.sh").chmod(0o755)

    def run_mcs(self):
        return subprocess.run(
            ["bash", str(self.fixture_scripts / "build_mcs.sh"), str(self.project)],
            env=self.env, capture_output=True, text=True, check=False,
        )

    def project_file(self):
        (self.project / (PROJECT_NAME + ".xpr")).write_text("fixture\n")

    def test_mcs_missing_project_never_launches_tools(self):
        result = self.run_mcs()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Project not found:", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_mcs_missing_bit_never_launches_tools(self):
        self.project_file()
        result = self.run_mcs()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Bitstream not found:", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_make_freshness_and_mcs_never_build_a_missing_bit(self):
        shutil.copyfile(SCRIPTS.parent / "Makefile", self.root / "Makefile")
        for suffix, directory in (("", "standard"), ("-fury", "fury"),
                                  ("-debug", "debug")):
            targets = ("check-bitstream" + suffix + "-fresh", "mcs" + suffix,
                       directory + "/mcs/design_1_wrapper.mcs")
            for target in targets:
                with self.subTest(target=target):
                    result = subprocess.run(
                        ["make", "--no-print-directory", target,
                         "PROJECT_DIR=standard", "FURY_PROJECT_DIR=fury",
                         "DEBUG_PROJECT_DIR=debug", "VIVADO=./vendor/bin/vivado"],
                        cwd=self.root, env=dict(self.env, MAKEFLAGS=""),
                        capture_output=True, text=True, check=False,
                    )
                    self.assertNotEqual(result.returncode, 0)
                    self.assertRegex(result.stderr, r"Missing (?:Fury |debug )?bitstream:")
                    self.assertFalse(self.calls.exists())

    def test_mcs_current_output_never_launches_tools(self):
        self.project_file()
        self.bit.write_text("fixture bit\n")
        mcs = self.project / "mcs" / "design_1_wrapper.mcs"
        mcs.parent.mkdir()
        mcs.write_text("fixture mcs\n")
        os.utime(self.bit, (1000, 1000))
        os.utime(mcs, (2000, 2000))
        result = self.run_mcs()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("MCS is up to date:", result.stdout)
        self.assertFalse(self.calls.exists())

    def test_mcs_tool_is_reached_only_inside_resource_wrapper(self):
        self.project_file()
        self.bit.write_text("fixture bit\n")
        runtime = self.root / "vendor" / "lib" / "lnx64.o" / "Ubuntu" / "24"
        runtime.mkdir(parents=True)
        (runtime / "libncurses.so.5").touch()
        result = self.run_mcs()
        self.assertEqual(result.returncode, 93, result.stderr)
        calls = self.calls.read_text().splitlines()
        self.assertTrue(calls[0].startswith("limit:bash "), calls)
        self.assertEqual(calls[1], "limit:--check-only")
        self.assertTrue(calls[2].startswith("vivado:"), calls)
        runtime_paths = calls[2].removeprefix("vivado:").split(":")
        self.assertIn(runtime, [Path(p).resolve() for p in runtime_paths])
        self.assertEqual(len(calls), 3)

    def run_acceptance(self, recovery="clean"):
        source = (SCRIPTS / "build_bitstream.sh").read_text()
        predicate = re.search(r"^timing_report_is_clean\(\) \{.*?^\}", source, re.M | re.S)
        self.assertIsNotNone(predicate)
        marker = '\nif [[ -f "${bit_file}" ]]; then\n'
        self.assertEqual(source.count(marker), 1)
        tail = source.split(marker, 1)[1]
        variables = {
            "bit_file": self.bit,
            "routed_checkpoint": self.dcp,
            "timing_summary": self.report,
            "run_dir": self.run,
            "repo_dir": self.root,
            "vivado": "stub_recovery",
            "effective_impl_mode": "normal",
            "incremental": "0",
            "incremental_checkpoint": "",
            "incremental_dir": self.project / "incremental",
            "incremental_ok_file": self.project / "incremental" / "reference.ok",
            "fast_update_ref": "0",
            "impl_run_log": self.run / "runme.log",
            "raster_version": "fixture",
            "topology_version": "fixture",
            "recovery_result": recovery,
        }
        shell = "set -euo pipefail\n" + "\n".join(
            key + "=" + shlex.quote(str(value)) for key, value in variables.items()
        )
        shell += "\n" + predicate.group(0) + "\n" + r'''
stub_recovery() {
    echo recovery >> "$TEST_CALLS"
    if [[ "$recovery_result" == fail ]]; then return 1; fi
    printf 'recovered checkpoint\n' > "$recovered_checkpoint"
    printf 'recovered bit\n' > "$recovered_bit"
    if [[ "$recovery_result" == rejected ]]; then
        echo 'Timing constraints are not met.' > "$timing_recovery_dir/recovered_timing_summary.rpt"
    else
        echo 'All user specified timing constraints are met.' > "$timing_recovery_dir/recovered_timing_summary.rpt"
    fi
}
'''
        shell += marker + tail
        return subprocess.run(["bash", "-c", shell], env=self.env,
                              capture_output=True, text=True, check=False)

    def assert_not_accepted(self, result):
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Bitstream generated:", result.stdout)
        self.assertFalse((self.project / "incremental").exists())

    def test_missing_bit_is_rejected(self):
        result = self.run_acceptance()
        self.assert_not_accepted(result)
        self.assertFalse(self.calls.exists())

    def test_missing_routed_checkpoint_is_rejected(self):
        self.bit.write_text("fixture bit\n")
        self.report.write_text("All user specified timing constraints are met.\n")
        result = self.run_acceptance()
        self.assert_not_accepted(result)
        self.assertIn("routed checkpoint was not found", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_recovery_success_cannot_override_rejected_final_report(self):
        self.bit.write_text("fixture bit\n")
        self.dcp.write_text("fixture checkpoint\n")
        self.report.write_text("Timing constraints are not met.\n")
        result = self.run_acceptance(recovery="rejected")
        self.assert_not_accepted(result)
        self.assertIn("without clean routed timing", result.stderr)
        self.assertEqual(self.calls.read_text(), "recovery\n")

    def test_failed_recovery_retains_only_diagnostic_bit(self):
        self.bit.write_text("fixture bit\n")
        self.dcp.write_text("fixture checkpoint\n")
        self.report.write_text("Timing constraints are not met.\n")
        result = self.run_acceptance(recovery="fail")
        self.assert_not_accepted(result)
        self.assertFalse(self.bit.exists())
        self.assertTrue(self.bit.with_suffix(".timing_failed.bit").exists())

    def test_clean_recovery_accepts_and_updates_reference(self):
        self.bit.write_text("fixture bit\n")
        self.dcp.write_text("fixture checkpoint\n")
        self.report.write_text("Timing constraints are not met.\n")
        result = self.run_acceptance()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Bitstream generated:", result.stdout)
        self.assertEqual((self.project / "incremental" / "design_1_wrapper_routed_ref.dcp").read_text(),
                         "recovered checkpoint\n")

    def test_project_check_applies_parent_and_child_limits(self):
        # Tcl interpreter only; every Vivado command is replaced by a stub.
        harness = r'''
set params [dict create]
set hooks [dict create]
proc set_param {name value} { dict set ::params $name $value }
proc open_project {args} {}
proc update_compile_order {args} {}
proc reset_run {args} {}
proc get_runs {args} {
    if {[lindex $args 0] eq "-quiet"} { return {synth_1 gpu_synth_1} }
    return [lindex $args 0]
}
proc set_property {property value run} {
    if {$property ne "STEPS.SYNTH_DESIGN.TCL.PRE"} { error "unexpected property" }
    dict set ::hooks $run $value
}
proc launch_runs {args} { set ::launch $args }
proc wait_on_run {args} {}
proc get_property {property args} {
    if {$property eq "PROGRESS"} { return "100%" }
    return "synth_design Complete!"
}
proc close_project {} {}
set argv [list /fixture/project]
source [file join $env(TEST_SCRIPTS) check_project.tcl]
if {[dict get $params general.maxThreads] != 8 || [dict get $params synth.maxThreads] != 8} {
    error "parent limits absent"
}
foreach run {synth_1 gpu_synth_1} {
    if {[dict get $hooks $run] ne [file join $env(TEST_SCRIPTS) vivado_resource_limits.tcl]} {
        error "child hook absent"
    }
}
if {$launch ne {synth_1 -jobs 1}} { error "unexpected concurrent job count: $launch" }
puts "resource hooks PASS"
'''
        result = subprocess.run(["tclsh"], input=harness,
                                env=dict(self.env, TEST_SCRIPTS=str(SCRIPTS)),
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn("resource hooks PASS", result.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
