#!/usr/bin/env python3
"""Check profile selection without launching Vivado or touching hardware."""
import pathlib
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class ClockProfiles(unittest.TestCase):
    def dry_run(self, target):
        return subprocess.check_output(
            ["make", "--no-print-directory", "-n", target],
            cwd=ROOT, text=True,
        )

    def test_debug_is_explicit_fury_in_separate_directory(self):
        result = self.dry_run("bitstream-debug")
        for token in ("RASTER_ARCHITECTURE=fury", "GPU_CLOCK_MHZ=100.000",
                      "TMU_CLOCK_MHZ=120.000", "ku5p_xdma_ddr4_linux_debug",
                      "CORRUPTION_DIAGNOSTICS=1"):
            self.assertIn(token, result)
        self.assertNotIn("--fast", result)
        self.assertNotIn("--incremental", result)

    def test_fury_and_ooc_keep_explicit_architecture(self):
        for target in ("bitstream-fury", "place-fury"):
            result = self.dry_run(target)
            self.assertIn("RASTER_ARCHITECTURE=fury", result)
            self.assertIn("GPU_CLOCK_MHZ=400.000", result)
            self.assertIn("TMU_CLOCK_MHZ=480.000", result)
            self.assertIn("CORRUPTION_DIAGNOSTICS=0", result)
        self.assertIn("480.000 fury 0", self.dry_run("project-fury"))
        self.assertIn("2.500 2.083 1 fury", self.dry_run("timing-fury"))

    def test_standard_is_not_debug(self):
        result = self.dry_run("bitstream")
        self.assertNotIn("RASTER_ARCHITECTURE=fury", result)
        self.assertNotIn("linux_debug", result)

    def test_debug_configuration_is_validated_before_build(self):
        import os
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            stub = pathlib.Path(directory) / "vivado-stub"
            stub.write_text('#!/bin/sh\nprintf "VIVADO_STUB %s\\n" "$*"\nexit 73\n')
            stub.chmod(0o755)
            for gpu, tmu, architecture, probes, valid in (
                    ("400.000", "480.000", "fury", "0", True),
                    ("100.000", "120.000", "fury", "1", True),
                    ("100.000", "120.000", "fury", "0", True),
                    ("400.000", "480.000", "fury", "1", False),
                    ("100.000", "480.000", "fury", "1", False),
                    ("100.000", "120.000", "standard", "1", False),
                    ("100.000", "120.000", "fury", "2", False)):
                with self.subTest(gpu=gpu, tmu=tmu, architecture=architecture, probes=probes):
                    result = subprocess.run(
                        ["bash", str(ROOT / "scripts/build_bitstream.sh"), directory],
                        cwd=ROOT, capture_output=True, text=True, timeout=10,
                        env=dict(os.environ, VIVADO=str(stub),
                                 GPU_CLOCK_MHZ=gpu, TMU_CLOCK_MHZ=tmu,
                                 RASTER_ARCHITECTURE=architecture,
                                 CORRUPTION_DIAGNOSTICS=probes),
                    )
                    self.assertEqual(result.returncode, 73 if valid else 2,
                                     result.stdout + result.stderr)
                    self.assertEqual("VIVADO_STUB" in result.stdout, valid)
                    if valid:
                        self.assertIn(f"{gpu} {tmu} {architecture} {probes}", result.stdout)

                    # Execute the real Tcl argument validation, stopping at the
                    # first Vivado command; no synthesis/project is performed.
                    script = (
                        "proc create_project {args} {puts PROFILE_VALID; exit 0}\n"
                        f"set argv [list {{{directory}}} {gpu} {tmu} {architecture} {probes}]\n"
                        f"if {{[catch {{source {{{ROOT / 'scripts/create_project.tcl'}}}}} message]}} "
                        "{puts stderr $message; exit 2}\n"
                    )
                    result = subprocess.run(
                        ["tclsh"], input=script, cwd=ROOT,
                        capture_output=True, text=True, timeout=10,
                    )
                    self.assertEqual(result.returncode, 0 if valid else 2,
                                     result.stdout + result.stderr)
                    self.assertEqual("PROFILE_VALID" in result.stdout, valid)

    def test_sync_script_syntax(self):
        result = subprocess.run(
            ["bash", "-n", str(ROOT / "scripts/prepare_diagnostic_payload.sh")],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")

    def test_sync_profile_validation(self):
        import os
        import tempfile
        debug = "gpu_mhz=100.000;tmu_mhz=120.000;architecture=fury;corruption_debug=1"
        missing_mcs = "Missing MCS file for diagnostic packaging:"
        rejected = "Refusing to sync a non-100/120 Fury project as debug."
        cases = (
            ("debug", debug, missing_mcs),
            ("debug", None, rejected),
            ("debug", debug.replace("100.000", "400.000"), rejected),
            ("debug", debug.replace("120.000", "480.000"), rejected),
            ("debug", debug.replace("fury", "standard"), rejected),
            ("debug", debug.replace("corruption_debug=1", "corruption_debug=0"), rejected),
            ("debug", debug.replace(";corruption_debug=1", ""), rejected),
            ("standard", None, missing_mcs),
            ("fury", None, missing_mcs),
            ("invalid", None, "Unsupported FLASH_PROFILE: invalid"),
        )
        with tempfile.TemporaryDirectory() as directory:
            project = pathlib.Path(directory)
            marker = project / ".ku5p_clock_profile"
            for profile, clocks, expected in cases:
                with self.subTest(profile=profile, clocks=clocks):
                    marker.unlink(missing_ok=True)
                    if clocks is not None:
                        marker.write_text(clocks + "\n")
                    # Missing MCS stops the real script before builds or copies.
                    result = subprocess.run(
                        ["bash", str(ROOT / "scripts/prepare_diagnostic_payload.sh")],
                        cwd=ROOT, capture_output=True, text=True, timeout=10,
                        env=dict(os.environ, FLASH_PROFILE=profile,
                                 PROJECT_DIR=directory,
                                 MCS_FILE=str(project / "missing.mcs"),
                                 DIAGNOSTIC_PAYLOAD_DIR=str(project / "payload")),
                    )
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn(expected, result.stderr)
                    self.assertEqual(result.stdout, "")
                    self.assertFalse((project / "payload").exists())

    def test_flash_debug_rejects_unlabelled_payload(self):
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(
                ["make", "-f", str(ROOT / "deploy/Makefile"), "flash-debug"],
                cwd=directory, capture_output=True, text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Expected Fury debug 100/120", result.stderr)

    def test_kmd_header_in_deployed_source_layout(self):
        import shutil
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            host = root / "source/host/linux"
            caps = root / "source/dma_ip_drivers/XDMA/linux-kernel/xdma"
            host.mkdir(parents=True)
            caps.mkdir(parents=True)
            for name in ("Makefile", "test_raster_caps.c"):
                shutil.copy2(ROOT / "host/linux" / name, host / name)
            shutil.copy2(
                ROOT / "third_party/dma_ip_drivers/XDMA/linux-kernel/xdma/groad_raster_caps.h",
                caps / "groad_raster_caps.h",
            )
            result = subprocess.run(
                ["make", "test-raster-caps"], cwd=host,
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS clock metadata", result.stdout)

    def test_flash_debug_checks_profile_and_image_hash(self):
        import hashlib
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            flash = pathlib.Path(directory) / "flash"
            flash.mkdir()
            image = b"debug image fixture, not a bitstream"
            (flash / "design_1_wrapper.mcs").write_bytes(image)
            programmer = flash / "program_flash.sh"
            programmer.write_text("#!/bin/sh\necho FLASH_STUB_ONLY\n")
            programmer.chmod(0o755)
            sha = hashlib.sha256(image).hexdigest()
            for profile, gpu, diagnostics, checksum, expected_ok in (
                    ("debug", "100.000", 1, sha, True),
                    ("debug", "100.000", 0, sha, False),
                    ("fury", "100.000", 1, sha, False),
                    ("debug", "400.000", 1, sha, False),
                    ("debug", "100.000", 1, "0" * 64, False)):
                (flash / "image-profile").write_text(
                    f"profile={profile}\nsha256={checksum}\n"
                    f"clock_profile=gpu_mhz={gpu};tmu_mhz=120.000;architecture=fury"
                    f";corruption_debug={diagnostics}\n"
                )
                result = subprocess.run(
                    ["make", "-f", str(ROOT / "deploy/Makefile"), "flash-debug"],
                    cwd=directory, capture_output=True, text=True,
                )
                self.assertEqual(result.returncode == 0, expected_ok,
                                 result.stdout + result.stderr)
                self.assertEqual("FLASH_STUB_ONLY" in result.stdout, expected_ok)


if __name__ == "__main__":
    unittest.main()
