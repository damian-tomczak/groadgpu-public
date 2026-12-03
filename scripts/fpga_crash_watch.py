#!/usr/bin/env python3
"""Start a passive crash recorder on the FPGA host; fetch evidence for analysis.

No bitstream, flash, driver installation, GPU access or game restart is performed.
The start command asks for the SSH account password in the terminal if needed.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import subprocess
import sys
import tarfile
import tempfile
import time
from datetime import datetime, timezone
import uuid

sys.dont_write_bytecode = True
from diagnostic_ssh import SSHConnection, bounded_command, private_directory
from groadgpu_target import load_target, validate_host

ROOT = Path(__file__).resolve().parent.parent
STATE = ROOT / "build/diagnostics/fpga-crash-watch-active.json"
UNIT = "groad-crash-watch"


def save_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as stream:
        json.dump(value, stream, indent=2, ensure_ascii=False)
        stream.write("\n")
        temporary = Path(stream.name)
    temporary.replace(path)


class Remote(SSHConnection):
    """Reuse terminal authentication for subsequent noninteractive collections."""

    def __init__(self, target):
        validate_host(target)
        runtime = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
        private_directory(runtime)
        key = hashlib.sha256(target.encode()).hexdigest()[:12]
        super().__init__(target, runtime / ("groad-watch-" + key), persist=600)

    def run(self, command, *, data=None, timeout=20):
        result = bounded_command(self.args(command), data=data, timeout=timeout)
        if result.returncode:
            raise RuntimeError(f"SSH {self.target}: command failed with exit status {result.returncode}: "
                               + result.stderr.decode(errors="replace")[-2000:])
        return result.stdout


INVENTORY = r'''
import json,sys
from pathlib import Path
root=Path(sys.argv[1])
def read(path):
    if not path.is_file(): return None
    if path.stat().st_size > 1024*1024: raise SystemExit('Oversized metadata')
    return json.loads(path.read_text())
events=[]
for path in sorted((root/'events').glob('*/event.json'))[:16]:
    # The final manifest is the publication barrier, after event.json is closed.
    if not (path.parent/'manifest.sha256').is_file(): continue
    info=read(path)
    events.append({'path':str(path.parent.relative_to(root)), 'info':info})
print(json.dumps({'status':read(root/'status.json'), 'metadata':read(root/'metadata.json'), 'events':events}))
'''


def inventory(remote, state):
    return json.loads(remote.run(["python3", "-c", INVENTORY, state["remote_output"]]))


def collect(remote, state):
    data = inventory(remote, state)
    output = Path(state["local_output"])
    save_json(output / "remote-status.json", data["status"])
    if data["metadata"] is not None:
        save_json(output / "metadata.json", data["metadata"])
    fresh = []
    for event in data["events"]:
        relative = event["path"]
        if not re.fullmatch(r"events/[0-9]{4}", relative):
            raise RuntimeError("Nieprawidłowa ścieżka incydentu")
        destination = output / relative
        if destination.exists() or event["info"].get("state") != "complete":
            continue
        blob = remote.run(["tar", "-C", state["remote_output"], "-czf", "-", relative], timeout=45)
        if len(blob) > 32 * 1024 * 1024:
            raise RuntimeError("Incydent przekroczył limit transferu 32 MiB")
        with tempfile.TemporaryDirectory(prefix="incident-", dir=output) as temporary:
            archive = Path(temporary) / "event.tar.gz"
            archive.write_bytes(blob)
            extracted = Path(temporary) / "unpacked"
            with tarfile.open(archive, "r:gz") as bundle:
                members = []
                unpacked_bytes = 0
                for member in bundle:
                    unpacked_bytes += member.size
                    if unpacked_bytes > 32 * 1024 * 1024 or len(members) == 32:
                        raise RuntimeError("Incydent przekroczył limit rozpakowania")
                    members.append(member)
                if len({m.name.rstrip("/") for m in members}) != len(members):
                    raise RuntimeError("Archiwum incydentu zawiera powtórzone nazwy")
                if any(not (m.isfile() or m.isdir()) or not (m.name == relative or m.name.startswith(relative + "/"))
                       or ".." in Path(m.name).parts for m in members):
                    raise RuntimeError("Nieprawidłowe pliki archiwum incydentu")
                bundle.extractall(extracted, filter="data")
            source = extracted / relative
            manifest = source / "manifest.sha256"
            if not manifest.is_file():
                raise RuntimeError("Incydent nie ma manifestu SHA256")
            expected_files = {p.name for p in source.iterdir() if p.is_file() and p != manifest}
            verified = set()
            if any(not p.is_file() for p in source.iterdir()):
                raise RuntimeError("Incydent zawiera nieoczekiwany podkatalog")
            for line in manifest.read_text().splitlines():
                digest, name = line.split(maxsplit=1)
                name = name.lstrip(" *")
                if (not re.fullmatch(r"[a-f0-9]{64}", digest) or Path(name).name != name
                        or name in verified or name not in expected_files):
                    raise RuntimeError("Nieprawidłowy manifest incydentu")
                if hashlib.sha256((source / name).read_bytes()).hexdigest() != digest:
                    raise RuntimeError("Niezgodny SHA256 incydentu")
                verified.add(name)
            if verified != expected_files or "event.json" not in verified:
                raise RuntimeError("Manifest nie obejmuje wszystkich plików incydentu")
            if json.loads((source / "event.json").read_text()).get("state") != "complete":
                raise RuntimeError("Incydent nie jest jeszcze zamknięty")
            destination.parent.mkdir(exist_ok=True)
            source.rename(destination)
        fresh.append(str(destination))
    warning = None
    if data["status"] and data["status"].get("health") == "running":
        last_poll = data["status"].get("last_poll")
        if last_poll and (datetime.now(timezone.utc) - datetime.fromisoformat(last_poll)).total_seconds() > 60:
            warning = "Brak aktualizacji rejestratora od ponad 60 s; nie oznacza to potwierdzonej awarii GPU."
    result = {"status": data["status"], "new_events": fresh, "local_output": str(output),
              "telemetry_warning": warning}
    save_json(output / "last-collection.json", result)
    return result


def service_command(uid, script, remote_output, service_log, args):
    return ["env", f"XDG_RUNTIME_DIR=/run/user/{uid}", f"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{uid}/bus",
            "systemd-run", "--user", "--collect", "--unit=" + UNIT,
            "--property=CPUQuota=5%", "--property=MemoryMax=192M", "--property=TasksMax=32",
            "--property=Nice=15", "--property=LimitCORE=0",
            "--property=RuntimeMaxSec=" + str(args.duration + 60),
            "--property=StandardOutput=append:" + service_log,
            "--property=StandardError=append:" + service_log,
            "python3", script, "--output", remote_output, "--duration", str(args.duration),
            "--interval", str(args.interval), "--max-events", str(args.max_events),
            *(["--game-log", args.game_log] if args.game_log else [])]


def start(args):
    remote = Remote(args.host)
    remote.connect(interactive=True)
    identity = json.loads(remote.run(["python3", "-c",
        "import json,os; from pathlib import Path; print(json.dumps({'home':str(Path.home()),'uid':os.getuid()}))"]))
    uid = int(identity["uid"])
    home = Path(identity["home"])
    if uid == 0 or not home.is_absolute():
        raise RuntimeError("Rejestrator wymaga zwykłego konta użytkownika")
    environment = ["env", f"XDG_RUNTIME_DIR=/run/user/{uid}", f"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{uid}/bus"]
    unit_state = remote.run(environment + ["systemctl", "--user", "show", UNIT, "--property=ActiveState", "--value"]).strip()
    if unit_state in (b"active", b"activating", b"deactivating"):
        raise RuntimeError("Rejestrator już działa; użyj status lub collect")
    case = "fpga-crash-watch-" + datetime.now().strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:8]
    output = ROOT / "build/diagnostics" / case
    output.mkdir(parents=True, mode=0o700)
    remote_dir = home / ".local/share/groad-crash-watch" / case
    script = remote_dir / "fpga_crash_watch_remote.py"
    remote_output = remote_dir / "capture"
    source = Path(__file__).with_name("fpga_crash_watch_remote.py").read_bytes()
    remote.run(["python3", "-c", "import os,sys; from pathlib import Path; os.umask(0o077); "
        "p=Path(sys.argv[1]); p.parent.mkdir(parents=True,exist_ok=False); "
        "p.write_bytes(sys.stdin.buffer.read())", str(script)], data=source)
    state = {"schema_version": 1, "target": remote.target, "uid": uid, "unit": UNIT,
             "remote_directory": str(remote_dir), "remote_output": str(remote_output),
             "local_output": str(output), "started_at": datetime.now(timezone.utc).isoformat(),
             "collector_sha256": hashlib.sha256(source).hexdigest(), "duration": args.duration}
    save_json(output / "session.json", state)
    save_json(STATE, state)
    remote.run(service_command(uid, str(script), str(remote_output), str(remote_dir / "service.log"), args))
    for _ in range(12):
        data = inventory(remote, state)
        status = data["status"]
        if status and status["health"] == "running":
            print(f"Rejestrator działa na {remote.target}, przez maks. {args.duration // 3600} h.")
            print(f"CPU: 5% jednego rdzenia; RAM: 192 MiB. Wyniki: {output}")
            print("Możesz teraz uruchomić Quake i grać. Pobranie danych: ./scripts/fpga_crash_watch.py collect")
            return
        if status and status["health"] in ("error", "stopped"):
            save_json(output / "remote-status.json", status)
            raise RuntimeError(f"Rejestrator zakończył start: {status}")
        time.sleep(1)
    raise RuntimeError("Nie potwierdzono startu rejestratora; sprawdź status i zdalny service.log")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", nargs="?", choices=("start", "connect", "status", "collect", "stop"), default="start")
    parser.add_argument("--host", metavar="SSH_HOST",
                        help="SSH alias or user@host for start (default: GROADGPU_HOST or the configured FPGA host)")
    parser.add_argument("--duration", type=int, default=28800)
    parser.add_argument("--interval", type=float, default=2)
    parser.add_argument("--max-events", type=int, default=16)
    parser.add_argument("--game-log", help="optional absolute log path on the FPGA host")
    args = parser.parse_args(argv)
    if not 60 <= args.duration <= 86400 or not 1 <= args.interval <= 60 or not 1 <= args.max_events <= 16:
        parser.error("duration 60..86400, interval 1..60, max-events 1..16")
    if args.game_log and not Path(args.game_log).is_absolute():
        parser.error("--game-log wymaga absolutnej ścieżki na komputerze FPGA")
    if args.action == "start":
        args.host = args.host or os.environ.get("GROADGPU_HOST") or load_target().host
        start(args)
        return 0
    if args.host:
        parser.error("--host is only valid for start; other actions use the recorded session host")
    if not STATE.is_file():
        raise RuntimeError("Brak sesji; uruchom ./scripts/fpga_crash_watch.py start w terminalu")
    state = json.loads(STATE.read_text())
    if state.get("unit") != UNIT:
        raise RuntimeError("Plik sesji wskazuje nieprawidłową usługę rejestratora")
    remote = Remote(state["target"])
    remote.connect(interactive=args.action == "connect")
    if args.action == "stop":
        uid = state["uid"]
        remote.run(["env", f"XDG_RUNTIME_DIR=/run/user/{uid}", f"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{uid}/bus",
                    "systemctl", "--user", "stop", state["unit"]])
    result = inventory(remote, state) if args.action in ("status", "connect") else collect(remote, state)
    print(json.dumps(result, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    os.umask(0o077)
    try:
        raise SystemExit(main())
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError, tarfile.TarError) as error:
        print("BŁĄD: " + str(error), file=sys.stderr)
        raise SystemExit(2)
    except KeyboardInterrupt:
        raise SystemExit(130)
