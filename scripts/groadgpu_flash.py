#!/usr/bin/env python3
"""Program selected release images using the USB/JTAG adapters on the FPGA host."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import uuid

from groadgpu_deploy import ssh_connection
from groadgpu_target import load_target, ssh_argv, validate_host


ROOT = Path(__file__).resolve().parents[1]
IMAGES = {"tang": "tang/taau.fs", "ku5p": "ku5p/fury.mcs"}
HELPERS = {"tang": "release_flash_tang.py", "ku5p": "program_flash.sh"}


def stage_release(stage: Path, output: Path, cards: tuple[str, ...]) -> str:
    pinned = {}
    for line in (output / "flash/SHA256SUMS").read_text().splitlines():
        digest, name = line.split("  ")
        if name not in IMAGES.values() or name in pinned or not re.fullmatch("[0-9a-f]{64}", digest):
            raise ValueError("Błędny manifest obrazów flash/SHA256SUMS.")
        pinned[name] = digest

    sums = []
    for card in cards:
        name = IMAGES[card]
        source = output / "flash" / name
        destination = stage / source.name
        if source.is_symlink() or not source.is_file():
            raise ValueError(f"Missing regular flash image: {source}")
        stream = source.open("rb")
        digest = hashlib.sha256()
        with stream, destination.open("xb") as target:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
                target.write(chunk)
        if digest.hexdigest() != pinned.get(name):
            raise ValueError(f"Obraz {name} nie zgadza się z SHA-256 wydania.")
        sums.append(f"{digest.hexdigest()}  {destination.name}\n")
    for name in ["flash_release.sh", *(HELPERS[card] for card in cards)]:
        data = (ROOT / "scripts" / name).read_bytes()
        (stage / name).write_bytes(data)
        sums.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
    manifest = "".join(sums).encode()
    (stage / "SHA256SUMS").write_bytes(manifest)
    return hashlib.sha256(manifest).hexdigest()


PREPARE_JOB = """\
set -eu
umask 077
root=${XDG_STATE_HOME:-"$HOME/.local/state"}/groadgpu/flash
mkdir -p -- "$root"
dir=$root/$1
mkdir -- "$dir"
: > "$dir/program.log"
id -un
printf '%s\\n' "$dir"
"""


def flash(choice: str, check_only: bool) -> None:
    host = os.environ.get("GROADGPU_HOST") or load_target().host
    validate_host(host)
    cards = tuple(IMAGES) if choice == "both" else (choice,)
    output = Path(os.getenv("GROAD_OUTPUT_DIR") or ROOT / "output")
    unit = "groadgpu-flash-" + uuid.uuid4().hex
    vivado = os.getenv("GROADGPU_VIVADO_LAB", "")
    gowin = os.getenv("GROADGPU_GOWIN_PROGRAMMER", "")
    location = os.getenv("GROADGPU_TANG_LOCATION", "")
    if "tang" in cards and location and not re.fullmatch(r"[0-9]+", location):
        raise ValueError("GROADGPU_TANG_LOCATION musi być numerem lokalizacji USB.")
    with tempfile.TemporaryDirectory(prefix="groadgpu-flash-") as tmp:
        stage = Path(tmp)
        manifest_hash = stage_release(stage, output, cards)
        with ssh_connection(host) as options:
            def remote(args, *, tty=False, **kwargs):
                return subprocess.run(ssh_argv(host, args, options=options, tty=tty), **kwargs)

            account, job = remote(["sh", "-c", PREPARE_JOB, "flash", unit],
                                  check=True, stdout=subprocess.PIPE, text=True).stdout.splitlines()
            if not job.startswith("/") or not job.endswith("/" + unit):
                raise ValueError("Host zwrócił błędną ścieżkę roboczą.")
            print(f"Host {host}, karty: {', '.join(cards)}. Log na hoście: {job}/program.log", flush=True)
            subprocess.run(["rsync", "-ptzs", "-e", shlex.join(["ssh", *options]), "--",
                            *sorted(str(path) for path in stage.iterdir()), f"{host}:{job}/"], check=True)

            # The system service can complete a write even if SSH disconnects.
            # Do not attach the programmer's stdout or stdin to the SSH session.
            tty = sys.stdin.isatty()
            inhibitor = [] if check_only else [
                "systemd-inhibit", "--what=sleep:shutdown", "--mode=block", "--who=GROADGPU",
                "--why=Programowanie i weryfikacja flash FPGA", "--",
            ]
            cmd = ["sudo", *([] if tty else ["-n"]), "systemd-run", "--wait", "--collect",
                   "--service-type=exec", "--expand-environment=no", "--unit=" + unit, "--", *inhibitor, "/bin/bash",
                   job + "/flash_release.sh", choice, "check" if check_only else "program",
                   account, manifest_hash, vivado, gowin, location]
            try:
                remote(cmd, tty=tty, check=True)
            finally:
                remote(["cat", "--", job + "/program.log"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("board", choices=("tang", "ku5p", "both"))
    parser.add_argument("--check", choices=("0", "1"), default="0", help="1 sprawdza obrazy i programatory bez zapisu")
    args = parser.parse_args()
    try:
        flash(args.board, args.check == "1")
    except (OSError, ValueError, EOFError, lzma.LZMAError, subprocess.CalledProcessError) as error:
        sys.exit(f"GROADGPU flash: {error}")
