#!/usr/bin/env bash
# Install the prebuilt KU5P and Tang drivers from this release.
set -euo pipefail
die() { echo "$*" >&2; exit 1; }
(( EUID == 0 )) || die "Usage: sudo ./install.sh"
release_id=
if (( $# )); then
    [[ $# == 2 && $1 == --release-id && $2 =~ ^[0-9a-f]{64}$ ]] || die "Usage: sudo ./install.sh"
    release_id=$2
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
kernel=$(uname -r)
src="mygpu/modules/$kernel"
dest="/lib/modules/$kernel/updates"
backup="/var/backups/groadgpu/$kernel"
libraries=(libgroadumd.so.1 libgroadgl1.so.1)
for library in "${libraries[@]}"; do
    [[ -f "mygpu/lib/$library" ]] || die "Missing shared library: mygpu/lib/$library"
done
for name in groadgpu_ku5p groadgpu_tang; do
    module="$src/$name.ko"
    [[ -f "$module" && $(modinfo -F name "$module") == "$name" &&
        $(modinfo -F vermagic "$module") == "$kernel "* ]] ||
        die "Missing or incorrect $name module for Linux $kernel."
done

# The Tang driver needs the PCI address of the card in this machine.
tang=()
for pci in /sys/bus/pci/devices/*; do
    [[ -r "$pci/vendor" && -r "$pci/device" ]] || continue
    if [[ $(<"$pci/vendor") == 0x22c2 && $(<"$pci/device") == 0x1100 ]]; then tang+=("${pci##*/}"); fi
done
(( ${#tang[@]} == 1 )) || die "Expected one Tang PCIe card (22c2:1100), found ${#tang[@]}."

# The installed modules and libraries are shared even when two users deploy
# from different release directories. Serialize both manual and scripted installs.
state=/var/lib/groadgpu
install -d -m 0755 "$state"
exec 9<"$state"
flock -x 9

# Retire only files placed by previous GROADGPU releases.
legacy=()
if [[ -e "$dest/xdma.ko" ]]; then
    LC_ALL=C grep -aFq 'GROADGPU render-only DRM driver' "$dest/xdma.ko" ||
        die "Another XDMA driver is installed at $dest/xdma.ko. Resolve the PCI driver conflict first."
    legacy+=("$dest/xdma.ko")
fi
if [[ -e "$dest/groadgpu/gowin_demo.ko" ]]; then
    [[ $(modinfo -F author "$dest/groadgpu/gowin_demo.ko") == *"GROADGPU diagnostic adaptation"* ]] ||
        die "Unrecognized driver at $dest/groadgpu/gowin_demo.ko."
    legacy+=("$dest/groadgpu/gowin_demo.ko")
fi

# A failed or interrupted installation must not leave an old success receipt.
rm -f -- "$state/installed-release"
install -d /usr/local/lib
for library in "${libraries[@]}"; do
    tmp=$(mktemp /usr/local/lib/.groadgpu.XXXXXXXX)
    trap 'rm -f -- "$tmp"' EXIT
    install -o root -g root -m 0644 "mygpu/lib/$library" "$tmp"
    mv -fT "$tmp" "/usr/local/lib/$library"
done
ldconfig
install -d "$dest/groadgpu"
install -m644 "$src/groadgpu_ku5p.ko" "$src/groadgpu_tang.ko" "$dest/groadgpu/"
if (( ${#legacy[@]} )); then
    install -d "$backup"
    touch "$backup/.refresh-initramfs"
    mv --backup=numbered -- "${legacy[@]}" "$backup/"
fi
install -d /etc/modprobe.d /etc/udev/rules.d
printf 'options groadgpu_tang target_bdf=%s probe_only=0\n' "${tang[0]}" > /etc/modprobe.d/groadgpu-tang.conf
echo 'SUBSYSTEM=="gowin", KERNEL=="gowin_pcie_demo", GROUP="render", MODE="0660", TAG+="uaccess"' > /etc/udev/rules.d/70-groadgpu-tang.rules
depmod -a "$kernel"
if [[ -f "$backup/.refresh-initramfs" ]]; then
    if [[ -f "/boot/initrd.img-$kernel" ]] && command -v update-initramfs >/dev/null; then
        update-initramfs -u -k "$kernel"
    fi
    rm -- "$backup/.refresh-initramfs"
fi
udevadm control --reload-rules
[[ -d /sys/module/xdma ]] || modprobe groadgpu_ku5p
[[ -d /sys/module/gowin_demo ]] || modprobe groadgpu_tang
if [[ -e /sys/class/gowin/gowin_pcie_demo ]]; then udevadm trigger --action=add /sys/class/gowin/gowin_pcie_demo; fi

# Only the root-owned Tang Quake executable receives raw DMA access.
game=tyr-glquake-tang-read-stream
if [[ -x "apps/$game" ]]; then
    installed="/usr/local/libexec/groadgpu/$game"
    install -D -o root -g render -m 0750 "apps/$game" "$installed"
    if [[ -n ${SUDO_UID:-} && $SUDO_UID != 0 ]]; then setfacl -m "u:$SUDO_UID:rx" "$installed"; fi
    setcap cap_sys_rawio=ep "$installed"
fi
if [[ -n $release_id ]]; then
    tmp=$(mktemp "$state/.installed-release.XXXXXXXX")
    trap 'rm -f -- "$tmp"' EXIT
    {
        printf '%s %s %s\n' "$release_id" "${SUDO_UID:-0}" "${tang[0]}"
        sha256sum -- /etc/modprobe.d/groadgpu-tang.conf /etc/udev/rules.d/70-groadgpu-tang.rules
    } > "$tmp"
    chmod 0644 "$tmp"
    mv -fT -- "$tmp" "$state/installed-release"
fi
echo "Installed KU5P and Tang drivers for Linux $kernel. Reboot to activate updated modules."
