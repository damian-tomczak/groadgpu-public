#!/usr/bin/env python3
"""Check or program the release image with the Tang's host-side Gowin USB cable."""

import argparse
import os
from pathlib import Path
import pwd
import re
import shutil
import subprocess
import sys
import time


DEVICE = "GW5AST-138B"
JTAG_ID = 0x0001081B
PCI = Path("/sys/bus/pci/devices")
MODULES = Path("/sys/module")
DRIVERS = ("groadgpu_tang", "gowin_demo")
ERROR_MASK = 0xf | (1 << 4) | (1 << 9) | (1 << 19) | (1 << 21)


def programmer_path(explicit):
    if explicit:
        path = Path(explicit)
    elif found := shutil.which("programmer_cli"):
        path = Path(found)
    else:
        home = Path.home()
        if os.environ.get("SUDO_USER"):
            home = Path(pwd.getpwnam(os.environ["SUDO_USER"]).pw_dir)
        tools = {p.resolve() for root in (home, Path("/opt")) for pattern in
                 ("Gowin*/Programmer/bin/programmer_cli", "gowin*/Programmer/bin/programmer_cli")
                 for p in root.glob(pattern) if os.access(p, os.X_OK)}
        if len(tools) != 1:
            raise ValueError("Wskaż ścieżkę programatora Gowin na hoście przez GROADGPU_GOWIN_PROGRAMMER.")
        path = tools.pop()
    if not path.is_file() or not os.access(path, os.X_OK):
        raise ValueError(f"Brak wykonywalnego programatora Gowin: {path}")
    return path.resolve()


def image_usercode(image):
    with image.open("rb") as f:
        header = f.read(4096).decode("ascii")
    fields = {}
    for line in header.splitlines():
        if not line.startswith("//"):
            break
        key, sep, value = line[2:].partition(":")
        if sep:
            fields[key] = value.strip()
    if (fields.get("Device"), fields.get("Device Version"), fields.get("Part Number")) != (
            "GW5AST-138", "B", "GW5AST-LV138FPG676AC1/I0"):
        raise ValueError("Obraz FS nie jest przeznaczony dla Tanga GW5AST-138B FPG676A.")
    if not re.fullmatch(r"0x[0-9a-fA-F]{1,8}", fields.get("UserCode", "")):
        raise ValueError("Brak prawidłowego UserCode w nagłówku obrazu FS.")
    return int(fields["UserCode"], 16)


def invoke(tool, args):
    result = subprocess.run([tool, *args], cwd=tool.parent, stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    if result.returncode or re.search(r"^\s*(?:error|failed)\s*:|\b(?:program|verify)[^\n]*\bfailed[.!]", result.stdout, re.I | re.M):
        raise ValueError(f"Programmer Gowin {args}: kod {result.returncode}\n{result.stdout[-1500:]}")
    return result.stdout


def cable_command(tool, location, *args):
    text = invoke(tool, ["--cable-index", "5", "--channel", "0", "--location", location,
                         "--frequency", "15MHz", "--device", DEVICE, *args])
    target = re.findall(r"^\s*Target Cable:\s*Gowin USB Cable\(WINUSB\)/\d+/(\d+)/[^@\s]+@15MHz\s*$",
                        text, re.M)
    if target != [location]:
        raise ValueError(f"Programmer nie potwierdził kabla WINUSB w lokalizacji {location}.")
    return text


def is_tang_scan(text):
    ids = re.findall(r"^\s*ID:\s*(0x[0-9a-fA-F]+)\s*$", text, re.M)
    counts = re.findall(r"^\s*(\d+) device\(s\) found!\s*$", text, re.M)
    return counts == ["1"] and len(ids) == 1 and int(ids[0], 16) == JTAG_ID


def select_cable(tool, requested):
    listing = invoke(tool, ["--scan-cables", "L"])
    rows = re.findall(r"Cable found:\s*Gowin USB Cable\(WINUSB\)/\d+/(\d+)/[^\s]+\s+\(USB location:(\d+)\)", listing)
    locations = [loc for loc, confirmed in rows if loc == confirmed]
    if len(set(locations)) != len(locations) or (requested and requested not in locations):
        raise ValueError(f"Niejednoznaczna lub nieobecna lokalizacja kabla Tanga: {locations}")
    matches = []
    for location in ([requested] if requested else locations):
        try:
            if is_tang_scan(cable_command(tool, location, "--scan")):
                matches.append(location)
        except ValueError as error:
            # A second FTDI cable can serve the Xilinx board. If it cannot be
            # identified, require an explicit Tang location before any write.
            raise ValueError(f"Skan kabla {location} niejednoznaczny. Wybierz lokalizację Tanga. {error}") from error
    if len(matches) != 1:
        raise ValueError(f"Oczekiwano jednego łańcucha JTAG z ID 0x{JTAG_ID:08X}. Lokalizacje Tanga: {matches}.")
    return matches[0]


def pci_state():
    cards = [dev for dev in PCI.iterdir() if (dev / "vendor").read_text().strip() == "0x22c2"
             and (dev / "device").read_text().strip() == "0x1100"]
    if len(cards) > 1:
        raise ValueError("Więcej niż jeden endpoint PCIe Tanga 22c2:1100.")
    modules = [name for name in DRIVERS if (MODULES / name).is_dir()]
    for name in modules:
        if (MODULES / name / "refcnt").read_text().strip() != "0":
            raise ValueError(f"Moduł {name} jest zajęty. Zamknij aplikacje używające Tanga; kwarantanna DMA wymaga restartu.")
    card = cards[0] if cards else None
    if card and (card / "driver").exists():
        owner = (card / "driver/module").resolve(strict=True).name
        if owner not in modules:
            raise ValueError(f"Endpoint {card.name} jest używany przez inny sterownik: {owner}")
    return card, modules


def check_dma_idle(card):
    with (card / "config").open("rb") as f:
        cfg = f.read(256)
    def word(i):
        return int.from_bytes(cfg[i:i + 2], "little")

    if len(cfg) != 256 or (word(0), word(2)) != (0x22c2, 0x1100) or word(4) & 4 or not word(6) & 0x10:
        raise ValueError(f"Brak potwierdzenia bezczynności PCIe {card.name} (bus mastering lub brak konfiguracji).")
    offset = cfg[0x34]
    visited = set()
    while 0x40 <= offset <= 0xfc and offset % 4 == 0 and offset not in visited:
        visited.add(offset)
        if cfg[offset] == 0x10 and offset <= 0xf4 and not word(offset + 10) & (1 << 5):
            return
        offset = cfg[offset + 1]
    raise ValueError(f"Nie potwierdzono braku oczekujących transakcji PCIe na {card.name}.")


def register(text, name):
    values = re.findall(re.escape(name) + r" is:\s*(0x[0-9a-fA-F]{1,8})\b", text)
    if len(values) != 1:
        raise ValueError(f"Brak jednoznacznego odczytu {name}.")
    return int(values[0], 16)


def run(args):
    image = args.image.resolve(strict=True)
    expected = image_usercode(image)
    tool = programmer_path(args.programmer)
    location = select_cable(tool, args.location)
    card, modules = pci_state()
    if card:
        check_dma_idle(card)
    print(f"Tang: {tool}, WINUSB {location}, JTAG 0x{JTAG_ID:08X}, UserCode obrazu 0x{expected:08X}.", flush=True)
    if args.action == "check":
        return
    for name in modules:
        subprocess.run(["rmmod", name], check=True)  # Normal unload refuses active users and DMA quarantine.
    current, remaining = pci_state()
    if current != card or remaining or (card and (card / "driver").exists()):
        raise ValueError("Stan sterownika lub wskazanie endpointu Tanga zmieniło się przed zapisem.")
    if card:
        check_dma_idle(card)
        (card / "remove").write_text("1\n")
        if card.exists():
            raise ValueError(f"Nie udało się usunąć endpointu PCIe {card.name} przed rekonfiguracją.")
    if not is_tang_scan(cable_command(tool, location, "--scan")):
        raise ValueError("Zmiana łańcucha JTAG przed zapisem.")
    print("Gowin rozpoczyna zapis i weryfikację flash Tanga.", flush=True)
    result = cable_command(tool, location, "--operation_index", "54", "--fsFile", str(image), "--spiaddr", "0x000000")
    if not re.search(r"^\s*Program and Verify Flash successfully\.\s*$", result, re.M):
        raise ValueError(f"Gowin nie potwierdził zapisu i weryfikacji flash.\n{result[-1000:]}")
    if not is_tang_scan(cable_command(tool, location, "--scan")):
        raise ValueError("Zmiana łańcucha JTAG po zapisie.")
    cable_command(tool, location, "--operation_index", "1")
    time.sleep(2)
    actual = register(cable_command(tool, location, "--operation_index", "73"), "User Code")
    status = register(cable_command(tool, location, "--operation_index", "74"), "Status Code")
    if actual != expected or not status & (1 << 13) or status & ERROR_MASK:
        raise ValueError(f"Po wczytaniu flash: UserCode 0x{actual:08X}, status 0x{status:08X}.")
    print(f"Flash Tanga zweryfikowany, po wczytaniu UserCode 0x{actual:08X}, status 0x{status:08X}.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "program"))
    parser.add_argument("image", type=Path)
    parser.add_argument("--programmer", default=os.environ.get("GROADGPU_GOWIN_PROGRAMMER"))
    parser.add_argument("--location", default=os.environ.get("GROADGPU_TANG_LOCATION"))
    try:
        run(parser.parse_args())
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"GROADGPU flash Tang: {error}")
