#!/usr/bin/env python3
"""Passive, bounded crash evidence recorder. Never opens GPU/PCI resource files.

Run as the desktop user with access to the system/kernel journal. This program
only reads journalctl, selected proc text files and selected sysfs attributes;
it never submits work, reads MMIO, resets hardware or changes driver settings.
"""
from __future__ import annotations

import argparse
from collections import deque
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import selectors
import signal
import stat
import subprocess
import sys
import time

SCHEMA_VERSION = 1
PRE_SECONDS = 120.0
POST_SECONDS = 10.0
MAX_RECORD_BYTES = 16 * 1024
MAX_INPUT_LINE = 64 * 1024
MAX_JOURNAL_RING = 2 * 1024 * 1024
MAX_SAMPLE_RING = 2 * 1024 * 1024
MAX_GAME_RING = 512 * 1024
MAX_EVENT_BYTES = 8 * 1024 * 1024
MAX_TOTAL_BYTES = 128 * 1024 * 1024
CONTROL_RESERVE = 256 * 1024
MAX_PROCESSES = 8
MAX_THREADS = 32
QUAKE_NAMES = {"quake", "glquake", "tyr-quake", "tyr-glquake", "tyrquake",
               "quakespasm", "quakespasm-sdl2", "vkquake"}
JOURNAL_FIELDS = ("__REALTIME_TIMESTAMP", "__MONOTONIC_TIMESTAMP", "_BOOT_ID",
                  "_TRANSPORT", "SYSLOG_IDENTIFIER", "PRIORITY", "_PID", "_COMM")
STATUS_FIELDS = {"Name", "State", "Tgid", "Pid", "PPid", "Threads", "VmRSS",
                 "VmSize", "voluntary_ctxt_switches", "nonvoluntary_ctxt_switches"}


def stamp() -> str:
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="milliseconds")


def encoded(value) -> bytes:
    return (json.dumps(value, ensure_ascii=True, sort_keys=True) + "\n").encode()


def text_file(path: Path, limit: int = 4096) -> str | None:
    try:
        with path.open("rb") as source:
            return source.read(limit).decode("utf-8", "replace").strip()
    except (OSError, ValueError):
        return None


def listed(path: Path, limit: int):
    """Bound directory enumeration, including on hosts with many tasks/devices."""
    try:
        with os.scandir(path) as entries:
            result = []
            truncated = False
            for entry in entries:
                if len(result) == limit:
                    truncated = True
                    break
                result.append(entry.name)
        return sorted(result), truncated
    except OSError:
        return [], False


def sanitize_record(raw: bytes) -> dict | None:
    try:
        value = json.loads(raw)
    except (ValueError, UnicodeError):
        return None
    if not isinstance(value, dict):
        return None
    record = {}
    for field in JOURNAL_FIELDS:
        item = value.get(field)
        if isinstance(item, str):
            record[field] = item[:256]
    message = value.get("MESSAGE", "")
    # journald represents non-UTF8 messages as byte arrays. Do not render other
    # unexpected compound fields (which could consume unbounded memory).
    if isinstance(message, list) and len(message) <= MAX_INPUT_LINE:
        if all(isinstance(b, int) and 0 <= b <= 255 for b in message):
            message = bytes(message).decode("utf-8", "replace")
        else:
            message = "[unsupported journal MESSAGE]"
    elif not isinstance(message, str):
        message = "[unsupported journal MESSAGE]"
    record["MESSAGE"] = message[:4096]
    record["message_truncated"] = len(message) > 4096
    # ensure_ascii may expand characters 12-fold. Keep serialized records bounded.
    while len(encoded(record)) > MAX_RECORD_BYTES:
        record["MESSAGE"] = record["MESSAGE"][:len(record["MESSAGE"]) // 2]
        record["message_truncated"] = True
    return record


def classify(record: dict) -> str | None:
    message = record.get("MESSAGE", "").lower()
    ident = record.get("SYSLOG_IDENTIFIER", "").lower()
    kernel = record.get("_TRANSPORT") == "kernel" or ident == "kernel"
    if record.get("_TRANSPORT") == "game-log" and "groad drm render failed:" in message:
        return "umd-render-error"
    if kernel:
        if re.search(r"\b(?:groadgpu_ku5p|groad|xdma)\b", message) and "render fault" in message:
            return "render-fault"
        if re.search(r"\b(?:groadgpu_ku5p|groad|xdma)\b", message) and "render recovery" in message:
            return "render-recovery"
        if ("xdma" in message or "groadgpu_ku5p" in message) and re.search(r"error|timed?\s*out|timeout|failed|abort|stuck|wedged", message):
            return "xdma-error"
        if re.search(r"\b(?:pcie|pcieport|aer|pci)\b", message) and re.search(
                r"\baer\b|error|fatal|surprise|link down|completion timeout", message):
            return "pcie-error"
        if re.search(r"\b(?:groadgpu_ku5p|groad|xdma)\b", message) and re.search(r"timeout|timed out|wedged|offline", message):
            return "gpu-error"
        if any(name in message for name in QUAKE_NAMES) and re.search(r"segfault|trap |killed process|oom-kill", message):
            return "quake-kernel-error"
    # A coredump record is evidence of an application failure; it does not prove
    # a hardware fault. Match bounded MESSAGE/COMM, never COREDUMP_ENVIRON.
    if ident == "systemd-coredump" and any(name in message for name in QUAKE_NAMES):
        return "quake-coredump"
    return None


class EvidenceLimit(RuntimeError):
    pass


class Ring:
    def __init__(self, limit: int):
        self.limit = limit
        self.items = deque()
        self.size = 0
        self.evicted_for_size = 0

    def add(self, now: float, value: dict):
        data = encoded(value)
        if len(data) > self.limit:
            self.evicted_for_size += 1
            return
        self.items.append((now, data))
        self.size += len(data)
        self.expire(now)
        while self.size > self.limit:
            self.size -= len(self.items.popleft()[1])
            self.evicted_for_size += 1

    def expire(self, now: float):
        while self.items and self.items[0][0] < now - PRE_SECONDS:
            self.size -= len(self.items.popleft()[1])


class JournalStream:
    """Nonblocking, bounded pipe reader; a noisy journal cannot starve polling."""
    def __init__(self, command: list[str]):
        self.process = subprocess.Popen(command, stdin=subprocess.DEVNULL,
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                        env={**os.environ, "LC_ALL": "C"})
        self.selector = selectors.DefaultSelector()
        for pipe, label in ((self.process.stdout, "out"), (self.process.stderr, "err")):
            os.set_blocking(pipe.fileno(), False)
            self.selector.register(pipe, selectors.EVENT_READ, label)
        self.pending = bytearray()
        self.discarding = False
        self.stderr = bytearray()
        self.dropped_lines = 0
        self.invalid_lines = 0

    def poll(self, timeout: float = 0.0) -> list[dict]:
        result = []
        for key, _ in self.selector.select(timeout):
            # At most 64 KiB per pipe per iteration; main loop checks deadlines.
            budget = 64 * 1024
            while budget > 0:
                try:
                    chunk = os.read(key.fileobj.fileno(), min(4096, budget))
                except BlockingIOError:
                    break
                if not chunk:
                    self.selector.unregister(key.fileobj)
                    break
                budget -= len(chunk)
                if key.data == "err":
                    self.stderr.extend(chunk[:max(0, 8192 - len(self.stderr))])
                    continue
                for part in chunk.splitlines(keepends=True):
                    ended = part.endswith(b"\n")
                    if not self.discarding:
                        if len(self.pending) + len(part) > MAX_INPUT_LINE:
                            self.pending.clear()
                            self.discarding = True
                            self.dropped_lines += 1
                        else:
                            self.pending.extend(part)
                    if ended:
                        if not self.discarding:
                            record = sanitize_record(bytes(self.pending))
                            if record is None:
                                self.invalid_lines += 1
                            else:
                                result.append(record)
                        self.pending.clear()
                        self.discarding = False
        return result

    def close(self):
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait(timeout=3)
        self.selector.close()
        for pipe in (self.process.stdout, self.process.stderr):
            pipe.close()


class GameLog:
    """Tail only newly appended bytes of a user-owned regular file, never pipes."""
    def __init__(self, path: Path):
        if not path.is_absolute():
            raise ValueError("--game-log must be absolute")
        self.path = path
        self.fd = None
        self.identity = None
        self.pending = bytearray()
        self.discarding = False
        self.dropped_lines = 0
        self.rotations = 0
        self._open(initial=True)

    def _open(self, initial=False):
        try:
            fd = os.open(self.path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        except FileNotFoundError:
            return
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            os.close(fd)
            raise ValueError("--game-log must be a user-owned regular file; pipes and devices are forbidden")
        self.fd = fd
        self.identity = (info.st_dev, info.st_ino)
        if initial:
            os.lseek(fd, 0, os.SEEK_END)

    def poll(self) -> list[dict]:
        try:
            info = self.path.lstat()
        except FileNotFoundError:
            return []
        if self.fd is not None and (info.st_dev, info.st_ino) != self.identity:
            self.close()
            self.pending.clear()
            self.discarding = False
            self.rotations += 1
        if self.fd is None:
            self._open()
        if self.fd is None:
            return []
        if os.fstat(self.fd).st_size < os.lseek(self.fd, 0, os.SEEK_CUR):
            os.lseek(self.fd, 0, os.SEEK_SET)
            self.pending.clear()
            self.discarding = False
            self.rotations += 1
        data = os.read(self.fd, 64 * 1024)
        result = []
        for part in data.splitlines(keepends=True):
            ended = part.endswith(b"\n")
            if not self.discarding:
                if len(self.pending) + len(part) > MAX_INPUT_LINE:
                    self.pending.clear()
                    self.discarding = True
                    self.dropped_lines += 1
                else:
                    self.pending.extend(part)
            if ended:
                if not self.discarding:
                    record = sanitize_record(encoded({"_TRANSPORT": "game-log", "SYSLOG_IDENTIFIER": "quake-log",
                                                        "MESSAGE": bytes(self.pending).decode("utf-8", "replace").rstrip("\n")}))
                    record["observed_at"] = stamp()
                    result.append(record)
                self.pending.clear()
                self.discarding = False
        return result

    def close(self):
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None


def journal_preflight(stream_factory=JournalStream):
    stream = stream_factory(["journalctl", "--system", "--boot", "--no-pager",
                             "--output=json", "--lines=1", "_TRANSPORT=kernel"])
    visible = False
    try:
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            records = stream.poll(0.05)
            visible |= any(record.get("_TRANSPORT") == "kernel" for record in records)
            if stream.process.poll() is not None:
                # Drain buffered records after the child exits.
                for _ in range(4):
                    visible |= any(record.get("_TRANSPORT") == "kernel" for record in stream.poll())
                if stream.process.returncode == 0 and visible:
                    return
                break
        detail = bytes(stream.stderr).decode("utf-8", "replace").strip()[:1024]
        raise RuntimeError("No confirmed access to this boot's kernel journal. "
                           "Run as a user with adm/systemd-journal access; no sudo is invoked. "
                           + detail)
    finally:
        stream.close()


def process_sample(proc: Path) -> dict:
    pids, scan_truncated = listed(proc, 32768)
    processes = []
    too_many = False
    for pid in pids:
        if not pid.isdecimal():
            continue
        base = proc / pid
        comm = text_file(base / "comm", 128)
        if comm not in QUAKE_NAMES:
            continue
        if len(processes) >= MAX_PROCESSES:
            too_many = True
            break
        status = text_file(base / "status", 8192) or ""
        fields = {}
        for line in status.splitlines():
            key, sep, value = line.partition(":")
            if sep and key in STATUS_FIELDS:
                fields[key] = value.strip()[:256]
        # starttime disambiguates PID reuse without reading command arguments.
        stat = text_file(base / "stat", 4096) or ""
        tail = stat.rpartition(")")[2].split()
        starttime = tail[19] if len(tail) > 19 and tail[19].isdecimal() else None
        threads, threads_truncated = listed(base / "task", MAX_THREADS)
        processes.append({"pid": int(pid), "comm": comm, "starttime": starttime,
                          "status": fields, "wchan": text_file(base / "wchan", 256),
                          "threads_truncated": threads_truncated,
                          "threads": [{"tid": int(tid),
                                       "comm": text_file(base / "task" / tid / "comm", 128),
                                       "wchan": text_file(base / "task" / tid / "wchan", 256)}
                                      for tid in threads if tid.isdecimal()]})
    return {"time": stamp(), "loadavg": text_file(proc / "loadavg", 512),
            "meminfo": text_file(proc / "meminfo", 8192),
            "pressure": {kind: text_file(proc / "pressure" / kind, 1024)
                         for kind in ("cpu", "memory", "io")},
            "processes": processes,
            "process_scan_truncated": scan_truncated or too_many}


def hardware_metadata(sysfs: Path, proc: Path) -> dict:
    devices, truncated = listed(sysfs / "bus/pci/devices", 1024)
    pci = []
    attributes = ("vendor", "device", "class", "subsystem_vendor", "subsystem_device",
                  "aer_dev_correctable",
                  "aer_dev_nonfatal", "aer_dev_fatal", "aer_rootport_total_err_cor",
                  "aer_rootport_total_err_nonfatal", "aer_rootport_total_err_fatal")
    for name in devices:
        base = sysfs / "bus/pci/devices" / name
        values = {attr: text_file(base / attr, 1024 if attr.startswith("aer_") else 128) for attr in attributes}
        # Save all PCI identities/AER counters, including upstream root ports.
        try:
            driver = (base / "driver").readlink().name
        except OSError:
            driver = None
        pci.append({"address": name, "driver": driver, **values})
    result = {"uname": dict(zip(("sysname", "nodename", "release", "version", "machine"), os.uname())),
            "boot_id": text_file(proc / "sys/kernel/random/boot_id", 128),
            "modules": {name: {key: text_file(sysfs / "module" / name / key, 1024)
                                for key in ("version", "srcversion", "taint", "refcnt")}
                        for name in ("groadgpu_ku5p", "xdma", "groad", "groad_drm")},
            "pci_device_count": len(devices), "pci_scan_truncated": truncated,
            "pci_devices": pci,
            "limitations": ["No GPU ioctl, BAR/config/MMIO reads or hardware writes.",
                            "Module identity and PCI identity do not identify the loaded bitstream.",
                            "Process disappearance does not prove a crash; normal exits also trigger."]}
    # Keep metadata/snapshot files bounded even on a very large PCI system.
    while len(encoded(result)) > 1024 * 1024 and result["pci_devices"]:
        result["pci_devices"] = result["pci_devices"][:len(result["pci_devices"]) // 2]
        result["pci_scan_truncated"] = True
    return result


class Recorder:
    def __init__(self, output: Path, *, proc=Path("/proc"), sysfs=Path("/sys"),
                 duration=28800.0, interval=2.0, max_events=16):
        if not output.is_absolute():
            raise ValueError("--output must be an absolute, fresh directory")
        output.mkdir(mode=0o700, parents=False, exist_ok=False)
        os.chmod(output, 0o700)
        (output / "events").mkdir(mode=0o700)
        self.output, self.proc, self.sysfs = output, proc, sysfs
        self.started = time.monotonic()
        self.event = None
        self.paths = {}
        self.journal = Ring(MAX_JOURNAL_RING)
        self.samples = Ring(MAX_SAMPLE_RING)
        self.game = Ring(MAX_GAME_RING)
        self.previous_processes = {}
        self.event_count = 0
        self.max_events = max_events
        self.event_bytes = 0
        self.status = {"schema_version": SCHEMA_VERSION, "pid": os.getpid(),
                       "health": "starting", "reason": None, "error": None,
                       "started_at": stamp(), "finished_at": None,
                       "last_poll": None, "last_event": None, "event_count": 0,
                       "limits": {"duration_seconds": duration, "interval_seconds": interval,
                                  "max_events": max_events, "pre_seconds": PRE_SECONDS,
                                  "post_seconds": POST_SECONDS, "total_bytes": MAX_TOTAL_BYTES,
                                  "event_bytes": MAX_EVENT_BYTES}, "counters": {}}
        self.write_status()

    def write(self, relative: str, data: bytes, *, append=False, evidence=False):
        previous = self.paths.get(relative, 0)
        new_size = previous + len(data) if append else len(data)
        current = sum(self.paths.values())
        total_limit = MAX_TOTAL_BYTES - (CONTROL_RESERVE if evidence else 0)
        if current - previous + new_size > total_limit:
            raise EvidenceLimit("total evidence size limit")
        if evidence and self.event_bytes + len(data) > MAX_EVENT_BYTES:
            raise EvidenceLimit("event evidence size limit")
        path = self.output / relative
        if append:
            with path.open("ab") as target:
                target.write(data)
                target.flush()
        else:
            temporary = path.with_name(path.name + ".tmp")
            with temporary.open("wb") as target:
                target.write(data)
                target.flush()
                os.fsync(target.fileno())
            os.replace(temporary, path)
        self.paths[relative] = new_size
        if evidence:
            self.event_bytes += len(data)

    def write_status(self):
        self.status["event_count"] = self.event_count
        self.status["counters"].update({"bytes_saved": sum(self.paths.values()),
                                        "journal_ring_size_evictions": self.journal.evicted_for_size,
                                        "sample_ring_size_evictions": self.samples.evicted_for_size})
        self.status["counters"]["game_ring_size_evictions"] = self.game.evicted_for_size
        self.write("status.json", encoded(self.status))

    def initialize(self):
        self.write("metadata.json", encoded(hardware_metadata(self.sysfs, self.proc)))

    def trigger(self, kind: str, detail: dict, now: float):
        if self.event is not None and now >= self.event["close_at"]:
            self.close_event("post_window_complete")
        if self.event is None:
            if self.event_count >= self.max_events:
                raise EvidenceLimit("max_events")
            self.event_count += 1
            directory = f"events/{self.event_count:04d}"
            (self.output / directory).mkdir(mode=0o700)
            self.event_bytes = 0
            self.event = {"schema_version": SCHEMA_VERSION, "id": self.event_count,
                          "directory": directory, "state": "collecting",
                          "started_at": stamp(), "finished_at": None,
                          "close_at": now + POST_SECONDS, "triggers": [],
                          "trigger_count": 0, "triggers_truncated": False,
                          "pre_seconds_requested": PRE_SECONDS,
                          "pre_seconds_available": min(PRE_SECONDS, max(0, now - self.started)),
                          "post_seconds_requested": POST_SECONDS,
                          "note": "An incident groups nearby symptoms, not a proven common cause."}
            self.status["last_event"] = directory
            # Publish the incident immediately, before any further sampling.
            self._add_trigger(kind, detail)
            self.write_status()
            self.journal.expire(now)
            self.samples.expire(now)
            self.game.expire(now)
            for _, data in self.journal.items:
                self.write(directory + "/journal.jsonl", data, append=True, evidence=True)
            for _, data in self.samples.items:
                self.write(directory + "/samples.jsonl", data, append=True, evidence=True)
            for _, data in self.game.items:
                self.write(directory + "/game.jsonl", data, append=True, evidence=True)
            self.write(directory + "/snapshot.json", encoded({
                "time": stamp(), "system": hardware_metadata(self.sysfs, self.proc),
                "sample": process_sample(self.proc)}), evidence=True)
        else:
            self._add_trigger(kind, detail)

    def _add_trigger(self, kind: str, detail: dict):
        self.event["trigger_count"] += 1
        if len(self.event["triggers"]) < 16:
            self.event["triggers"].append({"time": stamp(), "kind": kind, "detail": detail})
        else:
            self.event["triggers_truncated"] = True
        self.write(self.event["directory"] + "/event.json", encoded(self._event_public()))

    def _event_public(self):
        return {key: value for key, value in self.event.items() if key != "close_at"}

    def consume(self, record: dict, now: float):
        was_active = self.event is not None
        is_game = record.get("_TRANSPORT") == "game-log"
        ring = self.game if is_game else self.journal
        filename = "/game.jsonl" if is_game else "/journal.jsonl"
        ring.add(now, record)
        if was_active:
            self.write(self.event["directory"] + filename, encoded(record), append=True, evidence=True)
        kind = classify(record)
        if kind:
            self.trigger(kind, {key: record[key][:1024] for key in ("MESSAGE", "__REALTIME_TIMESTAMP") if key in record}, now)

    def poll_processes(self, now: float):
        sample = process_sample(self.proc)
        self.samples.add(now, sample)
        if self.event is not None:
            self.write(self.event["directory"] + "/samples.jsonl", encoded(sample), append=True, evidence=True)
        current = {(p["pid"], p["starttime"]): p for p in sample["processes"]}
        # An incomplete scan cannot establish that a previously seen PID exited.
        if not sample["process_scan_truncated"]:
            for identity, process in self.previous_processes.items():
                if identity not in current:
                    self.trigger("exit-unknown", {"pid": process["pid"], "comm": process["comm"],
                                                  "starttime": process["starttime"],
                                                  "note": "Disappearance may be a normal exit, exec or crash."}, now)
            self.previous_processes = current
        # Keep the previous complete view during a truncated scan. Accumulating
        # partial views here would both lose exit certainty and grow without a
        # bound when tasks are repeatedly replaced.
        self.status["last_poll"] = stamp()
        self.write_status()

    def advance(self, now: float):
        self.journal.expire(now)
        self.samples.expire(now)
        self.game.expire(now)
        if self.event is not None and now >= self.event["close_at"]:
            self.close_event("post_window_complete")
            if self.event_count >= self.max_events:
                raise EvidenceLimit("max_events")

    def close_event(self, reason: str):
        if self.event is None:
            return
        directory = self.event["directory"]
        self.event.update(state="complete", finished_at=stamp(), completion_reason=reason)
        self.write(directory + "/event.json", encoded(self._event_public()))
        manifest = []
        for path in sorted((self.output / directory).iterdir()):
            if not path.is_file() or path.name.endswith(".tmp") or path.name == "manifest.sha256":
                continue
            digest = hashlib.sha256()
            with path.open("rb") as source:
                os.fsync(source.fileno())
                while block := source.read(64 * 1024):
                    digest.update(block)
            manifest.append(f"{digest.hexdigest()}  {path.name}\n")
        self.write(directory + "/manifest.sha256", "".join(manifest).encode())
        self.event = None
        self.write_status()

    def finish(self, reason: str, error: str | None = None):
        self.close_event(reason)
        self.status.update(health="error" if error else "stopped", reason=reason,
                           error=error, finished_at=stamp())
        self.write_status()


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    result.add_argument("--output", type=Path, required=True)
    result.add_argument("--duration", type=float, default=28800)
    result.add_argument("--interval", type=float, default=2)
    result.add_argument("--max-events", type=int, default=16)
    result.add_argument("--game-log", type=Path, help="optional regular file with game stderr; follows new bytes only")
    return result


def main(argv=None):
    args = parser().parse_args(argv)
    if not 1 <= args.duration <= 86400 or not 0.5 <= args.interval <= 60 or not 1 <= args.max_events <= 64:
        parser().error("duration must be 1..86400 seconds, interval 0.5..60, max-events 1..64")
    os.umask(0o077)
    recorder = None
    stream = None
    game_log = None
    stopped = False
    journal_since = int(time.time())

    def stop(_signum, _frame):
        nonlocal stopped
        stopped = True

    previous_handlers = {number: signal.signal(number, stop) for number in (signal.SIGINT, signal.SIGTERM)}
    try:
        recorder = Recorder(args.output, duration=args.duration, interval=args.interval, max_events=args.max_events)
        recorder.initialize()
        if args.game_log is not None:
            game_log = GameLog(args.game_log)
            recorder.status["game_log"] = str(args.game_log)
        journal_preflight()
        stream = JournalStream(["journalctl", "--system", "--boot", "--no-pager",
                                "--output=json", "--follow", f"--since=@{journal_since}",
                                "_TRANSPORT=kernel", "+", "SYSLOG_IDENTIFIER=systemd-coredump"])
        recorder.status["health"] = "running"
        recorder.write_status()
        deadline = time.monotonic() + args.duration
        next_poll = 0.0
        while not stopped and time.monotonic() < deadline:
            now = time.monotonic()
            recorder.advance(now)
            for record in stream.poll(0.1):
                recorder.consume(record, time.monotonic())
            if game_log is not None:
                for record in game_log.poll():
                    recorder.consume(record, time.monotonic())
            if stream.process.poll() is not None:
                raise RuntimeError(f"journalctl follow exited ({stream.process.returncode}); "
                                   + bytes(stream.stderr).decode("utf-8", "replace")[:1024])
            if now >= next_poll:
                recorder.status["counters"].update(journal_oversized_lines=stream.dropped_lines,
                                                    journal_invalid_lines=stream.invalid_lines)
                if game_log is not None:
                    recorder.status["counters"].update(game_oversized_lines=game_log.dropped_lines,
                                                        game_rotations=game_log.rotations)
                recorder.poll_processes(now)
                next_poll = now + args.interval
        recorder.finish("interrupted" if stopped else "duration")
        return 0
    except EvidenceLimit as error:
        if recorder is not None:
            recorder.finish("max_events" if str(error) == "max_events" else "size_limit")
        return 0
    except (OSError, RuntimeError, ValueError) as error:
        if recorder is not None:
            try:
                recorder.finish("journal_failed" if "journal" in str(error).lower() else "collector_failed", str(error))
            except (OSError, EvidenceLimit):
                pass  # Disk failure may also prevent persisting the final status.
        print(f"fpga-crash-watch: {error}", file=sys.stderr)
        return 1
    finally:
        if stream is not None:
            stream.close()
        if game_log is not None:
            game_log.close()
        for number, handler in previous_handlers.items():
            signal.signal(number, handler)


if __name__ == "__main__":
    raise SystemExit(main())
