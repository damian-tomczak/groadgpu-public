#!/usr/bin/env python3
"""Recorder regressions using fake proc/sysfs trees and fake journal processes."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import stat
import sys
import tempfile
import time
import unittest
from unittest import mock

MODULE_PATH = Path(__file__).with_name("fpga_crash_watch_remote.py")
spec = importlib.util.spec_from_file_location("crash_remote", MODULE_PATH)
watch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watch)


def kernel(message):
    return {"_TRANSPORT": "kernel", "MESSAGE": message}


class Workspace(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name)
        self.proc = self.base / "proc"
        self.sysfs = self.base / "sys"
        self.proc.mkdir()
        self.sysfs.mkdir()
        (self.proc / "loadavg").write_text("1.0 0.5 0.1 1/99 22\n")
        (self.proc / "meminfo").write_text("MemTotal: 1024 kB\nMemAvailable: 512 kB\n")

    def tearDown(self):
        self.temp.cleanup()

    def recorder(self, **kwargs):
        return watch.Recorder(self.base / "run", proc=self.proc, sysfs=self.sysfs, **kwargs)

    def process(self, pid=123, comm="tyr-glquake", start=456):
        path = self.proc / str(pid)
        path.mkdir(exist_ok=True)
        (path / "comm").write_text(comm + "\n")
        (path / "status").write_text(f"Name:\t{comm}\nState:\tS (sleeping)\nThreads:\t1\nVmRSS:\t64 kB\n")
        # stat field22 is starttime; post-comm suffix starts at field3.
        (path / "stat").write_text(f"{pid} ({comm}) S " + "0 " * 18 + f"{start} 0\n")
        (path / "wchan").write_text("futex_wait_queue\n")
        (path / "environ").write_text("PRIVATE_SECRET=must-not-read")
        (path / "cmdline").write_text("--password must-not-read")
        task = path / "task" / str(pid)
        task.mkdir(parents=True, exist_ok=True)
        (task / "comm").write_text(comm)
        (task / "wchan").write_text("futex_wait_queue")
        return path


class ClassificationTests(unittest.TestCase):
    def test_kernel_fault_categories(self):
        cases = {"xdma 0000:01:00.0: render fault: status=0x0004": "render-fault",
                 "xdma 0000:01:00.0: render recovery completed: generation=1->2": "render-recovery",
                 "xdma: DMA transfer timed out": "xdma-error",
                 "pcieport 0000:00:01.0: AER: Corrected error received": "pcie-error",
                 "groad: device offline": "gpu-error",
                 "tyr-glquake[12]: segfault at deadbeef": "quake-kernel-error"}
        for message, expected in cases.items():
            with self.subTest(message=message):
                self.assertEqual(watch.classify(kernel(message)), expected)

    def test_userspace_echo_does_not_impersonate_kernel_fault(self):
        self.assertIsNone(watch.classify({"_TRANSPORT": "stdout", "MESSAGE": "xdma render fault"}))

    def test_umd_and_coredump_are_distinct_evidence(self):
        self.assertEqual(watch.classify({"_TRANSPORT": "game-log", "MESSAGE": "GROAD DRM render failed: stage=submit errno=5"}), "umd-render-error")
        self.assertEqual(watch.classify({"SYSLOG_IDENTIFIER": "systemd-coredump", "MESSAGE": "Process 2 (tyr-glquake) dumped core."}), "quake-coredump")

    def test_sanitizer_omits_environment_and_bounds_serialized_record(self):
        record = watch.sanitize_record(json.dumps({"MESSAGE": "\U0001f642" * 50000,
                                                  "COREDUMP_ENVIRON": "PRIVATE_SECRET"}).encode())
        self.assertLessEqual(len(watch.encoded(record)), watch.MAX_RECORD_BYTES)
        self.assertNotIn("COREDUMP_ENVIRON", record)
        self.assertTrue(record["message_truncated"])
        self.assertIsNone(watch.sanitize_record(b"not JSON"))
        self.assertIsNone(watch.sanitize_record(b"[]"))

    def test_binary_journal_message_is_supported(self):
        self.assertEqual(watch.sanitize_record(b'{"MESSAGE":[65,66,255]}')["MESSAGE"], "AB\ufffd")


class RecorderTests(Workspace):
    def test_output_is_new_and_private(self):
        recorder = self.recorder()
        self.assertEqual(stat.S_IMODE(recorder.output.stat().st_mode), 0o700)
        with self.assertRaises(FileExistsError):
            self.recorder()
        with self.assertRaises(ValueError):
            watch.Recorder(Path("relative"))

    def test_snapshot_is_immediate_fault_and_recovery_deduplicated(self):
        recorder = self.recorder()
        now = time.monotonic()
        recorder.poll_processes(now)
        recorder.consume(kernel("unrelated prehistory"), now)
        recorder.consume(kernel("xdma: render fault: status=4"), now + 1)
        directory = recorder.output / "events/0001"
        self.assertTrue((directory / "snapshot.json").is_file())
        self.assertFalse((directory / "manifest.sha256").exists())
        self.assertEqual(json.loads((directory / "event.json").read_text())["state"], "collecting")
        recorder.consume(kernel("xdma: render recovery completed"), now + 2)
        self.assertEqual(recorder.event_count, 1)
        recorder.advance(now + 12)
        event = json.loads((directory / "event.json").read_text())
        self.assertEqual(event["state"], "complete")
        self.assertEqual([t["kind"] for t in event["triggers"]], ["render-fault", "render-recovery"])
        records = [json.loads(line) for line in (directory / "journal.jsonl").read_text().splitlines()]
        self.assertEqual(len(records), 3)
        for line in (directory / "manifest.sha256").read_text().splitlines():
            digest, name = line.split("  ")
            self.assertEqual(hashlib.sha256((directory / name).read_bytes()).hexdigest(), digest)

    def test_expired_pre_history_not_copied(self):
        recorder = self.recorder()
        now = time.monotonic()
        recorder.consume(kernel("old"), now - 121)
        recorder.consume(kernel("xdma render fault"), now)
        data = (recorder.output / "events/0001/journal.jsonl").read_text()
        self.assertNotIn('"old"', data)

    def test_disappearance_is_exit_unknown_and_pid_reuse_is_seen(self):
        process = self.process()
        recorder = self.recorder()
        now = time.monotonic()
        recorder.poll_processes(now)
        self.assertEqual(recorder.event_count, 0)
        self.process(start=999)
        recorder.poll_processes(now + 2)
        self.assertEqual(recorder.event_count, 1)
        trigger = recorder.event["triggers"][0]
        self.assertEqual(trigger["kind"], "exit-unknown")
        self.assertEqual(trigger["detail"]["starttime"], "456")
        (process / "comm").unlink()
        recorder.poll_processes(now + 4)
        self.assertEqual(recorder.event["trigger_count"], 2)

    def test_incomplete_process_scan_does_not_invent_an_exit(self):
        self.process()
        recorder = self.recorder()
        now = time.monotonic()
        recorder.poll_processes(now)
        with mock.patch.object(watch, "process_sample", return_value={"processes": [], "process_scan_truncated": True}):
            recorder.poll_processes(now + 2)
        self.assertEqual(recorder.event_count, 0)
        self.assertEqual(len(recorder.previous_processes), 1)

    def test_process_privacy_and_cached_sysfs_whitelist(self):
        self.process()
        self.process(456, "unrelated")
        device = self.sysfs / "bus/pci/devices/0000:01:00.0"
        device.mkdir(parents=True)
        (device / "vendor").write_text("0x10ee")
        (device / "aer_dev_fatal").write_text("TOTAL_ERR_FATAL 0")
        real_read = watch.text_file
        accessed = []
        def guarded(path, *args):
            accessed.append(str(path))
            self.assertNotIn(path.name, {"environ", "cmdline", "resource", "resource0", "config", "current_link_speed", "current_link_width"})
            return real_read(path, *args)
        with mock.patch.object(watch, "text_file", side_effect=guarded):
            sample = watch.process_sample(self.proc)
            metadata = watch.hardware_metadata(self.sysfs, self.proc)
        self.assertEqual(len(sample["processes"]), 1)
        self.assertEqual(metadata["pci_devices"][0]["vendor"], "0x10ee")
        self.assertNotIn("PRIVATE_SECRET", json.dumps(sample))
        self.assertNotIn(str(self.proc / "456/status"), accessed)

    def test_bounded_ring_and_diagnostic_counter(self):
        ring = watch.Ring(100)
        for index in range(10):
            ring.add(1, {"message": "x" * 20, "index": index})
        self.assertLessEqual(ring.size, 100)
        self.assertGreater(ring.evicted_for_size, 0)
        ring.expire(122)
        self.assertEqual(ring.size, 0)

    def test_event_quota_finishes_last_event_without_deleting_evidence(self):
        recorder = self.recorder(max_events=1)
        now = time.monotonic()
        recorder.consume(kernel("xdma render fault"), now)
        with self.assertRaisesRegex(watch.EvidenceLimit, "max_events"):
            recorder.advance(now + 11)
        recorder.finish("max_events")
        self.assertTrue((recorder.output / "events/0001/manifest.sha256").is_file())
        self.assertEqual(json.loads((recorder.output / "status.json").read_text())["reason"], "max_events")

    def test_size_quota_preserves_existing_record_and_finishes_manifest(self):
        recorder = self.recorder()
        now = time.monotonic()
        recorder.consume(kernel("xdma render fault"), now)
        initial = (recorder.output / "events/0001/journal.jsonl").read_bytes()
        with mock.patch.object(watch, "MAX_EVENT_BYTES", recorder.event_bytes + 10):
            with self.assertRaises(watch.EvidenceLimit):
                recorder.consume(kernel("large addition"), now + 1)
            recorder.finish("size_limit")
        self.assertEqual((recorder.output / "events/0001/journal.jsonl").read_bytes(), initial)
        self.assertTrue((recorder.output / "events/0001/manifest.sha256").exists())

    def test_interruption_finalizes_current_event_and_status(self):
        recorder = self.recorder()
        recorder.consume(kernel("xdma render fault"), time.monotonic())
        recorder.finish("interrupted")
        status = json.loads((recorder.output / "status.json").read_text())
        self.assertEqual(status["health"], "stopped")
        self.assertEqual(status["reason"], "interrupted")
        self.assertIsNotNone(status["finished_at"])

    def test_trigger_storm_does_not_extend_post_window_or_grow_metadata_forever(self):
        recorder = self.recorder()
        now = time.monotonic()
        for index in range(100):
            recorder.consume(kernel("xdma render recovery failed"), now + index / 100)
        self.assertEqual(len(recorder.event["triggers"]), 16)
        self.assertEqual(recorder.event["trigger_count"], 100)
        self.assertTrue(recorder.event["triggers_truncated"])
        self.assertEqual(recorder.event["close_at"], now + watch.POST_SECONDS)


class GameLogTests(Workspace):
    def test_existing_contents_ignored_then_new_umd_error_captured(self):
        path = self.base / "quake.log"
        path.write_text("old\n")
        log = watch.GameLog(path)
        try:
            self.assertEqual(log.poll(), [])
            with path.open("a") as target:
                target.write("GROAD DRM render failed: stage=wait errno=110\n")
            records = log.poll()
            self.assertEqual(len(records), 1)
            self.assertEqual(watch.classify(records[0]), "umd-render-error")
            recorder = self.recorder()
            recorder.consume(records[0], time.monotonic())
            self.assertTrue((recorder.output / "events/0001/game.jsonl").is_file())
        finally:
            log.close()

    def test_file_can_appear_later_and_rotate(self):
        path = self.base / "quake.log"
        log = watch.GameLog(path)
        try:
            self.assertEqual(log.poll(), [])
            path.write_text("first\n")
            self.assertEqual(log.poll()[0]["MESSAGE"], "first")
            path.rename(self.base / "quake.old")
            path.write_text("next\n")
            self.assertEqual(log.poll()[0]["MESSAGE"], "next")
            self.assertEqual(log.rotations, 1)
        finally:
            log.close()

    def test_fifo_and_symlink_rejected_without_blocking(self):
        fifo = self.base / "fifo"
        os.mkfifo(fifo)
        with self.assertRaises(ValueError):
            watch.GameLog(fifo)
        path = self.base / "regular"
        path.write_text("text")
        link = self.base / "link"
        link.symlink_to(path)
        with self.assertRaises(OSError):
            watch.GameLog(link)

    def test_oversized_line_is_dropped_and_later_line_recovers(self):
        path = self.base / "quake.log"
        path.touch()
        log = watch.GameLog(path)
        try:
            path.write_bytes(b"x" * (watch.MAX_INPUT_LINE * 2) + b"\nvalid\n")
            records = []
            for _ in range(5):
                records.extend(log.poll())
            self.assertEqual([r["MESSAGE"] for r in records], ["valid"])
            self.assertEqual(log.dropped_lines, 1)
        finally:
            log.close()


class JournalTests(unittest.TestCase):
    def stream(self, code):
        return watch.JournalStream([sys.executable, "-u", "-c", code])

    def drain(self, stream):
        records = []
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            records.extend(stream.poll(0.02))
            if stream.process.poll() is not None and not stream.selector.get_map():
                break
        return records

    def test_fake_journal_chunking_oversize_and_bounded_stderr(self):
        code = "import os; os.write(1,b'x'*150000+b'\\n'); os.write(2,b'e'*50000); os.write(1,b'{\"_TRANSPORT\":\"kernel\",\"MESSAGE\":\"ok\"}\\n')"
        stream = self.stream(code)
        try:
            records = self.drain(stream)
            self.assertEqual([r["MESSAGE"] for r in records], ["ok"])
            self.assertEqual(stream.dropped_lines, 1)
            self.assertLessEqual(len(stream.pending), watch.MAX_INPUT_LINE)
            self.assertEqual(len(stream.stderr), 8192)
        finally:
            stream.close()

    def test_close_terminates_child(self):
        stream = self.stream("import time; time.sleep(20)")
        stream.close()
        self.assertIsNotNone(stream.process.poll())

    def test_preflight_requires_kernel_not_user_only_journal(self):
        calls = []
        def factory(command):
            calls.append(command)
            return self.stream('print(\'{"_TRANSPORT":"stdout","MESSAGE":"hello"}\')')
        with self.assertRaisesRegex(RuntimeError, "No confirmed access"):
            watch.journal_preflight(factory)
        self.assertIn("--system", calls[0])
        self.assertIn("_TRANSPORT=kernel", calls[0])

    def test_preflight_accepts_readable_kernel_record(self):
        watch.journal_preflight(lambda command: self.stream('print(\'{"_TRANSPORT":"kernel","MESSAGE":"Linux"}\')'))


class MainTests(Workspace):
    def test_follow_failure_is_fatal_and_child_is_closed(self):
        child = mock.Mock()
        child.poll.return_value = 1
        child.returncode = 1
        stream = mock.Mock(process=child, stderr=b"journal unavailable", dropped_lines=0, invalid_lines=0)
        stream.poll.return_value = []
        real_metadata = watch.hardware_metadata
        with mock.patch.object(watch, "journal_preflight"), \
             mock.patch.object(watch, "hardware_metadata", side_effect=lambda *_: real_metadata(self.sysfs, self.proc)), \
             mock.patch.object(watch, "JournalStream", return_value=stream) as factory:
            result = watch.main(["--output", str(self.base / "run"), "--duration", "1"])
        self.assertEqual(result, 1)
        stream.close.assert_called_once()
        status = json.loads((self.base / "run/status.json").read_text())
        self.assertEqual(status["health"], "error")
        self.assertEqual(status["reason"], "journal_failed")
        self.assertEqual(factory.call_args.args[0][-3:], ["_TRANSPORT=kernel", "+", "SYSLOG_IDENTIFIER=systemd-coredump"])

    def test_sigterm_persists_interrupted_and_closes_journal(self):
        child = mock.Mock()
        child.poll.return_value = None
        stream = mock.Mock(process=child, stderr=b"", dropped_lines=0, invalid_lines=0)
        def interrupted(_timeout):
            os.kill(os.getpid(), signal.SIGTERM)
            return []
        stream.poll.side_effect = interrupted
        with mock.patch.object(watch, "journal_preflight"), \
             mock.patch.object(watch, "hardware_metadata", return_value={}), \
             mock.patch.object(watch, "process_sample", return_value={"processes": [], "process_scan_truncated": False}), \
             mock.patch.object(watch, "JournalStream", return_value=stream):
            result = watch.main(["--output", str(self.base / "run"), "--duration", "1"])
        self.assertEqual(result, 0)
        stream.close.assert_called_once()
        status = json.loads((self.base / "run/status.json").read_text())
        self.assertEqual(status["reason"], "interrupted")


if __name__ == "__main__":
    unittest.main()
