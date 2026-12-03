#!/usr/bin/env python3
"""Transfer the laptop release to the configured FPGA host and install it."""

import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shlex
import stat
import subprocess
import sys
import tempfile

from groadgpu_target import Target, load_target, ssh_argv


@contextmanager
def ssh_connection(host: str):
    # Keep the socket private and the path below the Unix socket length limit.
    with tempfile.TemporaryDirectory(prefix="groadgpu-", dir="/tmp") as directory:
        socket = f"{directory}/ssh"
        options = ["-S", socket, "-o", "BatchMode=yes"]
        master = ["ssh", "-M", "-N", "-f", "-S", socket, "-o", "ConnectTimeout=10"]
        if not sys.stdin.isatty():
            master += ["-o", "BatchMode=yes"]
        subprocess.run([*master, "--", host], check=True)
        try:
            yield options
        finally:
            subprocess.run(["ssh", *options, "-O", "exit", "--", host],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def release_manifest(output: Path, kernel: str) -> dict[str, tuple[str, int]]:
    files = {}
    for path in sorted(output.rglob("*")):
        name = path.relative_to(output).as_posix()
        # package_output.sh retains the player's configs, saves and demos in id1.
        if name.startswith("apps/id1/") and not re.fullmatch(
                r"apps/id1/(?:pak[01]\.pak|music/track[0-9][0-9]\.ogg)", name):
            continue
        if path.is_symlink():
            raise ValueError(f"Nieoczekiwane dowiązanie symboliczne w wydaniu: {name}")
        if path.is_dir():
            continue
        if not path.is_file() or any(c in name for c in "\r\n\\"):
            raise ValueError(f"Nieoczekiwany plik wydania: {name!r}")
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        files[name] = (digest.hexdigest(), stat.S_IMODE(path.stat().st_mode))
    required = ("install.sh", "mygpu/lib/libgroadumd.so.1", "mygpu/lib/libgroadgl1.so.1",
                f"mygpu/modules/{kernel}/groadgpu_ku5p.ko", f"mygpu/modules/{kernel}/groadgpu_tang.ko",
                "apps/quake", "apps/tyr-glquake", "apps/tyr-glquake-tang-read-stream", "apps/piglit",
                "apps/groad_lighting")
    for name in required:
        if name not in files:
            raise ValueError(f"Brak pliku wydania {name}. Zbuduj wydanie przez make groadgpu-output.")
    return files


def installed_checksums(files: dict[str, tuple[str, int]], kernel: str) -> str:
    paths = {}
    for module in ("groadgpu_ku5p.ko", "groadgpu_tang.ko"):
        paths[f"mygpu/modules/{kernel}/{module}"] = f"/lib/modules/{kernel}/updates/groadgpu/{module}"
    for library in ("libgroadumd.so.1", "libgroadgl1.so.1"):
        paths[f"mygpu/lib/{library}"] = f"/usr/local/lib/{library}"
    game = "tyr-glquake-tang-read-stream"
    paths[f"apps/{game}"] = f"/usr/local/libexec/groadgpu/{game}"
    return "".join(f"{files[name][0]}  {installed}\n" for name, installed in paths.items())


# Exit 42 requests a transfer. A distinct failure from SSH, verification or
# the installer must propagate to make. sudo keeps stdin free for its prompt.
APPLY = """\
set -eu
cd -- "$1"
phase=$2
id=$3
checksums=$4
modes=$5
system_checksums=$6
interactive=$7
force_reinstall=$8
shift 8
verify() {
    for file do [ -f "$file" ] && [ ! -L "$file" ] || return 1; done
    actual_modes=$(stat -c '%a %n' -- "$@") || return 1
    [ "$modes" = "$actual_modes" ] || return 1
    printf '%s' "$checksums" | sha256sum --strict --quiet --check -
}
if [ "$phase" = probe ]; then
    verify "$@" >/dev/null 2>&1 || exit 42
else
    verify "$@" || { echo 'Weryfikacja sum SHA-256 lub praw plików po rsync nie powiodła się.' >&2; exit 1; }
fi
receipt=/var/lib/groadgpu/installed-release
same_installation() {
    read -r saved_id saved_uid bdf || return 1
    [ "$saved_id" = "$id" ] && [ "$saved_uid" = "$(id -u)" ] && [ -n "$bdf" ] || return 1
    device=/sys/bus/pci/devices/$bdf
    [ -r "$device/vendor" ] && [ -r "$device/device" ] || return 1
    [ "$(cat "$device/vendor")" = 0x22c2 ] && [ "$(cat "$device/device")" = 0x1100 ] || return 1
    # The rest of the root-owned receipt covers the modprobe and udev files.
    sha256sum --strict --status --check -
}
if [ "$force_reinstall" = no ] && [ -r "$receipt" ] && same_installation < "$receipt" &&
    printf '%s' "$system_checksums" | sha256sum --strict --status --check -; then
    echo 'Wydanie już zainstalowane. Pomijam sudo ./install.sh.'
    exit 0
fi
echo 'Pliki wydania zweryfikowane. Uruchamiam sudo ./install.sh.'
set -- ./install.sh --release-id "$id"
if [ "$interactive" = no ]; then set -- -n "$@"; fi
sudo "$@" || { status=$?; echo "Instalacja zakończyła się błędem (kod $status)." >&2; exit 1; }
"""


@contextmanager
def remote_script(remote, body):
    # Dropbear limits SSH exec command length. Stream the manifest and the
    # verifier through stdin, then use a separate SSH command/TTY for sudo.
    create = """\
set -eu
dir=$(mktemp -d /tmp/groadgpu-deploy.XXXXXXXX)
trap 'rm -f -- "$dir/apply"; rmdir -- "$dir"' EXIT
cat > "$dir/apply"
printf '%s\\n' "$dir"
trap - EXIT
"""
    directory = remote(["sh", "-c", create], input=body, text=True, stdout=subprocess.PIPE).stdout.strip()
    if not re.fullmatch(r"/tmp/groadgpu-deploy\.[A-Za-z0-9]{8}", directory):
        raise ValueError("Nie udało się ustalić ścieżki tymczasowej na komputerze FPGA.")
    path = directory + "/apply"
    try:
        yield path
    finally:
        cleanup = 'rm -f -- "$1/apply" && rmdir -- "$1"'
        if remote(["sh", "-c", cleanup, "cleanup", directory], check=False).returncode:
            print(f"Nie udało się usunąć katalogu tymczasowego na hoście FPGA: {directory}", file=sys.stderr)


def deploy(target: Target, output: Path, expected_kernel: str | None, *, force_reinstall: bool = False) -> None:
    with ssh_connection(target.host) as options:
        def remote(args, check=True, **kwargs):
            tty = kwargs.pop("tty", False)
            return subprocess.run(ssh_argv(target.host, args, options=options, tty=tty), check=check, **kwargs)

        kernel = remote(["uname", "-r"], stdout=subprocess.PIPE, text=True).stdout.strip()
        if expected_kernel and expected_kernel != kernel:
            raise ValueError(f"Host FPGA działa na jądrze {kernel}, a wydanie zbudowano dla {expected_kernel}.")
        # Share the output packager's lock across hashing and rsync.
        fd = os.open(output, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(fd, fcntl.LOCK_SH)
            files = release_manifest(output, kernel)
            remote(["mkdir", "-p", "--", target.directory])
            lock = ["flock", "-x", "--", target.directory]
            checks = "".join(f"{digest}  {name}\n" for name, (digest, _) in files.items())
            modes = "\n".join(f"{mode:o} {name}" for name, (_, mode) in files.items())
            release_id = hashlib.sha256(f"{checks}\0{modes}".encode()).hexdigest()
            tty = sys.stdin.isatty()

            data = [release_id, checks, modes, installed_checksums(files, kernel),
                    "yes" if tty else "no", "yes" if force_reinstall else "no", *files]
            script = f'set -- {shlex.quote(target.directory)} "$1" {shlex.join(data)}\n' + APPLY
            with remote_script(remote, script) as path:
                run = [*lock, "sh", path]
                result = remote([*run, "probe"], check=False, tty=tty)
                if result.returncode != 42:
                    result.check_returncode()
                    return
                print(f"Synchronizuję wydanie z {target.host}:{target.directory}", flush=True)
                subprocess.run(["rsync", "-pt", "--omit-dir-times", "--checksum", "--delay-updates", "-s",
                                "--from0", "--files-from=-", "-e", shlex.join(["ssh", *options]),
                                "--rsync-path", shlex.join([*lock, "rsync"]), "--", f"{output}/",
                                f"{target.host}:{target.directory}/"],
                               input=b"".join(os.fsencode(name) + b"\0" for name in files), check=True)
                remote([*run, "verify"], tty=tty)
        finally:
            os.close(fd)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--output", type=Path, help="release directory built by make groadgpu-output")
    mode.add_argument("--check-config", action="store_true", help="validate deployment configuration")
    parser.add_argument("--kernel", help="expected kernel release on target")
    parser.add_argument("--force-reinstall", action="store_true", help="run install.sh even for an already installed release")
    args = parser.parse_args()
    if args.force_reinstall and args.output is None:
        parser.error("--force-reinstall requires --output")
    try:
        target = load_target()
        if args.output:
            deploy(target, args.output.resolve(strict=True), args.kernel, force_reinstall=args.force_reinstall)
    except subprocess.CalledProcessError as exc:
        print(f"GROADGPU deploy: {exc.cmd[0]} zakończył się błędem (kod {exc.returncode}).", file=sys.stderr)
        return 1
    except (OSError, ValueError) as exc:
        print(f"GROADGPU deploy: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
