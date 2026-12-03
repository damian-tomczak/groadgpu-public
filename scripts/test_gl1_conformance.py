#!/usr/bin/env python3
"""Runner regressions using fake binaries; never access FPGA or a display."""

import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

import run_piglit_gl10 as gl10


MODULE = Path(__file__).with_name("gl1_conformance.py")
spec = importlib.util.spec_from_file_location("gl1_conformance", MODULE)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


def write_ppm(path, pixels, width=2, height=1):
    Path(path).write_bytes(f"P6\n{width} {height}\n255\n".encode() + bytes(pixels))


class ResultProtocolTests(unittest.TestCase):
    def parse(self, text, rc=0, suite="own", **extra):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "stdout"
            path.write_text(text)
            return runner.parse_result({"stdout": str(path), "returncode": rc, **extra},
                                       "triangle", "software", suite)

    def own_marker(self, **changes):
        return "GL1_RESULT " + json.dumps({"name": "triangle", "backend": "software",
                                          "status": "PASS", "detail": "ok", **changes})

    def test_valid_statuses_require_matching_exit_codes(self):
        for status, rc in runner.EXIT_CODES.items():
            with self.subTest(status=status):
                result = self.parse(self.own_marker(status=status), rc)
                self.assertEqual(result["status"], status)

    def test_unsupported_is_not_pass(self):
        self.assertEqual(self.parse(self.own_marker(status="UNSUPPORTED"), 77)["status"],
                         "UNSUPPORTED")
        self.assertEqual(self.parse(self.own_marker(status="UNSUPPORTED"), 0)["status"],
                         "ERROR")

    def test_missing_duplicate_malformed_and_wrong_identity_are_errors(self):
        values = ("", "noise", "GL1_RESULT {broken", self.own_marker() + "\n" + self.own_marker(),
                  self.own_marker(name="other"), self.own_marker(backend="fpga"),
                  self.own_marker(status="skip"), self.own_marker(detail={}), "GL1_RESULT []")
        for text in values:
            with self.subTest(text=text):
                self.assertEqual(self.parse(text)["status"], "ERROR")

    def test_nonzero_exit_cannot_claim_pass(self):
        for rc in (1, 2, -11, 77):
            with self.subTest(rc=rc):
                self.assertEqual(self.parse(self.own_marker(), rc)["status"], "ERROR")

    def test_timeout_cannot_claim_pass(self):
        self.assertEqual(self.parse(self.own_marker(), error="timed out")["status"], "ERROR")

    def test_piglit_results_parse_python_literal_without_execution(self):
        for word, rc, expected in (("pass", 0, "PASS"), ("fail", 1, "FAIL"),
                                   ("skip", 77, "UNSUPPORTED")):
            self.assertEqual(self.parse("PIGLIT: {'result': '" + word + "'}", rc,
                                        suite="piglit")["status"], expected)
        attack = "PIGLIT: __import__('os').system('false')"
        self.assertEqual(self.parse(attack, suite="piglit")["status"], "ERROR")


class FrameComparisonTests(unittest.TestCase):
    def compare(self, expected, observed):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            write_ppm(root / "reference.ppm", expected)
            write_ppm(root / "actual.ppm", observed)
            result = runner.compare_frames(root / "reference.ppm", root / "actual.ppm",
                                           root / "diff.ppm")
            self.assertTrue((root / "diff.ppm").is_file())
            return result

    def test_whole_frame_last_pixel_is_checked(self):
        result = self.compare([0] * 6, [0, 0, 0, 0, 0, 200])
        self.assertEqual(result["status"], "FAIL")
        self.assertEqual(result["different_pixels"], 1)
        self.assertEqual(result["max_channel_error"], 200)
        self.assertEqual(result["pixels"], 2)

    def test_fixed_tolerance_reports_exact_difference_too(self):
        result = self.compare([0] * 6, [0, 1, 2, 0, 0, 0])
        self.assertEqual(result["status"], "PASS")
        self.assertEqual(result["different_pixels"], 0)
        self.assertEqual(result["exact_different_pixels"], 1)
        self.assertEqual(result["channel_tolerance"], 2)

    def test_whitespace_and_hash_first_pixel_are_not_trimmed(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "a.ppm"
            pixels = bytes([10, 32, 35])
            path.write_bytes(b"P6\n# header\n1 1\n255\n" + pixels)
            self.assertEqual(runner.read_ppm(path), (1, 1, pixels))

    def test_malformed_truncated_and_extra_pixel_data_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "a.ppm"
            for data in (b"P3\n1 1\n255\n0 0 0", b"P6\n1 1\n255\n\0\0",
                         b"P6\n1 1\n255\n\0\0\0\0", b"P6\n0 1\n255\n",
                         b"P6\n1 1\n65535\n123456", b"P6\n# no newline"):
                path.write_bytes(data)
                with self.subTest(data=data), self.assertRaises(ValueError):
                    runner.read_ppm(path)

    def test_different_dimensions_fail_without_cropping(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            write_ppm(root / "a", [0] * 6, width=2, height=1)
            write_ppm(root / "b", [0] * 6, width=1, height=2)
            result = runner.compare_frames(root / "a", root / "b", root / "diff")
            self.assertEqual(result["status"], "FAIL")


class EnvironmentTests(unittest.TestCase):
    def test_diagnostics_overrides_and_display_are_cleared(self):
        source = {"PATH": "/bin", "DISPLAY": ":0", "WAYLAND_DISPLAY": "wayland-0",
                  "GROAD_FRAGMENT_PROBE": "1,1", "GROAD_TEXTURE_FORCE_MIP": "3",
                  "GROAD_TRACE_CAPTURE": "/tmp/capture", "GROAD_DUMP": "all",
                  "GROAD_RENDER_TIMEOUT_MS": "99999999", "GROAD_DRM_RENDER_NODE": "/dev/dri/test",
                  "MESA_GL_VERSION_OVERRIDE": "9.9", "GALLIUM_DRIVER": "zink",
                  "PIGLIT_PLATFORM": "glx"}
        env = runner.isolated_environment("software", source)
        self.assertEqual(env, {"PATH": "/bin", "LC_ALL": "C"})
        fpga = runner.isolated_environment("fpga", source)
        self.assertEqual(fpga["GROAD_DRM_RENDER_NODE"], "/dev/dri/test")
        self.assertNotIn("DISPLAY", fpga)
        mesa = runner.isolated_environment("mesa", source)
        self.assertEqual(mesa["GALLIUM_DRIVER"], "llvmpipe")
        self.assertEqual(mesa["EGL_PLATFORM"], "surfaceless")
        self.assertEqual(mesa["LIBGL_ALWAYS_SOFTWARE"], "1")
        self.assertNotIn("GROAD_DRM_RENDER_NODE", mesa)

    def test_explicit_render_node_takes_precedence(self):
        env = runner.isolated_environment("fpga", {"GROAD_DRM_RENDER_NODE": "old"}, "new")
        self.assertEqual(env["GROAD_DRM_RENDER_NODE"], "new")


class SourcePackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = self.root / "test.c"
        self.source.write_text("/* archived source */\n")
        self.manifest = {
            "schema_version": 1, "created_utc": "2026-10-04T10:00:00+00:00",
            "source_only": True,
            "git": {"head": "a" * 40, "branch": "master",
                    "status_porcelain": " M tests/gl1/gl1_cases.c\n"},
            "files": {"test.c": runner.file_sha256(self.source)}}

    def write_manifest(self):
        path = self.root / "SOURCE.json"
        path.write_text(json.dumps(self.manifest))
        return path

    def metadata(self, backend="software"):
        with mock.patch.object(runner, "ROOT", self.root):
            return runner.snapshot_metadata(self.root / "bin", (backend,),
                                            self.root / "output", 1, None)

    def test_valid_package_checks_bytes_and_preserves_git_without_checkout(self):
        path = self.write_manifest()
        with mock.patch.object(runner.subprocess, "run") as process:
            metadata = self.metadata()
        process.assert_not_called()
        source = metadata["source_package"]
        self.assertEqual(source["status"], "PASS")
        self.assertEqual(source["manifest"], self.manifest)
        self.assertEqual(source["sha256"], runner.file_sha256(path))
        self.assertEqual(source["files"]["test.c"]["actual_sha256"], runner.file_sha256(self.source))
        self.assertEqual(metadata["git_head"], "a" * 40)
        self.assertEqual(metadata["git_branch"], "master")
        self.assertEqual(metadata["git_status"], self.manifest["git"]["status_porcelain"])
        self.assertEqual(metadata["git_identity_origin"], "SOURCE.json")

    def test_git_error_preserves_unavailable_identity_without_parent_checkout(self):
        self.manifest.pop("git")
        self.manifest["git_error"] = "CalledProcessError"
        self.write_manifest()
        with mock.patch.object(runner.subprocess, "run") as process:
            metadata = self.metadata()
        process.assert_not_called()
        self.assertEqual(metadata["source_package"]["status"], "PASS")
        self.assertEqual(metadata["git_error"], "CalledProcessError")
        self.assertNotIn("git_head", metadata)

    def test_no_manifest_retains_repository_git_probe(self):
        with mock.patch.object(runner.subprocess, "run", side_effect=[
                mock.Mock(stdout="b" * 40 + "\n"), mock.Mock(stdout=" M scripts/test.py\n")]) as process:
            metadata = self.metadata()
        self.assertEqual(process.call_count, 2)
        self.assertEqual(metadata["git_head"], "b" * 40)
        self.assertNotIn("source_package", metadata)

    def test_changed_source_is_error_before_device_probe(self):
        self.write_manifest()
        self.source.write_text("/* changed after publication */\n")
        with mock.patch.object(runner, "run_logged") as command:
            metadata = self.metadata("fpga")
        command.assert_not_called()
        source = metadata["source_package"]
        self.assertEqual(source["status"], "ERROR")
        self.assertEqual(source["files"]["test.c"]["actual_sha256"], runner.file_sha256(self.source))
        self.assertIn("mismatch", " ".join(source["errors"]))
        self.assertNotIn("git_head", metadata)

    def test_missing_file_is_reported_without_claiming_actual_hash(self):
        self.write_manifest()
        self.source.unlink()
        source = self.metadata()["source_package"]
        self.assertEqual(source["status"], "ERROR")
        self.assertIn("FileNotFoundError", source["files"]["test.c"]["error"])
        self.assertNotIn("actual_sha256", source["files"]["test.c"])

    def test_escape_path_is_rejected_without_reading_outside_source(self):
        self.manifest["files"] = {"../outside.c": "a" * 64}
        self.write_manifest()
        source = self.metadata()["source_package"]
        self.assertEqual(source["status"], "ERROR")
        self.assertIn("escapes", source["files"]["../outside.c"]["error"])
        self.assertNotIn("actual_sha256", source["files"]["../outside.c"])

    def test_source_symlink_outside_package_is_rejected(self):
        self.source.unlink()
        self.source.symlink_to(self.root.parent / "outside.c")
        self.write_manifest()
        source = self.metadata()["source_package"]
        self.assertEqual(source["status"], "ERROR")
        self.assertIn("escapes", source["files"]["test.c"]["error"])

    def test_all_files_are_checked_even_after_first_failure(self):
        self.manifest["files"] = {"absent.c": "a" * 64,
                                  "test.c": runner.file_sha256(self.source)}
        self.write_manifest()
        source = self.metadata()["source_package"]
        self.assertEqual(source["status"], "ERROR")
        self.assertEqual(source["files"]["absent.c"]["status"], "ERROR")
        self.assertEqual(source["files"]["test.c"]["status"], "PASS")

    def test_bad_schema_git_timestamp_hash_and_json_are_errors(self):
        valid = json.loads(json.dumps(self.manifest))
        mutations = ({"schema_version": True}, {"source_only": False},
                     {"created_utc": "not-a-date"}, {"created_utc": "2026-10-04T10:00:00"},
                     {"git": None, "git_error": "unavailable"},
                     {"git": {"head": "bad", "branch": "master", "status_porcelain": ""}},
                     {"files": {}}, {"files": {"test.c": "bad-hash"}},
                     {"files": {str(self.source): "a" * 64}})
        for mutation in mutations:
            self.manifest = {**valid, **mutation}
            self.write_manifest()
            with self.subTest(mutation=mutation):
                self.assertEqual(self.metadata()["source_package"]["status"], "ERROR")
        (self.root / "SOURCE.json").write_text("{malformed")
        result = self.metadata()["source_package"]
        self.assertEqual(result["status"], "ERROR")
        self.assertIn("sha256", result)


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.bins = self.root / "bin"
        self.bins.mkdir()
        self.manifest = self.root / "manifest.json"
        self.source = self.root / "upstream.c"
        self.source.write_text("/* Original upstream fixture. */\n")
        self.manifest.write_text(json.dumps({"schema_version": 1,
                                            "files": [{"id": "upstream", "path": "upstream.c",
                                                       "sha256": runner.file_sha256(self.source)}]}))
        # No real metadata helper may open any device while testing orchestration.
        self.metadata = mock.patch.object(runner, "snapshot_metadata", return_value={"mock": True})
        self.metadata.start()
        self.addCleanup(self.metadata.stop)
        self.addCleanup(self.temp.cleanup)

    def binary(self, backend, status="PASS", *, name="triangle", pixel=None,
               malformed=False, piglit=False, listed=None, exitcode=None, timeout=False):
        filename = (f"piglit-{name}-{backend}" if piglit else f"groad_gl1_tests_{backend}")
        path = self.bins / filename
        body = [f"#!{sys.executable}", "import json, os, pathlib, sys, time",
                "if '--list' in sys.argv:",
                "    print(" + repr("\n".join(listed if listed is not None else [name])) + ")",
                "    raise SystemExit(0)",
                "out = pathlib.Path(sys.argv[sys.argv.index('--output') + 1])",
                "(out / 'env.json').write_text(json.dumps(dict(os.environ)))"]
        if timeout:
            body += ["time.sleep(3)"]
        if pixel is not None:
            body += ["(out / 'actual.ppm').write_bytes(" +
                     repr(b"P6\n2 1\n255\n" + bytes([0, 0, 0, 0, 0, pixel])) + ")"]
        if malformed:
            body += ["print('not a result')"]
        elif piglit:
            word = {"PASS": "pass", "FAIL": "fail", "UNSUPPORTED": "skip", "ERROR": "error"}[status]
            body += ["print(" + repr("PIGLIT: " + repr({"result": word})) + ")"]
        else:
            body += ["name = sys.argv[sys.argv.index('--case') + 1]",
                     "print('GL1_RESULT ' + json.dumps({'name': name, 'backend': " + repr(backend) +
                     ", 'status': " + repr(status) + ", 'detail': 'fixture'}))"]
        body += [f"raise SystemExit({runner.EXIT_CODES[status] if exitcode is None else exitcode})"]
        path.write_text("\n".join(body) + "\n")
        path.chmod(0o755)
        return path

    def run_main(self, *args):
        output = self.root / "results"
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            rc = runner.main(["--bin-dir", str(self.bins), "--output", str(output),
                              "--suite", "own", "--manifest", str(self.manifest), *args])
        report = json.loads((output / "report.json").read_text()) if (output / "report.json").exists() else None
        return rc, report, output

    def test_software_pass_has_logs_and_precise_counts(self):
        self.binary("software")
        rc, report, output = self.run_main()
        self.assertEqual(rc, 0)
        self.assertEqual(report["counts"], {"PASS": 1, "FAIL": 0, "UNSUPPORTED": 0, "ERROR": 0})
        self.assertTrue((output / "REPORT.md").is_file())
        self.assertTrue((output / "cases/own/triangle/software/stdout.log").is_file())

    def test_compare_only_runs_mesa_and_fpga(self):
        self.binary("mesa", pixel=1)
        self.binary("fpga", pixel=2)
        # If the implementation silently falls back, this tempting binary would
        # PASS too; the report must instead name precisely both required backends.
        self.binary("software", pixel=2)
        rc, report, output = self.run_main("--backend", "compare")
        self.assertEqual(rc, 0)
        case = report["cases"][0]
        self.assertEqual(set(case["backends"]), {"fpga", "mesa"})
        self.assertEqual(case["comparison"]["pixels"], 2)
        self.assertFalse((output / "cases/own/triangle/software").exists())

    def test_compare_mismatch_fails_even_when_both_binaries_pass(self):
        self.binary("mesa", pixel=0)
        self.binary("fpga", pixel=10)
        rc, report, _ = self.run_main("--backend", "compare")
        self.assertEqual(rc, 1)
        self.assertEqual(report["counts"]["FAIL"], 1)
        self.assertEqual(report["cases"][0]["comparison"]["different_pixels"], 1)

    def test_compare_api_case_without_images_retains_test_results(self):
        self.binary("mesa")
        self.binary("fpga")
        rc, report, _ = self.run_main("--backend", "compare")
        self.assertEqual(rc, 0)
        self.assertEqual(report["cases"][0]["comparison"]["status"], "not-applicable")

    def test_failed_render_still_compares_entire_frame(self):
        self.binary("mesa", pixel=0)
        self.binary("fpga", status="FAIL", pixel=10)
        rc, report, output = self.run_main("--backend", "compare")
        self.assertEqual(rc, 1)
        case = report["cases"][0]
        self.assertEqual(case["backends"]["fpga"]["status"], "FAIL")
        self.assertEqual(case["comparison"]["different_pixels"], 1)
        self.assertEqual(case["comparison"]["max_channel_error"], 10)
        self.assertTrue((output / "cases/own/triangle/diff.ppm").exists())

    def test_both_failed_renders_with_equal_images_remain_fail(self):
        self.binary("mesa", status="FAIL", pixel=0)
        self.binary("fpga", status="FAIL", pixel=0)
        rc, report, _ = self.run_main("--backend", "compare")
        self.assertEqual(rc, 1)
        self.assertEqual(report["cases"][0]["comparison"]["status"], "PASS")
        self.assertEqual(report["cases"][0]["status"], "FAIL")

    def test_failed_api_case_without_both_images_remains_fail(self):
        self.binary("mesa")
        self.binary("fpga", status="FAIL")
        rc, report, _ = self.run_main("--backend", "compare")
        self.assertEqual(rc, 1)
        self.assertEqual(report["cases"][0]["comparison"]["status"], "not-applicable")

    def test_failed_render_with_one_missing_image_is_error(self):
        self.binary("mesa", pixel=0)
        self.binary("fpga", status="FAIL")
        rc, report, _ = self.run_main("--backend", "compare")
        self.assertEqual(rc, 2)
        self.assertEqual(report["cases"][0]["backends"]["fpga"]["status"], "FAIL")
        self.assertEqual(report["cases"][0]["comparison"]["status"], "ERROR")

    def test_one_missing_image_is_error(self):
        self.binary("mesa", pixel=0)
        self.binary("fpga")
        rc, report, _ = self.run_main("--backend", "compare")
        self.assertEqual(rc, 2)
        self.assertEqual(report["cases"][0]["comparison"]["status"], "ERROR")

    def test_missing_mesa_binary_never_uses_project_software(self):
        self.binary("fpga", pixel=0)
        self.binary("software", pixel=0)
        rc, report, _ = self.run_main("--backend", "compare")
        self.assertEqual(rc, 2)
        self.assertEqual(report["cases"][0]["backends"]["mesa"]["status"], "ERROR")
        self.assertNotIn("software", report["cases"][0]["backends"])

    def test_missing_all_binaries_is_error_not_empty_pass(self):
        rc, report, _ = self.run_main()
        self.assertEqual(rc, 2)
        self.assertEqual(report["status"], "ERROR")
        self.assertEqual(report["counts"]["PASS"], 0)

    def test_unsupported_preserved_separately(self):
        self.binary("software", status="UNSUPPORTED")
        rc, report, _ = self.run_main()
        self.assertEqual(rc, 77)
        self.assertEqual(report["counts"]["UNSUPPORTED"], 1)
        self.assertEqual(report["counts"]["PASS"], 0)

    def test_malformed_marker_is_error(self):
        self.binary("software", malformed=True)
        rc, report, _ = self.run_main()
        self.assertEqual(rc, 2)
        self.assertEqual(report["counts"]["ERROR"], 1)

    def test_timeout_is_error_and_logs_are_retained(self):
        self.binary("software", timeout=True)
        rc, report, output = self.run_main("--timeout", "0.2")
        self.assertEqual(rc, 2)
        self.assertTrue(report["cases"][0]["backends"]["software"]["execution"]["timed_out"])
        self.assertTrue((output / "cases/own/triangle/software/stdout.log").exists())

    def test_existing_output_is_never_overwritten(self):
        output = self.root / "results"
        output.mkdir()
        (output / "report.json").write_text('{"preserved":true}')
        rc, report, _ = self.run_main()
        self.assertEqual(rc, 2)
        self.assertEqual(report, {"preserved": True})

    def test_source_integrity_error_stops_before_discovery_or_hardware(self):
        self.metadata.stop()
        source_manifest = {"schema_version": 1, "source_only": True,
                           "created_utc": "2026-10-04T10:00:00+00:00",
                           "git": {"head": "a" * 40, "branch": "master", "status_porcelain": ""},
                           "files": {"upstream.c": "0" * 64}}
        (self.root / "SOURCE.json").write_text(json.dumps(source_manifest))
        self.binary("fpga")
        with mock.patch.object(runner, "ROOT", self.root), \
                mock.patch.object(runner, "run_logged") as process:
            rc, report, output = self.run_main("--backend", "fpga")
        process.assert_not_called()
        self.assertEqual(rc, 2)
        self.assertEqual(report["status"], "ERROR")
        self.assertEqual(report["metadata"]["source_package"]["status"], "ERROR")
        self.assertEqual(report["cases"], [])
        self.assertFalse((output / "discovery").exists())
        self.assertFalse((output / "cases").exists())

    def test_unknown_requested_case_is_error(self):
        self.binary("software")
        rc, report, _ = self.run_main("--case", "missing")
        self.assertEqual(rc, 2)
        self.assertEqual(report["counts"]["PASS"], 0)

    def test_discovery_cannot_escape_output_path(self):
        self.binary("software", listed=["../../escape"])
        rc, report, _ = self.run_main()
        self.assertEqual(rc, 2)
        self.assertEqual(report["cases"], [])

    def test_piglit_manifest_uses_declared_binaries_and_result_parser(self):
        self.binary("software", name="upstream", piglit=True)
        rc, report, _ = self.run_main("--suite", "piglit")
        self.assertEqual(rc, 0)
        self.assertEqual(report["cases"][0]["suite"], "piglit")
        self.assertIn("piglit_manifest_sha256", report)
        self.assertTrue(report["piglit_sources_verified"])

    def test_modified_piglit_source_blocks_upstream_claim_and_execution(self):
        self.binary("software", name="upstream", piglit=True)
        self.source.write_text("/* Accidentally changed source. */\n")
        rc, report, output = self.run_main("--suite", "piglit")
        self.assertEqual(rc, 2)
        self.assertIn("SHA256 mismatch", " ".join(report["errors"]))
        self.assertNotIn("piglit_sources_verified", report)
        self.assertFalse((output / "cases").exists())

    def test_missing_piglit_source_is_error(self):
        self.source.unlink()
        rc, report, _ = self.run_main("--suite", "piglit")
        self.assertEqual(rc, 2)
        self.assertNotIn("piglit_sources_verified", report)

    def test_piglit_source_must_have_hash_and_stay_in_manifest_directory(self):
        for path, digest in (("upstream.c", None), ("upstream.c", "wrong"),
                             ("../outside.c", "0" * 64), (str(self.source), "0" * 64)):
            self.manifest.write_text(json.dumps({"files": [{"id": "upstream", "path": path,
                                                            "sha256": digest}]}))
            with self.subTest(path=path, digest=digest), self.assertRaises(ValueError):
                runner.piglit_cases(self.manifest)

    def test_piglit_missing_binary_is_error(self):
        rc, report, _ = self.run_main("--suite", "piglit")
        self.assertEqual(rc, 2)
        self.assertEqual(report["counts"]["ERROR"], 1)

    def test_bad_timeout_is_rejected_before_any_execution(self):
        for value in ("nan", "inf", "0", "-1"):
            with self.subTest(value=value), self.assertRaises(SystemExit):
                self.run_main("--timeout", value)
        self.assertFalse((self.root / "results").exists())


class PiglitGL10Tests(unittest.TestCase):
    node = "/dev/dri/renderD128"
    device = "GROAD DRM: node=/dev/dri/renderD128 uapi=1.22 raster=0xf00a2"
    context = "GL1_CONTEXT backend=fpga vendor=GROAD renderer=KU5P"
    body = "GROAD_PIGLIT_BODY display"

    def verdict(self, raw, rc, *lines):
        row = {"returncode": rc}
        stdout = "\n".join([*lines, "PIGLIT: " + json.dumps({"result": raw})])
        return gl10.interpret(row, stdout, "", self.node)

    def test_identity_and_execution_evidence(self):
        for lines in [(self.device,), (self.context,), (self.device, self.context),
                      (self.device.replace("128", "129"), self.context, self.body)]:
            with self.subTest(lines=lines):
                self.assertEqual(self.verdict("pass", 0, *lines)[0], "ERROR")
        self.assertEqual(self.verdict("skip", 77, self.body, "GROAD_UNSUPPORTED: glBitmap")[0],
                         "ERROR")
        self.assertEqual(self.verdict("pass", 0, self.device, self.context, self.body,
                                      "GROAD_UNSUPPORTED: glBitmap")[0], "ERROR")

    def test_reads_completed_fence_count_including_no_gpu_work(self):
        for count in (0, 1, 2048):
            with self.subTest(count=count):
                row = {"returncode": 0}
                output = "\n".join((self.device, self.context, self.body,
                                    f"GROAD_PIGLIT_FENCES completed={count}",
                                    'PIGLIT: {"result":"pass"}'))
                self.assertEqual(gl10.interpret(row, output, "", self.node)[0], "PASS")
                self.assertEqual(row["hardware_submissions_logged"], count)

    def test_raw_outcomes_and_skip_reasons(self):
        for raw, rc, status in [("pass", 0, "PASS"), ("fail", 1, "FAIL"), ("pass", 1, "ERROR"),
                                ("warn", 1, "WARN"), ("warn", 0, "WARN"), ("error", 2, "ERROR")]:
            with self.subTest(raw=raw, rc=rc):
                self.assertEqual(self.verdict(raw, rc, self.device, self.context, self.body)[0],
                                 status)
        for marker, expected in [
            ("GROAD_UNSUPPORTED: glBitmap", ("UNSUPPORTED", "glBitmap")),
            ("GROAD_FIXTURE_UNSUPPORTED: front buffer", ("FIXTURE_UNSUPPORTED", "front buffer")),
            ("Requires extension GL_ARB_imaging", ("SKIP", "Requires extension GL_ARB_imaging")),
        ]:
            with self.subTest(marker=marker):
                self.assertEqual(self.verdict("skip", 77, self.device, self.context, marker), expected)

    def test_group_executes_each_binary_and_preserves_logs(self):
        manifest = gl10.ROOT / "tests/gl1/piglit/gl10-manifest.json"
        names = [c["id"] for c in gl10.read_manifest(manifest)]
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            output = root / "results"
            mock_exe = root / "fixture.sh"
            mock_exe.write_text(
                f"#!/bin/sh\necho '{self.device}' >&2\necho '{self.context}'\necho '{self.body}'\n"
                f'case "$0" in *-gl10-{names[-1]}-fpga)\n'
                "echo 'GROAD_UNSUPPORTED: glBitmap'\necho 'PIGLIT: {\"result\":\"skip\"}'\n"
                "exit 77;;\nesac\necho 'GROAD_PIGLIT_SUBMIT fence completed'\n"
                "echo 'PIGLIT: {\"result\":\"pass\"}'\n")
            mock_exe.chmod(0o700)
            for name in names:
                os.link(mock_exe, root / f"piglit-gl10-{name}-fpga")
            with mock.patch.object(gl10, "shared_drivers", return_value={"adapter": {}, "umd": {}}), \
                    contextlib.redirect_stdout(io.StringIO()):
                code = gl10.main(["--bin-dir", str(root), "--output", str(output),
                                  "--render-node", self.node])
            self.assertEqual(code, 1)
            report = json.loads((output / "report.json").read_text())
            self.assertTrue(report["complete"])
            self.assertEqual([c["id"] for c in report["cases"]], names)
            self.assertEqual(report["counts"]["PASS"], 49)
            self.assertEqual(report["counts"]["UNSUPPORTED"], 1)
            self.assertEqual(report["cases"][-1]["piglit"], {"result": "skip"})
            self.assertEqual(report["cases"][0]["hardware_submissions_logged"], 1)
            for case in report["cases"]:
                path = output / "cases" / case["id"]
                self.assertEqual(json.loads((path / "result.json").read_text()), case)
                self.assertIn(self.device, (path / case["stderr"]).read_text())
                self.assertIn(self.body, (path / case["stdout"]).read_text())


if __name__ == "__main__":
    unittest.main()
