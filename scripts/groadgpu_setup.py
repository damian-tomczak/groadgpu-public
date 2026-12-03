#!/usr/bin/env python3
"""Configure and verify the laptop and FPGA host used by groadgpu-deploy."""

import argparse
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys

from groadgpu_target import Target, config_path, load_target, save_target, ssh_argv


ROOT = Path(__file__).resolve().parents[1]
LOCAL_TOOLS = (
    "ssh", "rsync", "make", "bash", "bwrap", "curl", "dpkg-deb", "tar", "xz",
    "flock", "sha256sum", "readelf", "ld", "as", "nm", "objcopy", "modinfo", "modprobe",
)

# Run as the SSH account. Only probes that are necessary for the install block it.
REMOTE_CHECK = """\
set -eu
PATH=$PATH:/usr/sbin:/sbin
fail() { printf '%s\\n' "$*" >&2; exit 1; }
kernel=$(uname -r)
arch=$(uname -m)
printf 'Host FPGA: %s, Linux %s\\n' "$arch" "$kernel"
[ "$arch" = x86_64 ] || fail "Wydanie wymaga komputera FPGA x86_64."
[ "$kernel" = "$1" ] || fail "Sterowniki będą budowane dla $1, a uruchomione jądro to $kernel."
for cmd in bash rsync flock sha256sum sudo ldconfig modinfo depmod modprobe udevadm setfacl setcap getent; do
    command -v "$cmd" >/dev/null || fail "Brak narzędzia na komputerze FPGA: $cmd"
done
getent group render >/dev/null || fail "Instalacja aplikacji wymaga systemowej grupy render."

dir=$2
[ ! -e "$dir" ] || [ -d "$dir" ] || fail "Cel wdrożenia nie jest katalogiem: $dir"
while [ ! -d "$dir" ]; do
    [ ! -e "$dir" ] && [ ! -L "$dir" ] || fail "Błędna ścieżka docelowa: $dir"
    dir=$(dirname -- "$dir")
done
[ -w "$dir" ] && [ -x "$dir" ] || fail "Konto SSH wymaga prawa zapisu i wejścia do $dir."

tang=0
ku5p=0
for pci in /sys/bus/pci/devices/*; do
    [ -r "$pci/vendor" ] && [ -r "$pci/device" ] || continue
    case "$(cat "$pci/vendor"):$(cat "$pci/device")" in
        0x22c2:0x1100) tang=$((tang + 1)) ;;
        0x10ee:0x9034) ku5p=$((ku5p + 1)) ;;
    esac
done
printf 'PCIe: Tang 22c2:1100 × %s, KU5P 10ee:9034 × %s\\n' "$tang" "$ku5p"
[ "$tang" -eq 1 ] || fail "install.sh wymaga dokładnie jednej karty Tang 22c2:1100."
if [ "$ku5p" -eq 0 ]; then
    echo "Uwaga: aplikacje KU5P wymagają widocznej karty 10ee:9034." >&2
fi
"""


def check_laptop():
    if (platform.system(), platform.machine()) != ("Linux", "x86_64"):
        raise ValueError("Budowa wydania wymaga laptopa z Linuksem x86_64.")
    missing = [tool for tool in LOCAL_TOOLS if not shutil.which(tool)]
    if missing:
        raise ValueError("Brak narzędzi w PATH laptopa: " + ", ".join(missing))
    if not (ROOT / "tyrquake/Makefile").is_file():
        raise ValueError("Pobierz TyrQuake poleceniem git submodule update --init --recursive.")
    if not (ROOT / "tests/gl1/piglit/upstream/COPYING").is_file():
        raise ValueError("Pobierz Piglit poleceniem git submodule update --init -- tests/gl1/piglit/upstream.")
    if subprocess.run(["bwrap", "--unshare-all", "--ro-bind", "/", "/", "--dev", "/dev",
                       "--proc", "/proc", "/bin/true"]).returncode:
        raise ValueError("Test bwrap nie powiódł się. Budowa userspace wymaga przestrzeni nazw użytkownika.")
    print("Laptop gotowy do budowy wydania dla x86_64.", flush=True)


def prompt(label, default):
    value = input(f"{label} [{default}]: " if default else f"{label}: ").strip()
    return value or default


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="sprawdź zapisaną konfigurację")
    parser.add_argument("--non-interactive", action="store_true", help="wyłącz pytania i interaktywne logowanie SSH")
    args = parser.parse_args()
    path = config_path()
    interactive = sys.stdin.isatty() and not args.non_interactive
    options = ["-o", "ConnectTimeout=10"]
    if not interactive:
        options += ["-o", "BatchMode=yes"]
    saved = None
    if args.check or path.exists():
        try:
            saved = load_target(path)
        except ValueError as exc:
            if args.check:
                raise
            print(f"Poprzednie ustawienia są nieprawidłowe. {exc}", file=sys.stderr)
    check_laptop()
    if args.check:
        target = saved
    else:
        host = os.environ.get("GROADGPU_HOST")
        if not host:
            host = saved.host if saved else None
            if interactive:
                host = prompt("Komputer FPGA (użytkownik@host lub alias SSH)", host)
        if not host:
            raise ValueError("Podaj GROADGPU_HOST=użytkownik@host lub uruchom make groadgpu-setup w terminalu.")
        directory = os.environ.get("GROADGPU_REMOTE_DIR")
        if not directory:
            if saved and saved.host == host:
                directory = saved.directory
            else:
                home = subprocess.check_output(ssh_argv(host, ["printenv", "HOME"], options=options),
                                               text=True).rstrip("\n")
                if not home.startswith("/") or "\n" in home:
                    raise ValueError("Nie udało się odczytać bezwzględnej ścieżki HOME przez SSH.")
                directory = f"{home.rstrip('/')}/mygpu/output"
            if interactive:
                directory = prompt("Katalog wydania na komputerze FPGA", directory)
        target = Target(host, directory)

    kernel = os.environ.get("GROAD_KERNEL_RELEASE") or os.uname().release
    print(f"Sprawdzam {target.host} i katalog {target.directory}.", flush=True)
    command = ["sh", "-c", REMOTE_CHECK, "groadgpu-setup", kernel, target.directory]
    if subprocess.run(ssh_argv(target.host, command, options=options)).returncode:
        raise ValueError("Sprawdzenie hosta nie powiodło się. Szczegóły powyżej.")
    if not args.check:
        save_target(target, path)
        print(f"Zapisano ustawienia w {path}.")
    print("Aby zbudować i zainstalować wydanie, uruchom make groadgpu-deploy. Instalator użyje sudo.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError, EOFError) as exc:
        sys.exit(f"groadgpu-setup: {exc}")
