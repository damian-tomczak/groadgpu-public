#!/usr/bin/env python3
"""Passive recorder launcher regressions: no SSH, GPU or systemd execution."""
from contextlib import redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import diagnostic_ssh as ssh
import fpga_crash_watch as watch

TARGET = "operator@fpga.invalid"
RELATIVE = "events/0001"


def completed(code=0, output=b"", error=b""):
    return subprocess.CompletedProcess([], code, output, error)


def archive(entries):
    stream = io.BytesIO()
    with tarfile.open(fileobj=stream, mode="w:gz") as bundle:
        for name, content in entries:
            if isinstance(content, tarfile.TarInfo):
                content.name = name
                bundle.addfile(content)
            else:
                member = tarfile.TarInfo(name)
                member.mode = 0o600
                member.size = len(content)
                bundle.addfile(member, io.BytesIO(content))
    return stream.getvalue()


def event_entries(*, state="complete"):
    files = {"event.json": json.dumps({"state": state, "trigger": "render recovery"}).encode(),
             "kernel.jsonl": b'{"MESSAGE":"render recovery: error=-110"}\n'}
    manifest = "".join(hashlib.sha256(value).hexdigest() + "  " + name + "\n"
                       for name, value in files.items()).encode()
    return [(RELATIVE + "/" + name, value) for name, value in files.items()] + [
        (RELATIVE + "/manifest.sha256", manifest)]


class ConnectionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="groad-watch-auth-test-")
        self.addCleanup(temporary.cleanup)
        runtime = mock.patch.dict(os.environ, XDG_RUNTIME_DIR=temporary.name)
        runtime.start()
        self.addCleanup(runtime.stop)
        self.remote = watch.Remote(TARGET)

    def test_existing_master_does_not_prompt_or_reauthenticate(self):
        with mock.patch.object(ssh.subprocess, "run", return_value=completed()) as run:
            self.remote.connect(interactive=True)
        run.assert_called_once()
        self.assertEqual(run.call_args.args[0][-4:], ["-O", "check", "--", TARGET])

    def test_disconnected_noninteractive_connection_uses_keys_without_prompt(self):
        with mock.patch.object(ssh.subprocess, "run", side_effect=[completed(1), completed()]) as run:
            self.remote.connect()
        reconnect = run.call_args.args[0]
        self.assertIn("BatchMode=yes", reconnect)
        self.assertIn("ControlPersist=600", reconnect)
        self.assertIn("StrictHostKeyChecking=yes", reconnect)
        self.assertIn("ForwardAgent=no", reconnect)
        self.assertEqual(run.call_args.kwargs["env"]["SSH_ASKPASS_REQUIRE"], "never")

    def test_authentication_failure_only_enables_one_native_terminal_prompt(self):
        results = [completed(1), completed(255, error=b"Permission denied (publickey,password)."), completed()]
        with mock.patch.object(ssh.subprocess, "run", side_effect=results) as run, \
                mock.patch.object(ssh.sys.stdin, "isatty", return_value=True), \
                mock.patch.dict(os.environ, SSH_ASKPASS="graphical", DISPLAY=":0"):
            self.remote.connect(interactive=True)
        final = run.call_args
        self.assertIn("BatchMode=no", final.args[0])
        self.assertIn("NumberOfPasswordPrompts=1", final.args[0])
        self.assertEqual(final.kwargs["env"]["SSH_ASKPASS_REQUIRE"], "never")
        self.assertNotIn("SSH_ASKPASS", final.kwargs["env"])
        self.assertNotIn("DISPLAY", final.kwargs["env"])
        self.assertIsNone(final.kwargs.get("input"))

    def test_failed_password_is_not_retried(self):
        denied = completed(255, error=b"Permission denied (publickey,password).")
        with mock.patch.object(ssh.subprocess, "run", side_effect=[completed(1), denied, denied]) as run, \
                mock.patch.object(ssh.sys.stdin, "isatty", return_value=True):
            with self.assertRaises(ssh.SSHConnectionError):
                self.remote.connect(interactive=True)
        self.assertEqual(run.call_count, 3)

    def test_network_or_host_key_error_does_not_ask_for_password(self):
        for diagnostic in (b"Connection timed out", b"Host key verification failed."):
            with self.subTest(diagnostic=diagnostic), \
                    mock.patch.object(ssh.subprocess, "run", side_effect=[completed(1), completed(255, error=diagnostic)]) as run, \
                    mock.patch.object(ssh.sys.stdin, "isatty", return_value=True):
                with self.assertRaises(ssh.SSHConnectionError):
                    self.remote.connect(interactive=True)
                self.assertEqual(run.call_count, 2)

    def test_noninteractive_auth_failure_never_prompts(self):
        with mock.patch.object(ssh.subprocess, "run", side_effect=[completed(1),
                completed(255, error=b"Permission denied (publickey,password).")]) as run, \
                mock.patch.object(ssh.sys.stdin, "isatty", return_value=False):
            with self.assertRaises(ssh.SSHConnectionError):
                self.remote.connect(interactive=True)
        self.assertEqual(run.call_count, 2)

    def test_remote_command_quotes_arguments_and_keeps_no_password_input(self):
        with mock.patch.object(watch, "bounded_command", return_value=completed(output=b"ok")) as run:
            self.assertEqual(self.remote.run(["python3", "/tmp/path with space; false", "$(false)"]), b"ok")
        args = run.call_args.args[0]
        self.assertIn("ControlMaster=no", args)
        self.assertIn("BatchMode=yes", args)
        self.assertEqual(args[-1], "python3 '/tmp/path with space; false' '$(false)'")
        self.assertIsNone(run.call_args.kwargs["data"])

    def test_shared_or_symlink_runtime_directory_is_rejected(self):
        root = self.remote.directory
        shared = root / "shared"
        shared.mkdir(mode=0o755)
        with self.assertRaises(RuntimeError):
            watch.private_directory(shared)
        link = root / "link"
        link.symlink_to(root, target_is_directory=True)
        with self.assertRaises(RuntimeError):
            watch.private_directory(link)


class BoundedProcessTests(unittest.TestCase):
    """Exercise only tiny local Python children, never an SSH or GPU command."""

    def test_duplex_pipe_is_drained_while_large_stdin_is_written(self):
        payload = b"bounded-input-" * 20000
        program = ("import hashlib,sys; sys.stdout.buffer.write(b'x'*131072); sys.stdout.flush(); "
                   "data=sys.stdin.buffer.read(); print(hashlib.sha256(data).hexdigest())")
        result = watch.bounded_command([sys.executable, "-c", program], data=payload,
                                       timeout=5, max_output=150000)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b"x" * 131072 + hashlib.sha256(payload).hexdigest().encode() + b"\n")

    def test_stderr_is_bounded_without_hiding_exit_status(self):
        program = "import sys; sys.stderr.write('x'*100000+'FINAL-MARKER'); sys.exit(7)"
        result = watch.bounded_command([sys.executable, "-c", program], timeout=5)
        self.assertEqual(result.returncode, 7)
        self.assertLessEqual(len(result.stderr), 8192)
        self.assertTrue(result.stderr.endswith(b"FINAL-MARKER"))

    def test_exact_stdout_limit_is_accepted(self):
        result = watch.bounded_command([sys.executable, "-c", "print('x'*1023)"], max_output=1024, timeout=5)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(len(result.stdout), 1024)

    def assert_stopped_on_error(self, program, **kwargs):
        original_popen = subprocess.Popen
        spawned = []

        def spawn(*args, **options):
            child = original_popen(*args, **options)
            spawned.append(child)
            return child

        with mock.patch.object(watch.subprocess, "Popen", side_effect=spawn):
            with self.assertRaises((RuntimeError, subprocess.TimeoutExpired)):
                watch.bounded_command([sys.executable, "-c", program], **kwargs)
        self.assertEqual(len(spawned), 1)
        child = spawned[0]
        self.assertIsNotNone(child.returncode, "Bounded command must reap its failed child")
        with self.assertRaises(ProcessLookupError):
            os.kill(child.pid, 0)

    def test_stdout_limit_aborts_and_reaps_the_child(self):
        self.assert_stopped_on_error("import sys,time; sys.stdout.write('x'*65536); sys.stdout.flush(); time.sleep(10)",
                                     max_output=4096, timeout=5)

    def test_timeout_aborts_and_reaps_the_child(self):
        self.assert_stopped_on_error("import time; time.sleep(10)", timeout=0.2)


class CollectionTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="groad-watch-archive-test-")
        self.addCleanup(self.temporary.cleanup)
        self.output = Path(self.temporary.name)
        self.state = {"local_output": str(self.output), "remote_output": "/home/operator/capture"}
        self.data = {"status": {"health": "running"}, "metadata": {"boot_id": "test"},
                     "events": [{"path": RELATIVE, "info": {"state": "complete"}}]}
        self.remote = mock.Mock()

    def collect(self, entries=None):
        self.remote.run.return_value = archive(event_entries() if entries is None else entries)
        with mock.patch.object(watch, "inventory", return_value=self.data):
            return watch.collect(self.remote, self.state)

    def assert_rejected(self, entries):
        with self.assertRaises((RuntimeError, ValueError)):
            self.collect(entries)
        self.assertFalse((self.output / RELATIVE).exists(), "Rejected evidence must not become committed evidence")
        self.assertFalse(list(self.output.glob("incident-*")), "Temporary archive must be cleaned up")

    def test_complete_event_is_verified_and_committed_once(self):
        result = self.collect()
        self.assertEqual(result["new_events"], [str(self.output / RELATIVE)])
        self.assertEqual(json.loads((self.output / RELATIVE / "event.json").read_text())["state"], "complete")
        self.assertEqual(json.loads((self.output / "metadata.json").read_text())["boot_id"], "test")
        before = (self.output / RELATIVE / "kernel.jsonl").read_bytes()
        second = self.collect()
        self.assertEqual(second["new_events"], [])
        self.assertEqual((self.output / RELATIVE / "kernel.jsonl").read_bytes(), before)
        self.remote.run.assert_called_once()
        self.assertFalse(list(self.output.glob("incident-*")))

    def test_pending_event_does_not_start_archive_download(self):
        self.data["events"][0]["info"]["state"] = "collecting"
        self.assertEqual(self.collect()["new_events"], [])
        self.remote.run.assert_not_called()

    def test_wrong_event_path_never_becomes_a_shell_or_filesystem_path(self):
        for name in ("../escape", "events/0001/../../escape", "events/1", "/tmp/event", "events/0001;false"):
            with self.subTest(name=name):
                self.data["events"][0]["path"] = name
                self.assert_rejected(event_entries())
        self.remote.run.assert_not_called()

    def test_sha256_mismatch_rejects_entire_event(self):
        entries = event_entries()
        entries[1] = (entries[1][0], b"changed after manifest")
        self.assert_rejected(entries)

    def test_missing_empty_and_malformed_manifests_are_rejected(self):
        entries = event_entries()
        for changed in (entries[:-1], entries[:-1] + [(entries[-1][0], b"")],
                        entries[:-1] + [(entries[-1][0], b"not-a-sha256  event.json\n")]):
            with self.subTest(manifest=changed[-1]):
                self.assert_rejected(changed)

    def test_manifest_cannot_omit_an_extracted_file(self):
        self.assert_rejected(event_entries() + [(RELATIVE + "/extra.txt", b"unverified")])

    def test_duplicate_manifest_entry_is_rejected(self):
        entries = event_entries()
        path, content = entries[-1]
        entries[-1] = (path, content + content.splitlines()[0] + b"\n")
        self.assert_rejected(entries)

    def test_manifest_path_traversal_is_rejected(self):
        entries = event_entries()
        entries[-1] = (entries[-1][0], ("0" * 64 + "  ../escape\n").encode())
        self.assert_rejected(entries)

    def test_archive_must_contain_complete_hashed_event_metadata(self):
        self.assert_rejected(event_entries(state="collecting"))
        files = [(RELATIVE + "/kernel.jsonl", b"log"), (RELATIVE + "/manifest.sha256",
                 (hashlib.sha256(b"log").hexdigest() + "  kernel.jsonl\n").encode())]
        self.assert_rejected(files)

    def test_archive_rejects_links_devices_escape_and_neighbor_events(self):
        for kind in (tarfile.SYMTYPE, tarfile.LNKTYPE, tarfile.CHRTYPE, tarfile.FIFOTYPE):
            member = tarfile.TarInfo()
            member.type = kind
            member.linkname = "/tmp/outside"
            with self.subTest(type=kind):
                self.assert_rejected(event_entries() + [(RELATIVE + "/unsafe", member)])
        for name in (RELATIVE + "/../escape", "/tmp/escape", "events/0002/other"):
            with self.subTest(name=name):
                self.assert_rejected(event_entries() + [(name, b"bad")])

    def test_duplicate_archive_file_is_rejected(self):
        entries = event_entries()
        self.assert_rejected(entries + [entries[0]])

    def test_archive_entry_count_is_bounded(self):
        self.assert_rejected(event_entries() + [(RELATIVE + f"/extra-{number}", b"") for number in range(33)])

    def test_remote_inventory_publishes_only_after_final_manifest_exists(self):
        event = self.output / RELATIVE
        event.mkdir(parents=True)
        (event / "event.json").write_text(json.dumps({"state": "complete"}))
        command = [sys.executable, "-c", watch.INVENTORY, str(self.output)]
        before = watch.bounded_command(command, timeout=5)
        self.assertEqual(before.returncode, 0)
        self.assertEqual(json.loads(before.stdout)["events"], [])
        (event / "manifest.sha256").write_text("publication-barrier-test")
        after = watch.bounded_command(command, timeout=5)
        self.assertEqual(after.returncode, 0)
        self.assertEqual(json.loads(after.stdout)["events"], [
            {"path": RELATIVE, "info": {"state": "complete"}}])


class LifecycleTests(unittest.TestCase):
    def test_start_only_uploads_recorder_and_starts_limited_user_service(self):
        with tempfile.TemporaryDirectory(prefix="groad-watch-start-test-") as temporary:
            root = Path(temporary)
            remote = mock.Mock(target=TARGET)
            remote.run.side_effect = [json.dumps({"uid": 1000, "home": "/home/operator"}).encode(),
                                      b"inactive\n", b"", b""]
            args = SimpleNamespace(host=TARGET, duration=28800,
                                   interval=2, max_events=16, game_log=None)
            with mock.patch.object(watch, "ROOT", root), mock.patch.object(watch, "STATE", root / "active.json"), \
                    mock.patch.object(watch, "Remote", return_value=remote), \
                    mock.patch.object(watch, "inventory", return_value={"status": {"health": "running"}}), \
                    redirect_stdout(io.StringIO()):
                watch.start(args)
            remote.connect.assert_called_once_with(interactive=True)
            self.assertEqual(remote.run.call_count, 4)
            commands = [call.args[0] for call in remote.run.call_args_list]
            self.assertEqual(commands[0][0], "python3")
            self.assertEqual(commands[1][-4:], ["show", watch.UNIT, "--property=ActiveState", "--value"])
            upload = remote.run.call_args_list[2]
            self.assertTrue(upload.args[0][-1].endswith("/fpga_crash_watch_remote.py"))
            self.assertEqual(upload.kwargs["data"], Path(watch.__file__).with_name("fpga_crash_watch_remote.py").read_bytes())
            self.assertIn("systemd-run", commands[3])
            all_tokens = [word for command in commands for word in command]
            for forbidden in ("sudo", "make", "modprobe", "rmmod", "reboot", "poweroff", "reg_rw",
                              "xdma_linux_test", "vivado", "vivado_lab"):
                self.assertNotIn(forbidden, all_tokens)
            state = json.loads((root / "active.json").read_text())
            self.assertEqual(state["target"], TARGET)
            self.assertEqual(state["collector_sha256"], hashlib.sha256(upload.kwargs["data"]).hexdigest())

    def test_service_has_limits_and_runs_only_recorder(self):
        args = SimpleNamespace(duration=28800, interval=2, max_events=16, game_log=None)
        command = watch.service_command(1000, "/home/operator/watch.py", "/home/operator/capture",
                                        "/home/operator/service.log", args)
        for limit in ("CPUQuota=5%", "MemoryMax=192M", "TasksMax=32", "Nice=15", "LimitCORE=0",
                      "RuntimeMaxSec=28860"):
            self.assertIn("--property=" + limit, command)
        self.assertIn("--user", command)
        self.assertIn("--unit=" + watch.UNIT, command)
        self.assertEqual(command[command.index("python3") + 1], "/home/operator/watch.py")
        self.assertNotIn("sudo", command)
        self.assertFalse(any("/dev/" in value for value in command))

    def test_stop_targets_only_recorder_and_then_collects(self):
        with tempfile.TemporaryDirectory(prefix="groad-watch-lifecycle-test-") as temporary:
            state_file = Path(temporary) / "session.json"
            state = {"target": TARGET, "uid": 1000, "unit": watch.UNIT}
            state_file.write_text(json.dumps(state))
            remote = mock.Mock()
            with mock.patch.object(watch, "STATE", state_file), \
                    mock.patch.object(watch, "Remote", return_value=remote), \
                    mock.patch.object(watch, "collect", return_value={}) as collect, redirect_stdout(io.StringIO()):
                self.assertEqual(watch.main(["stop"]), 0)
            remote.connect.assert_called_once_with(interactive=False)
            remote.run.assert_called_once()
            command = remote.run.call_args.args[0]
            self.assertEqual(command[-4:], ["systemctl", "--user", "stop", watch.UNIT])
            collect.assert_called_once_with(remote, state)

    def test_status_does_not_deploy_probe_or_stop_anything(self):
        with tempfile.TemporaryDirectory(prefix="groad-watch-status-test-") as temporary:
            state_file = Path(temporary) / "session.json"
            state = {"target": TARGET, "uid": 1000, "unit": watch.UNIT}
            state_file.write_text(json.dumps(state))
            remote = mock.Mock()
            with mock.patch.object(watch, "STATE", state_file), \
                    mock.patch.object(watch, "Remote", return_value=remote), \
                    mock.patch.object(watch, "inventory", return_value={}) as inventory, redirect_stdout(io.StringIO()):
                self.assertEqual(watch.main(["status"]), 0)
            remote.connect.assert_called_once_with(interactive=False)
            remote.run.assert_not_called()
            inventory.assert_called_once_with(remote, state)

    def test_modified_state_cannot_stop_an_unrelated_service(self):
        with tempfile.TemporaryDirectory(prefix="groad-watch-stop-test-") as temporary:
            state_file = Path(temporary) / "session.json"
            state_file.write_text(json.dumps({"target": TARGET, "uid": 1000, "unit": "unrelated-desktop"}))
            remote = mock.Mock()
            with mock.patch.object(watch, "STATE", state_file), \
                    mock.patch.object(watch, "Remote", return_value=remote), \
                    mock.patch.object(watch, "collect", return_value={}), redirect_stdout(io.StringIO()):
                try:
                    watch.main(["stop"])
                except (ValueError, RuntimeError):
                    pass
            for call in remote.run.call_args_list:
                self.assertNotIn("unrelated-desktop", call.args[0])

    def test_connect_reauthenticates_without_restarting_monitor_or_game(self):
        with tempfile.TemporaryDirectory(prefix="groad-watch-connect-test-") as temporary:
            state_file = Path(temporary) / "session.json"
            state = {"target": TARGET, "uid": 1000, "unit": watch.UNIT}
            state_file.write_text(json.dumps(state))
            before = state_file.read_bytes()
            remote = mock.Mock()
            with mock.patch.object(watch, "STATE", state_file), \
                    mock.patch.object(watch, "Remote", return_value=remote), \
                    mock.patch.object(watch, "start") as start, \
                    mock.patch.object(watch, "collect") as collect, \
                    mock.patch.object(watch, "inventory", return_value={}) as inventory, redirect_stdout(io.StringIO()):
                self.assertEqual(watch.main(["connect"]), 0)
            remote.connect.assert_called_once_with(interactive=True)
            remote.run.assert_not_called()
            inventory.assert_called_once_with(remote, state)
            start.assert_not_called()
            collect.assert_not_called()
            self.assertEqual(state_file.read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
