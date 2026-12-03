#!/usr/bin/env python3
"""End-to-end regressions for headless color/depth and preserved provenance."""
import hashlib
import json
import os
from pathlib import Path
import resource
import signal
import struct
import subprocess
import sys
import tempfile
import unittest

HOST = Path(__file__).resolve().parent
EXPORTER = HOST / "build/groad_trace_export"
FIXTURE = HOST / "build/test_trace_export_fixture"
WRAPPER = HOST.parents[1] / "upscaler/tools/export_trace.py"


class ExportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="groad-export-tests-")
        cls.root = Path(cls.temp.name)
        cls.fixture = cls.root / "fixture"
        subprocess.run([str(FIXTURE), str(cls.fixture), "--many-draws"], check=True)
        cls.trace = cls.fixture / "scene.gtrace"
        cls.original = cls.trace.read_bytes()

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def setUp(self):
        self.out = self.root / self._testMethodName

    def direct(self, *options, success=True, output=None, trace=None):
        env = dict(os.environ, WAYLAND_DISPLAY="nonexistent", DISPLAY="nonexistent",
                   GROAD_RENDER_SCALE="2", GROAD_BACKEND="fpga")
        result = subprocess.run([str(EXPORTER), "--trace", str(trace or self.trace),
                                 "--output-dir", str(output or self.out), *options],
                                env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result

    def wrap(self, *options, success=True, output=None, trace=None):
        result = subprocess.run([sys.executable, "-B", str(WRAPPER),
                                 "--trace", str(trace or self.trace),
                                 "--output-dir", str(output or self.out), *options],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        if not success and not (output or self.out).exists():
            return result
        if not success:
            self.assertFalse(((output or self.out) / "manifest.json").exists())
        return result

    def metadata(self, **changes):
        header = struct.unpack_from("<6I", self.original)
        data = {"schema": "groad-quake-taau-input-v1", "trace": "scene.gtrace",
                "trace_scope": "complete_frame", "width": header[4], "height": header[5],
                "frame_id": 42, "pre_hud_draw_count": 1, "current_camera": {"frame_id": 42}}
        data.update(changes)
        path = self.fixture / (self._testMethodName + ".json")
        path.write_text(json.dumps(data))
        return path

    def test_full_frame_matches_existing_renderer(self):
        self.direct()
        actual = (self.out / "color.xrgb8888").read_bytes()
        expected = (self.fixture / "full.xrgb8888").read_bytes()
        self.assertEqual(actual, expected)  # Every pixel, including padding-free rows.
        scene = json.loads((self.out / "scene.json").read_text())
        self.assertEqual(len(actual), scene["width"] * scene["height"] * 4)
        self.assertEqual(scene["render_scale"], 1)
        self.assertFalse(scene["hardware_execution_verified"])
        self.assertFalse(scene["temporal_inputs_valid"])
        depth = (self.out / "depth.s32").read_bytes()
        self.assertEqual(depth, (self.fixture / "full.depth.s32").read_bytes())
        values = struct.unpack("<" + "i" * (len(depth) // 4), depth)
        self.assertIn(0x7fffffff, values)
        self.assertTrue(any(0 <= z < (1 << 24) for z in values))

    def test_prefix_excludes_hud_without_changing_input(self):
        self.direct("--draw-limit", "1")
        self.assertEqual((self.out / "color.xrgb8888").read_bytes(),
                         (self.fixture / "prefix.xrgb8888").read_bytes())
        self.assertEqual((self.out / "depth.s32").read_bytes(),
                         (self.fixture / "prefix.depth.s32").read_bytes())
        self.assertNotEqual((self.out / "color.xrgb8888").read_bytes(),
                            (self.fixture / "full.xrgb8888").read_bytes())
        self.assertEqual(self.trace.read_bytes(), self.original)

    def test_zero_draws_export_clear_depth(self):
        self.direct("--draw-limit", "0")
        depth = (self.out / "depth.s32").read_bytes()
        self.assertTrue(depth)
        self.assertEqual(depth, b"\xff\xff\xff\x7f" * (len(depth) // 4))

    def test_no_overwrite(self):
        self.direct()
        before = {p.name: p.read_bytes() for p in self.out.iterdir()}
        self.direct(success=False)
        self.assertEqual(before, {p.name: p.read_bytes() for p in self.out.iterdir()})

    def test_out_of_range_prefix(self):
        self.direct("--draw-limit", "4294967295", success=False)
        self.assertFalse((self.out / "scene.json").exists())

    def test_bad_draw_argument(self):
        for text in ("-1", "1x", "4294967296", "", "+1"):
            with self.subTest(text=text):
                self.direct("--draw-limit", text, success=False, output=self.out / "invalid")

    def test_reject_scaled_export(self):
        self.direct("--render-scale", "2", success=False)

    def test_truncated_trace(self):
        bad = self.root / "truncated.gtrace"
        bad.write_bytes(self.original[:-1])
        self.wrap(trace=bad, success=False)

    def test_corrupt_body(self):
        bad = self.root / "corrupt.gtrace"
        data = bytearray(self.original)
        data[-1] ^= 1
        bad.write_bytes(data)
        self.direct(trace=bad, success=False)

    def test_oversized_dimensions(self):
        bad = self.root / "oversize.gtrace"
        data = bytearray(self.original)
        struct.pack_into("<II", data, 16, 8193, 1)
        bad.write_bytes(data)
        self.direct(trace=bad, success=False)

    def test_failed_payload_write_never_completes(self):
        def small_file_limit():
            resource.setrlimit(resource.RLIMIT_FSIZE, (1024, 1024))
            signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        result = subprocess.run([str(EXPORTER), "--trace", str(self.trace),
                                 "--output-dir", str(self.out)],
                                capture_output=True, preexec_fn=small_file_limit)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.out.exists())
        self.assertFalse((self.out / "scene.json").exists())

    def test_manifest_hashes_and_preserved_input(self):
        self.wrap()
        result = json.loads((self.out / "manifest.json").read_text())
        self.assertTrue(result["complete"])
        self.assertEqual(result["source"], "headless-software-replay")
        self.assertFalse(result["hardware_execution_verified"])
        self.assertFalse(result["temporal_inputs_valid"])
        self.assertTrue(result["depth_available"])
        self.assertIsNone(result["frame_id"])
        self.assertEqual((self.out / "inputs/trace.gtrace").read_bytes(), self.original)
        self.assertEqual(result["trace"]["sha256"], hashlib.sha256(self.original).hexdigest())
        for entry in [*result["planes"].values(), result["scene"]]:
            payload = (self.out / entry["path"]).read_bytes()
            self.assertEqual(len(payload), entry["bytes"])
            self.assertEqual(hashlib.sha256(payload).hexdigest(), entry["sha256"])

    def test_large_scene_manifest(self):
        self.wrap(trace=self.fixture / "many.gtrace")
        scene_path = self.out / "planes/scene.json"
        self.assertGreater(scene_path.stat().st_size, 1024 * 1024)
        scene = json.loads(scene_path.read_text())
        self.assertEqual(scene["rendered_draw_count"], 5000)
        self.assertEqual(len(scene["draws"]), 5000)
        self.assertTrue(json.loads((self.out / "manifest.json").read_text())["complete"])

    def test_pre_hud_sidecar(self):
        path = self.metadata()
        self.wrap("--pre-hud", "--metadata", str(path))
        manifest = json.loads((self.out / "manifest.json").read_text())
        self.assertEqual(manifest["scope"], "pre-hud")
        self.assertEqual(manifest["frame_id"], 42)
        self.assertEqual((self.out / "inputs/camera.json").read_bytes(), path.read_bytes())
        self.assertEqual((self.out / "planes/color.xrgb8888").read_bytes(),
                         (self.fixture / "prefix.xrgb8888").read_bytes())

    def test_pre_hud_requires_metadata(self):
        self.wrap("--pre-hud", success=False)

    def test_metadata_trace_mismatch(self):
        path = self.metadata(trace="different.gtrace")
        self.wrap("--metadata", str(path), success=False)

    def test_metadata_dimension_mismatch(self):
        path = self.metadata(width=1)
        self.wrap("--metadata", str(path), success=False)

    def test_metadata_frame_id_mismatch(self):
        path = self.metadata(current_camera={"frame_id": 41})
        self.wrap("--metadata", str(path), success=False)

    def test_metadata_boundary_outside_full_trace(self):
        path = self.metadata(pre_hud_draw_count=4294967295)
        self.wrap("--metadata", str(path), success=False)

    def test_metadata_invalid_numbers(self):
        path = self.metadata(value=float("nan"))
        self.wrap("--metadata", str(path), success=False)

    def test_wrapper_existing_directory_untouched(self):
        self.out.mkdir()
        (self.out / "keep").write_text("preserved")
        self.wrap(success=False)
        self.assertEqual(sorted(p.name for p in self.out.iterdir()), ["keep"])
        self.assertEqual((self.out / "keep").read_text(), "preserved")


if __name__ == "__main__":
    unittest.main()
