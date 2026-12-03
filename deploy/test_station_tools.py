#!/usr/bin/env python3
"""Fixture and process-mock checks for station commands."""

import contextlib
from io import StringIO
import json
import os
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import station_diagnostics as station


ROOT = Path(__file__).resolve().parents[1]


class StationDiagnostics(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        root = Path(self.directory.name)
        self.sysfs = root / "sys"
        self.dev = root / "dev"
        self.dev.mkdir()
        self.patch_root("SYS", self.sysfs)
        self.patch_root("DEV", self.dev)
        self.upstream = self.sysfs / "devices/pci0000:00/0000:00:1c.4"
        self.card = self.create_endpoint("0000:03:00.0", "0x10ee", "groadgpu_ku5p")
        entry = self.sysfs / "class/xdma/xdma2_control"
        entry.mkdir(parents=True)
        (entry / "device").symlink_to(self.card)

    def patch_root(self, name, path):
        replace = patch.object(station, name, path)
        replace.start()
        self.addCleanup(replace.stop)

    def create_endpoint(self, bdf, vendor, driver):
        path = self.upstream / bdf
        path.mkdir(parents=True)
        (path / "vendor").write_text(vendor)
        (path / "driver").symlink_to(self.sysfs / "bus/pci/drivers" / driver)
        public = self.sysfs / "bus/pci/devices"
        public.mkdir(parents=True, exist_ok=True)
        (public / bdf).symlink_to(path)
        return path

    def args(self, action):
        return SimpleNamespace(action=action, pci_bdf=None, device=None, user_bar=None,
                               render_node=None, with_dma=False, ddr_addr=None, size=4096,
                               timeout=15, dma_exec="xdma_linux_test", drm_exec="groad_drm_info")

    def test_device_selection_and_mismatch(self):
        self.assertEqual(station.endpoint(None, None, None), self.card)
        self.assertEqual(station.endpoint(self.card.name, self.dev / "xdma2", None), self.card)
        another = self.create_endpoint("0000:03:00.1", "0x10ee", "xdma")
        with self.assertRaisesRegex(ValueError, "different devices"):
            station.endpoint(another.name, self.dev / "xdma2", None)
        with self.assertRaisesRegex(ValueError, "Set PCI_BDF"):
            station.endpoint(None, None, None)

    def test_pcie_report_uses_endpoint_and_upstream_without_dma(self):
        with patch.object(station.shutil, "which", return_value="/mock/lspci"), \
                patch.object(station, "command", return_value=0) as call, \
                patch.object(station, "h2c_snapshot"), \
                patch.object(station, "dma_test") as dma, \
                contextlib.redirect_stdout(StringIO()):
            self.assertEqual(station.run(self.args("diagnose-pcie-requester")), 0)
        self.assertEqual([entry.args[0][-1] for entry in call.call_args_list],
                         [self.card.name, self.upstream.name])
        dma.assert_not_called()

    def test_axi_wrap_and_dma_validation(self):
        self.assertEqual(station.delta_axi({"ddr.aw_count": 0xFFFFFFFF, "ddr.sticky": 0},
                                           {"ddr.aw_count": 2, "ddr.sticky": 1}),
                         {"ddr.aw_count": 3})
        args = self.args("test-xdma")
        with patch.object(station, "dma_test") as dma:
            for bad_addr in (None, 0x7FFFFFFF, 0xFFFFFF00):
                args.ddr_addr = bad_addr
                with self.assertRaises(ValueError):
                    station.run(args)
        dma.assert_not_called()

    def test_failed_transfer_preserves_pci_after_snapshot(self):
        args = self.args("diagnose-pcie-requester")
        args.with_dma = True
        args.ddr_addr = 0x80000000
        with patch.object(station, "pci_snapshot") as snapshot, \
                patch.object(station, "inventory"), patch.object(station, "h2c_snapshot"), \
                patch.object(station, "verify_node"), \
                patch.object(station, "command", side_effect=subprocess.TimeoutExpired("xdma", 15)), \
                contextlib.redirect_stdout(StringIO()), contextlib.redirect_stderr(StringIO()):
            self.assertEqual(station.run(args), 124)
        self.assertEqual(snapshot.call_count, 2)


class StationMake(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.work = Path(self.directory.name)
        self.apps = self.work / "test apps"
        self.apps.mkdir()
        self.logs = self.work / "test logs"
        self.asset = self.work / "an asset"
        self.asset.write_text("test")
        self.launches = self.work / "launches.jsonl"
        for app in ("tyr-glquake", "xdma_wayland_cube", "xdma_wayland_textured_cube",
                    "xdma_wayland_model", "xdma_wayland_model_software"):
            path = self.apps / app
            path.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys\n"
                "with open(os.environ['LAUNCHES'], 'a') as log:\n"
                "    env = {key: value for key, value in os.environ.items() if key.startswith('GROAD_')}\n"
                "    log.write(json.dumps({'args': sys.argv, 'env': env}) + '\\n')\n"
                "if not os.environ.get('NO_SUMMARY'):\n"
                "    print('FPS summary: mode=mock frames=7 elapsed=0.1 s fps=70.0')\n"
            )
            path.chmod(0o755)

    def make(self, target, *flags, no_summary=False):
        env = dict(os.environ, LAUNCHES=str(self.launches), MAKEFLAGS="", MFLAGS="")
        if no_summary:
            env["NO_SUMMARY"] = "1"
        return subprocess.run(
            ["make", "--no-print-directory", "-f", str(ROOT / "deploy/Makefile"),
             target, "-o", "require-drm", "-o", "require-quake-data", "FPS_FRAMES=7",
             f"LOG_DIR={self.logs}", f"GROADGPU_APPS_DIR={self.apps}",
             f"QUAKE_BENCH_BIN={self.apps / 'tyr-glquake'}",
             f"MODEL_FILE={self.asset}", f"TEXTURE_FILE={self.asset}", *flags],
            cwd=self.work, env=env, text=True, capture_output=True, timeout=15,
        )

    def test_all_benchmarks_use_bounded_runs_and_unique_logs(self):
        for target in ("quake-fpga-fps", "cube-fpga-fps", "textured-cube-fpga-fps",
                       "textured-cube-fpga-fps-mips", "model-fpga-fps", "model-software-fps"):
            result = self.make(target)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = [json.loads(line) for line in self.launches.read_text().splitlines()]
        self.assertEqual(len(calls), 8)
        self.assertEqual(calls[0]["env"]["GROAD_BENCHMARK_FRAMES"], "7")
        self.assertEqual(calls[0]["env"]["GROAD_BENCHMARK_SKIP_FRAMES"], "120")
        self.assertTrue(all(call["args"][-2:] == ["--benchmark-frames", "7"] for call in calls[1:]))
        self.assertEqual([call["env"]["GROAD_TEXTURE_FORCE_MIP"] for call in calls[3:6]], ["0", "1", "2"])
        self.assertEqual(len(list(self.logs.glob("*.log"))), 8)

    def test_benchmark_rejects_invalid_or_incomplete_runs(self):
        result = self.make("cube-fpga-fps", "FPS_FRAMES=0")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.launches.exists())
        result = self.make("quake-fpga-fps", "QUAKE_FPS_SKIP_FRAMES=-1")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.launches.exists())
        result = self.make("cube-fpga-fps", no_summary=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Missing FPS summary", result.stderr)

    def test_xdma_sizes_and_missing_range(self):
        for target, size in (("test-xdma-small", 4096), ("test-xdma-medium", 1048576),
                             ("test-xdma-large", 67108864)):
            result = self.make(target, "-n", "DDR_ADDR=0x80000000")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(f'--ddr-addr "0x80000000" --size "{size}"', result.stdout)
        result = self.make("test-xdma", "DDR_ADDR=")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Set DDR_ADDR", result.stdout)


if __name__ == "__main__":
    unittest.main()
