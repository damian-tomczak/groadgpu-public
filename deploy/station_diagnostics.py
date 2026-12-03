#!/usr/bin/env python3
"""Local GROADGPU PCIe, DRM, AXI and XDMA diagnostics."""

import argparse
import os
from pathlib import Path
import re
import shutil
import stat
import struct
import subprocess
import sys


SYS = Path("/sys")
DEV = Path("/dev")
PCI_BDF = re.compile(r"[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]", re.I)
XDMA_DRIVERS = {"groadgpu_ku5p", "xdma"}
DIAG_MAGIC = 0x47504435
DIAG_VERSIONS = {0x00020000, 0x00020001}
DDR_START = 0x80000000
DDR_END = 0x100000000

AXI_WORDS = (
    "current", "sticky", "aw_count", "w_count", "b_count", "ar_count", "r_count",
    "aw_stall", "w_stall", "b_stall", "ar_stall", "r_stall",
    "last_aw_lo", "last_aw_hi", "last_ar_lo", "last_ar_hi",
)


def attr(path):
    try:
        return path.read_text().strip()
    except (OSError, UnicodeError):
        return ""


def driver(device):
    link = device / "driver"
    return link.resolve().name if link.is_symlink() else ""


def linked_device(entry):
    link = entry / "device"
    return link.resolve() if link.exists() else None


def endpoint(bdf, base, render_node):
    pci = SYS / "bus/pci/devices"
    selectors = []
    if bdf:
        if not PCI_BDF.fullmatch(bdf):
            raise ValueError("PCI_BDF must have the form dddd:bb:ss.f")
        selected = pci / bdf.lower()
        if not selected.is_dir():
            raise ValueError(f"No PCI device at {bdf}")
        selectors.append(selected.resolve())
    if base:
        if not re.fullmatch(r"xdma[0-9]+", base.name):
            raise ValueError("DEVICE must be a device prefix such as /dev/xdma0")
        selected = linked_device(SYS / "class/xdma" / (base.name + "_control"))
        if not selected:
            raise ValueError(f"No PCI parent for {base}_control")
        selectors.append(selected)
    if render_node:
        selected = linked_device(SYS / "class/drm" / render_node.name)
        if not selected:
            raise ValueError(f"No PCI parent for {render_node}")
        selectors.append(selected)
    if selectors:
        if any(device != selectors[0] for device in selectors):
            raise ValueError("The PCI, XDMA and DRM selections refer to different devices")
        return selectors[0]

    xdma = [device.resolve() for device in pci.iterdir()
            if attr(device / "vendor") == "0x10ee" and driver(device) in XDMA_DRIVERS]
    candidates = xdma or [
        device.resolve() for device in pci.iterdir()
        if attr(device / "vendor") == "0x10ee"
        or (attr(device / "vendor"), attr(device / "device")) == ("0x22c2", "0x1100")
    ]
    if len(candidates) != 1:
        found = ", ".join(sorted(device.name for device in candidates)) or "none"
        raise ValueError(f"Expected one GROADGPU endpoint; found {found}. Set PCI_BDF to select a device.")
    return candidates[0]


def print_pci(device):
    print(f"PCIe {device.name}  driver={driver(device) or 'unbound'}")
    for field in ("vendor", "device", "class", "enable", "power_state", "current_link_speed",
                  "current_link_width", "max_link_speed", "max_link_width", "dma_mask_bits",
                  "consistent_dma_mask_bits", "numa_node"):
        value = attr(device / field)
        if value:
            print(f"  {field}: {value}")
    group = device / "iommu_group"
    if group.is_symlink():
        print(f"  iommu_group: {group.resolve().name}")
    for counter in sorted(device.glob("aer_*")):
        value = attr(counter)
        if value:
            print(f"  {counter.name}:\n    " + value.replace("\n", "\n    "))


def command(argv, timeout):
    return subprocess.run(argv, check=False, timeout=timeout).returncode


def pci_snapshot(device, timeout):
    upstream = device.parent
    topology = (device, upstream) if PCI_BDF.fullmatch(upstream.name) else (device,)
    lspci = shutil.which("lspci")
    for entry in topology:
        print_pci(entry)
        if lspci:
            command([lspci, "-Dnnvv", "-s", entry.name], timeout)


def class_entries(kind, pattern, device):
    return [entry for entry in sorted((SYS / "class" / kind).glob(pattern))
            if linked_device(entry) == device]


def inventory(device):
    for module in sorted(XDMA_DRIVERS):
        bits = attr(SYS / "module" / module / "parameters/dma_address_bits")
        if bits:
            print(f"{module} dma_address_bits: {bits}")
    for entry in class_entries("xdma", "xdma*", device):
        print(f"XDMA {DEV / entry.name} ({attr(entry / 'dev')})")
    for entry in class_entries("drm", "renderD*", device):
        print(f"DRM {DEV / 'dri' / entry.name} ({attr(entry / 'dev')})")


def verify_node(path, kind, expected_name, device):
    info = path.stat()
    entry = SYS / "class" / kind / expected_name
    device_number = f"{os.major(info.st_rdev)}:{os.minor(info.st_rdev)}"
    if (not stat.S_ISCHR(info.st_mode) or attr(entry / "dev") != device_number
            or linked_device(entry) != device):
        raise ValueError(f"{path} does not match {expected_name} on PCIe device {device.name}")


def xdma_prefix(device, base):
    if attr(device / "vendor") != "0x10ee" or driver(device) not in XDMA_DRIVERS:
        raise ValueError(f"{device.name} has no supported GROADGPU XDMA driver binding")
    if base:
        return base
    entries = class_entries("xdma", "xdma*_control", device)
    if len(entries) != 1:
        raise ValueError(f"Expected one XDMA control node on {device.name}; set DEVICE")
    return DEV / entries[0].name.removesuffix("_control")


def read_word(fd, offset):
    data = os.pread(fd, 4, offset)
    if len(data) != 4:
        raise OSError(f"Short user BAR read at 0x{offset:x}")
    return struct.unpack("=I", data)[0]


def read_bar(device, args, registers):
    base = xdma_prefix(device, args.device)
    expected = Path(f"{base}_user")
    path = args.user_bar or expected
    verify_node(path, "xdma", expected.name, device)
    with path.open("rb", buffering=0) as stream:
        fd = stream.fileno()
        if read_word(fd, 0) != DIAG_MAGIC:
            raise ValueError(f"{path} does not expose the GROADGPU diagnostic BAR")
        version = read_word(fd, 4)
        if version not in DIAG_VERSIONS:
            raise ValueError(f"Unsupported GROADGPU diagnostic ABI 0x{version:08x}")
        return {name: read_word(fd, offset) for name, offset in registers.items()}


def h2c_snapshot(device, args):
    if driver(device) not in XDMA_DRIVERS:
        return
    try:
        base = xdma_prefix(device, args.device)
        path = Path(f"{base}_control")
        verify_node(path, "xdma", path.name, device)
        with path.open("rb", buffering=0) as stream:
            fd = stream.fileno()
            identifier = read_word(fd, 0)
            if identifier >> 16 != 0x1FC0:
                raise ValueError(f"{path} does not expose a channel-0 H2C engine")
            print("XDMA channel-0 H2C")
            # STATUS at 0x40 is read-only. STATUS_RC at 0x44 clears on read.
            print_registers({
                "identifier": identifier,
                "control": read_word(fd, 0x04),
                "status": read_word(fd, 0x40),
                "completed_descriptors": read_word(fd, 0x48),
                "alignments": read_word(fd, 0x4C),
            })
    except (OSError, ValueError) as error:
        print(f"XDMA engine snapshot unavailable: {error}")


def print_registers(registers):
    for name, value in registers.items():
        print(f"  {name}: 0x{value:08x}")


def dram(address, size):
    if address is None:
        raise ValueError("Set DDR_ADDR to the start of an unused DDR4 range for the write/read test")
    if not (DDR_START <= address < address + size <= DDR_END):
        raise ValueError("DDR_ADDR and SIZE must fit in the KU5P DDR4 window [0x80000000, 0x100000000)")


def dma_test(device, args):
    base = xdma_prefix(device, args.device)
    for suffix in ("h2c_0", "c2h_0"):
        node = Path(f"{base}_{suffix}")
        verify_node(node, "xdma", node.name, device)
    print(f"XDMA write/read: {args.size} bytes at 0x{args.ddr_addr:x} using {base}")
    try:
        return command([args.dma_exec, "-d", str(base), "-a", hex(args.ddr_addr),
                        "-s", str(args.size)], args.timeout)
    except subprocess.TimeoutExpired:
        print(f"XDMA test timed out after {args.timeout} seconds", file=sys.stderr)
        return 124


def axi_snapshot(device, args):
    registers = {f"{bank}.{name}": base + 4 * index
                 for bank, base in (("xdma", 0x20), ("ddr", 0x60))
                 for index, name in enumerate(AXI_WORDS)}
    return read_bar(device, args, registers)


def delta_axi(before, after):
    return {name: (after[name] - value) & 0xFFFFFFFF for name, value in before.items()
            if name.split(".")[1].endswith(("_count", "_stall"))}


def probe_drm(device, args):
    candidates = class_entries("drm", "renderD*", device)
    if not args.render_node and len(candidates) != 1:
        raise ValueError(f"Expected one DRM render node on {device.name}; set DRM_RENDER_NODE")
    render_node = args.render_node or DEV / "dri" / candidates[0].name
    verify_node(render_node, "drm", render_node.name, device)
    return command([args.drm_exec, str(render_node)], args.timeout)


def run(args):
    if args.with_dma or args.action == "test-xdma":
        dram(args.ddr_addr, args.size)
    device = endpoint(args.pci_bdf, args.device, args.render_node)
    if args.action == "test-xdma":
        return dma_test(device, args)
    if args.action in {"check-xdma", "diagnose-xdma", "diagnose-pcie-requester", "diagnose-drm"}:
        pci_snapshot(device, args.timeout)
        inventory(device)
    if args.action in {"diagnose-xdma", "diagnose-pcie-requester"}:
        h2c_snapshot(device, args)
    if args.action == "diagnose-drm":
        result = probe_drm(device, args)
        if args.user_bar:
            registers = {"board_status": 0x08, "raster_magic": 0x10050,
                         "raster_status": 0x10060, "raster_done_seq": 0x10064,
                         "raster_version": 0x10090, "raster_draw_mode": 0x100A0}
            print_registers(read_bar(device, args, registers))
        return result
    if args.action == "diag-user-bar":
        names = ("magic", "version", "status", "raw_status", "read_count",
                 "write_count", "scratch", "cycle_count")
        registers = {name: 4 * index for index, name in enumerate(names)}
        print_registers(read_bar(device, args, registers))
    if args.action == "diag-clock-profile":
        names = ("gpu_hz", "tmu_hz", "fury_profile", "clock_magic", "raster_version")
        registers = {name: 0x10080 + 4 * index for index, name in enumerate(names)}
        values = read_bar(device, args, registers)
        if values["clock_magic"] != 0x434C4B31:
            raise ValueError("The firmware does not expose the CLK1 diagnostics")
        print_registers(values)
    if args.action == "diagnose-axi-ddr":
        before = axi_snapshot(device, args)
        print("AXI monitor snapshot")
        print_registers(before)
        if args.with_dma:
            result = dma_test(device, args)
            print("AXI handshake and stall deltas after the transfer")
            print_registers(delta_axi(before, axi_snapshot(device, args)))
            return result
    if args.with_dma and args.action in {"diagnose-xdma", "diagnose-pcie-requester"}:
        result = dma_test(device, args)
        print("PCIe status after the transfer")
        pci_snapshot(device, args.timeout)
        h2c_snapshot(device, args)
        return result
    return 0


def positive_int(value):
    number = int(value, 0)
    if number <= 0:
        raise ValueError("expected a positive integer")
    return number


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check-xdma", "diagnose-xdma", "diagnose-pcie-requester",
                                           "diagnose-drm", "diagnose-axi-ddr", "diag-user-bar",
                                           "diag-clock-profile", "test-xdma"))
    parser.add_argument("--pci-bdf")
    parser.add_argument("--device", type=Path)
    parser.add_argument("--user-bar", type=Path)
    parser.add_argument("--render-node", type=Path)
    parser.add_argument("--with-dma", action="store_true", help="run a write/read test in an unused DDR4 range")
    parser.add_argument("--ddr-addr", type=positive_int)
    parser.add_argument("--size", type=positive_int, default=4096)
    parser.add_argument("--timeout", type=positive_int, default=30)
    parser.add_argument("--dma-exec", default="xdma_linux_test")
    parser.add_argument("--drm-exec", default="groad_drm_info")
    args = parser.parse_args()
    if args.with_dma and args.action not in {"diagnose-xdma", "diagnose-pcie-requester", "diagnose-axi-ddr"}:
        parser.error("--with-dma applies to the PCIe, XDMA and AXI/DDR diagnostic commands")
    try:
        return run(args)
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"Station diagnostics: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
