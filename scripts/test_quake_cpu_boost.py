#!/usr/bin/env python3
"""Exercise the native Quake launcher with private command fixtures."""

from contextlib import redirect_stderr
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / "deploy/run_cpu_boost.py"
SPEC = importlib.util.spec_from_file_location("quake_cpu_boost", LAUNCHER)
boost = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(boost)


class ReplacedProcess(Exception):
    pass


class LauncherTests(unittest.TestCase):
    def setUp(self):
        self.environment = mock.patch.dict(os.environ, {"GROAD_CPU_BOOST": "1"})
        self.environment.start()
        self.addCleanup(self.environment.stop)

    def fallback_launch(self, run_result=None, run_error=None, executable="/fixture/uclampset"):
        command = ["/fixture/quake", "argument with spaces", "$(literal)"]
        diagnostic = io.StringIO()
        with mock.patch.object(boost.shutil, "which", return_value=executable), \
                mock.patch.object(boost.subprocess, "run", return_value=run_result,
                                  side_effect=run_error) as preflight, \
                mock.patch.object(boost.os, "execvpe", side_effect=ReplacedProcess) as execute, \
                redirect_stderr(diagnostic):
            with self.assertRaises(ReplacedProcess):
                boost.main(command)
        execute.assert_called_once_with(command[0], command, os.environ)
        self.assertIn("GROAD CPU boost unavailable", diagnostic.getvalue())
        return preflight

    def test_boost_passes_argv_and_environment_to_exec(self):
        command = ["/fixture/quake", "space value", "--flag", "$(untouched)"]
        prefix = ["/fixture/uclampset", "-m", "1024", "-M", "1024", "--"]
        with mock.patch.object(boost.shutil, "which", return_value=prefix[0]), \
                mock.patch.object(boost.subprocess, "run",
                                  return_value=subprocess.CompletedProcess([], 0)) as preflight, \
                mock.patch.object(boost.os, "execvpe", side_effect=ReplacedProcess) as execute:
            with self.assertRaises(ReplacedProcess):
                boost.main(command)
        preflight.assert_called_once_with(prefix + ["/usr/bin/true"],
                                          stdin=subprocess.DEVNULL,
                                          stdout=subprocess.DEVNULL,
                                          stderr=subprocess.DEVNULL,
                                          timeout=2, check=False)
        execute.assert_called_once_with(prefix[0], prefix + command, os.environ)

    def test_default_enables_boost(self):
        with mock.patch.dict(os.environ, {}, clear=True), \
                mock.patch.object(boost.shutil, "which", return_value="/fixture/uclampset"), \
                mock.patch.object(boost.subprocess, "run",
                                  return_value=subprocess.CompletedProcess([], 0)):
            self.assertEqual(boost.boost_prefix()[0], "/fixture/uclampset")

    def test_zero_disables_boost_without_preflight(self):
        with mock.patch.dict(os.environ, {"GROAD_CPU_BOOST": "0"}), \
                mock.patch.object(boost.shutil, "which") as lookup, \
                mock.patch.object(boost.subprocess, "run") as preflight:
            self.assertEqual(boost.boost_prefix(), [])
        lookup.assert_not_called()
        preflight.assert_not_called()

    def test_missing_uclampset_falls_back(self):
        preflight = self.fallback_launch(executable=None)
        preflight.assert_not_called()

    def test_permission_and_unsupported_kernel_failures_fall_back(self):
        for code in (1, 2):
            with self.subTest(code=code):
                self.fallback_launch(run_result=subprocess.CompletedProcess([], code))

    def test_preflight_exec_error_and_timeout_fall_back(self):
        for error in (PermissionError(13, "Permission denied"),
                      subprocess.TimeoutExpired("uclampset", 2)):
            with self.subTest(error=type(error).__name__):
                self.fallback_launch(run_error=error)

    def test_uclampset_exec_error_launches_game(self):
        command = ["/fixture/quake", "argument"]
        diagnostic = io.StringIO()
        with mock.patch.object(boost, "boost_prefix", return_value=["/fixture/uclampset", "--"]), \
                mock.patch.object(boost.os, "execvpe",
                                  side_effect=[PermissionError(13, "Permission denied"),
                                               ReplacedProcess]) as execute, \
                redirect_stderr(diagnostic):
            with self.assertRaises(ReplacedProcess):
                boost.main(command)
        self.assertEqual(execute.call_args_list[-1], mock.call(command[0], command, os.environ))
        self.assertIn("uclampset exec failed", diagnostic.getvalue())

    def test_missing_command_and_exec_failure_exit_codes(self):
        with redirect_stderr(io.StringIO()):
            self.assertEqual(boost.main([]), 2)
            for error, expected in ((FileNotFoundError(2, "No such file"), 127),
                                    (PermissionError(13, "Permission denied"), 126)):
                with mock.patch.object(boost, "boost_prefix", return_value=[]), \
                        mock.patch.object(boost.os, "execvpe", side_effect=error):
                    self.assertEqual(boost.main(["/fixture/quake"]), expected)


class LauncherProcessTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="groad-cpu-boost-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.calls = self.root / "uclampset.jsonl"
        self.game_record = self.root / "game.json"
        self.environment = dict(os.environ, PATH=str(self.bin) + ":/usr/bin:/bin",
                                CPU_TEST_CALLS=str(self.calls),
                                CPU_TEST_GAME=str(self.game_record),
                                WAYLAND_DISPLAY="wayland-fixture")
        self.environment.pop("GROAD_CPU_BOOST", None)
        self.game = self.bin / "quake fixture"
        self.game.write_text("""#!/usr/bin/env python3
import json,os,signal,sys
from pathlib import Path
Path(os.environ['CPU_TEST_GAME']).write_text(json.dumps(dict(argv=sys.argv[1:],wayland=os.environ['WAYLAND_DISPLAY'])))
if os.environ.get('CPU_TEST_SIGNAL')=='1':
    os.kill(os.getpid(),signal.SIGTERM)
raise SystemExit(37)
""")
        self.game.chmod(0o755)
        self.clamp = self.bin / "uclampset"
        self.clamp.write_text("""#!/usr/bin/env python3
import json,os,sys
from pathlib import Path
args=sys.argv[1:]
with Path(os.environ['CPU_TEST_CALLS']).open('a') as output:
    output.write(json.dumps(args)+'\\n')
if os.environ.get('CPU_TEST_PERMISSION')=='denied':
    raise SystemExit(1)
assert args[:5]==['-m','1024','-M','1024','--']
os.execvpe(args[5],args[5:],os.environ)
""")
        self.clamp.chmod(0o755)

    def launch(self):
        return subprocess.run([sys.executable, "-B", str(LAUNCHER), str(self.game),
                               "value with spaces", "$(touch should-not-exist)", "--option"],
                              cwd=self.root, env=self.environment, text=True,
                              capture_output=True, timeout=10)

    def test_real_exec_preserves_exit_and_literal_arguments(self):
        result = self.launch()
        self.assertEqual(result.returncode, 37, result.stderr)
        record = json.loads(self.game_record.read_text())
        self.assertEqual(record, dict(argv=["value with spaces", "$(touch should-not-exist)",
                                           "--option"], wayland="wayland-fixture"))
        calls = [json.loads(line) for line in self.calls.read_text().splitlines()]
        self.assertEqual(calls[0][-1], "/usr/bin/true")
        self.assertEqual(calls[1][5:], [str(self.game), *record['argv']])
        self.assertFalse((self.root / "should-not-exist").exists())

    def test_permission_fallback_executes_game_and_retains_exit(self):
        self.environment['CPU_TEST_PERMISSION'] = 'denied'
        result = self.launch()
        self.assertEqual(result.returncode, 37)
        self.assertTrue(self.game_record.exists())
        self.assertIn("GROAD CPU boost unavailable", result.stderr)
        self.assertEqual(len(self.calls.read_text().splitlines()), 1)

    def test_opt_out_skips_uclampset(self):
        self.environment['GROAD_CPU_BOOST'] = '0'
        result = self.launch()
        self.assertEqual(result.returncode, 37)
        self.assertFalse(self.calls.exists())

    def test_game_signal_propagates(self):
        self.environment['CPU_TEST_SIGNAL'] = '1'
        result = self.launch()
        self.assertEqual(result.returncode, -signal.SIGTERM)


class NativeMakeRecipesTests(unittest.TestCase):
    def recipe(self, target, *assignments):
        env = dict(os.environ)
        for key in ('MAKEFLAGS', 'MFLAGS', 'MAKELEVEL'):
            env.pop(key, None)
        execution = subprocess.run([shutil.which('make'), '-n', '-f', str(ROOT / 'deploy/Makefile'),
                                    target, *assignments], cwd=ROOT, env=env,
                                   capture_output=True, text=True, timeout=10)
        self.assertEqual(execution.returncode, 0, execution.stderr)
        return execution.stdout

    def test_native_entry_points_use_launcher_and_default_boost(self):
        for target in ('quake-fpga', 'quake-fpga-fps', 'quake-fpga-dump', 'quake-trace-capture'):
            with self.subTest(target=target):
                recipe = self.recipe(target)
                self.assertIn('GROAD_CPU_BOOST="${GROAD_CPU_BOOST:-1}" python3 ./run_cpu_boost.py ./bin/tyr-glquake', recipe)

    def test_make_opt_out_is_passed_to_launcher(self):
        recipe = self.recipe('quake-fpga', 'QUAKE_CPU_BOOST=0')
        self.assertIn('GROAD_CPU_BOOST="${GROAD_CPU_BOOST:-0}"', recipe)

    def test_other_renderers_and_tang_do_not_use_launcher(self):
        for target in ('quake-software', 'quake-software-dump', 'quake-opengl', 'quake-cpu',
                       'quake-fpga-upscaler', 'quake-fpga-upscaler-read-stream'):
            with self.subTest(target=target):
                self.assertNotIn('run_cpu_boost.py', self.recipe(target))

    def test_sync_installs_launcher_in_payload_root(self):
        sync = (ROOT / 'scripts/prepare_diagnostic_payload.sh').read_text()
        self.assertIn('copy_file "${repo_dir}/deploy/run_cpu_boost.py" "${target_dir}/run_cpu_boost.py" 755', sync)


if __name__ == "__main__":
    unittest.main()
