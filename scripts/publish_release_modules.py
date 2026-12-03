"""Check both freshly built kernel modules before publishing the binary pair on Linux."""
import ctypes
import fcntl
import filecmp
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile


def tool_output(*args):
    return subprocess.check_output(args, text=True).strip()


def verify_module(path, name, release, versions):
    with path.open("rb") as module:
        header = module.read(20)
    # ELF64, little-endian, relocatable object for EM_X86_64.
    if (len(header) != 20 or header[:7] != b"\x7fELF\x02\x01\x01"
            or struct.unpack_from("<HH", header, 16) != (1, 62)):
        raise ValueError(f"{path} is not an x86-64 kernel module")
    if tool_output("modinfo", "-F", "name", path) != name:
        raise ValueError(f"Wrong internal module name in {path}, expected {name}")
    magic = tool_output("modinfo", "-F", "vermagic", path).split()
    if not magic or magic[0] != release or "modversions" not in magic:
        raise ValueError(f"{name}: unexpected vermagic for {release}: {' '.join(magic)}")

    imports = {}
    for line in tool_output("modprobe", "--dump-modversions", path).splitlines():
        crc, symbol = line.split()
        if symbol in imports:
            raise ValueError(f"{name}: duplicate imported symbol {symbol}")
        imports[symbol] = int(crc, 16)
        if versions.get(symbol) != imports[symbol]:
            raise ValueError(f"{name}: symbol CRC mismatch for {symbol}")
    if "module_layout" not in imports:
        raise ValueError(f"{name}: module_layout CRC is missing")
    print(f"{name}: {len(imports)} imported symbol CRCs verified for {release}")


def publish_pair(release, symvers, output, modules):
    names = ("groadgpu_ku5p", "groadgpu_tang")
    versions = {}
    for line in symvers.read_text().splitlines():
        crc, symbol, *_ = line.split()
        value = int(crc, 16)
        if versions.setdefault(symbol, value) != value:
            raise ValueError(f"Inconsistent target CRC for {symbol}")
    for module, name in zip(modules, names, strict=True):
        verify_module(module, name, release, versions)

    output.mkdir(parents=True, exist_ok=True)
    # Use the release packager's advisory lock; switch both files in a single rename.
    directory_fd = os.open(output, os.O_DIRECTORY)
    try:
        fcntl.flock(directory_fd, fcntl.LOCK_EX)
        parent = output / "mygpu" / "modules"
        target = parent / release
        if parent.resolve() != parent or target.is_symlink():
            raise ValueError(f"Refusing symlink in module destination {target}")
        parent.mkdir(parents=True, exist_ok=True)
        files = {name + ".ko" for name in names}
        if target.exists() and (not target.is_dir() or any(
                p.name not in files or p.is_symlink() or not p.is_file() for p in target.iterdir())):
            raise ValueError(f"Unexpected contents in {target}; preserving existing files")
        unchanged = set()
        for module, name in zip(modules, names, strict=True):
            current = target / (name + ".ko")
            if (current.is_file() and current.stat().st_mode & 0o7777 == 0o644
                    and filecmp.cmp(module, current, shallow=False)):
                unchanged.add(name)
        if len(unchanged) == len(names):
            print(f"KU5P and Tang modules are up to date in {target}")
            return
        with tempfile.TemporaryDirectory(dir=parent, prefix=".release-modules-") as tmp:
            stage = Path(tmp)
            for module, name in zip(modules, names, strict=True):
                dest = stage / (name + ".ko")
                if name in unchanged:
                    os.link(target / dest.name, dest)
                else:
                    shutil.copyfile(module, dest)
                    dest.chmod(0o644)
            stage.chmod(0o755)
            if target.exists():
                # Linux renameat2(RENAME_EXCHANGE) swaps two existing, nonempty directories.
                libc = ctypes.CDLL(None, use_errno=True)
                if libc.renameat2(-100, os.fsencode(stage), -100, os.fsencode(target), 2) != 0:
                    err = ctypes.get_errno()
                    raise OSError(err, os.strerror(err), str(target))
            else:
                stage.rename(target)
    finally:
        os.close(directory_fd)
    print(f"Published KU5P and Tang modules in {target}")


if __name__ == "__main__":
    try:
        release, symvers, output, ku5p, tang = sys.argv[1:]
        publish_pair(release, Path(symvers), Path(output), (Path(ku5p), Path(tang)))
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"GROADGPU module build: {exc}")
