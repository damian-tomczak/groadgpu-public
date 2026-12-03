#!/usr/bin/env bash
# GROAD_INSTALL_CAPABILITIES=install-only-v1
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

install_only=0
if [[ "${1:-}" == "--install-only" ]]; then
    install_only=1
    shift
    if [[ "$#" -ne 0 ]]; then
        echo "--install-only does not accept XDMA module options." >&2
        exit 2
    fi
fi

# A release string alone cannot distinguish Ubuntu GA and HWE kernel ABIs.
bash ./build_driver.sh --check

running_kernel="$(uname -r)"
payload_vermagic="$(modinfo -F vermagic modules/groadgpu_ku5p.ko 2>/dev/null || true)"
payload_kernel="${payload_vermagic%% *}"
updates_dir="/lib/modules/${running_kernel}/updates"
module_dir="${updates_dir}/groadgpu"
module_path="${module_dir}/groadgpu_ku5p.ko"
live_reload="${GROAD_LIVE_RELOAD:-0}"

if [[ "${EUID}" -ne 0 ]]; then
    echo "Run as root: sudo ./install.sh [--install-only | groadgpu_ku5p module options]" >&2
    exit 1
fi

if [[ -z "${payload_kernel}" ]]; then
    echo "Cannot read vermagic from modules/groadgpu_ku5p.ko." >&2
    exit 1
fi

if [[ "${running_kernel}" != "${payload_kernel}" ]]; then
    echo "This groadgpu_ku5p.ko was built for kernel ${payload_kernel}, but this machine runs ${running_kernel}." >&2
    echo "Run ./rebuild_on_target.sh on this machine before installing." >&2
    exit 1
fi

# Previous GROADGPU payloads installed this uncompressed module directly in updates/.
legacy_path="${updates_dir}/xdma.ko"
backup_dir="/var/backups/groadgpu/${running_kernel}"
refresh_pending="${backup_dir}/.refresh-initramfs"
if [[ -e "${legacy_path}" || -L "${legacy_path}" ]]; then
    if [[ -L "${legacy_path}" || ! -f "${legacy_path}" ||
          "$(modinfo -F name "${legacy_path}" 2>/dev/null)" != "xdma" ]] ||
       ! LC_ALL=C grep -aFq 'GROADGPU render-only DRM driver' "${legacy_path}"; then
        echo "Cannot migrate ${legacy_path}: the file could not be identified as the old GROADGPU module." >&2
        exit 1
    fi
fi

install -d -m 755 "${module_dir}"
module_changed=0
if ! cmp -s modules/groadgpu_ku5p.ko "${module_path}"; then
    install -m 644 modules/groadgpu_ku5p.ko "${module_path}"
    module_changed=1
fi
if [[ -f "${legacy_path}" ]]; then
    install -d -m 755 "${backup_dir}"
    touch "${refresh_pending}"
    mv --backup=numbered -- "${legacy_path}" "${backup_dir}/"
fi
depmod -a "${running_kernel}"

resolved_module="$(modinfo -k "${running_kernel}" -n groadgpu_ku5p 2>/dev/null || true)"
if [[ -z "${resolved_module}" || "$(readlink -f "${resolved_module}")" != "$(readlink -f "${module_path}")" ]]; then
    echo "ERROR: modprobe does not resolve groadgpu_ku5p to ${module_path}." >&2
    echo "Resolved path: ${resolved_module:-<none>}" >&2
    echo "Remove the stale duplicate groadgpu_ku5p module or adjust depmod search order." >&2
    exit 1
fi

# Retry an interrupted refresh even when a previous run already moved xdma.ko.
if [[ -f "${refresh_pending}" ]]; then
    if [[ -f "/boot/initrd.img-${running_kernel}" ]]; then
        update-initramfs -u -k "${running_kernel}"
    fi
    rm -- "${refresh_pending}"
fi

# Older development payloads can contain only the KMD or only the UMD.
for library in libgroadumd.so.1 libgroadgl1.so.1; do
    [[ -f "lib/$library" ]] || continue
    install -d /usr/local/lib
    if ! cmp -s "lib/$library" "/usr/local/lib/$library"; then
        tmp=$(mktemp /usr/local/lib/.groadgpu.XXXXXXXX)
        trap 'rm -f -- "$tmp"' EXIT
        install -o root -g root -m 0644 "lib/$library" "$tmp"
        mv -fT "$tmp" "/usr/local/lib/$library"
        trap - EXIT
    fi
done
if [[ -f lib/libgroadumd.so.1 ]]; then ldconfig; fi

if [[ "${install_only}" -eq 1 ]]; then
    echo "Installed XDMA + GROAD DRM persistently (install-only): ${module_path}"
    echo "Live XDMA module and FPGA device were not touched."
    echo "GROAD_INSTALL_ONLY_OK"
    exit 0
fi

if [[ -d /sys/module/xdma ]]; then
    echo "Installed ${module_path}. REBOOT REQUIRED: the legacy xdma module is active."
    exit 0
fi

payload_srcversion="$(modinfo -F srcversion modules/groadgpu_ku5p.ko 2>/dev/null || true)"
loaded_srcversion="$(cat /sys/module/groadgpu_ku5p/srcversion 2>/dev/null || true)"
ku5p_loaded=0
if [[ -d /sys/module/groadgpu_ku5p ]]; then
    ku5p_loaded=1
fi

shopt -s nullglob
existing_groad_nodes=()
for node in /dev/dri/renderD*; do
    base="$(basename "${node}")"
    driver_path="$(readlink -f "/sys/class/drm/${base}/device/driver" 2>/dev/null || true)"
    pci_driver="$(basename "${driver_path}" 2>/dev/null || true)"
    vendor="$(cat "/sys/class/drm/${base}/device/vendor" 2>/dev/null || true)"
    if [[ "${pci_driver}" == "groadgpu_ku5p" && "${vendor}" == "0x10ee" ]]; then
        existing_groad_nodes+=("${node}")
    fi
done

if [[ "${ku5p_loaded}" -eq 1 && "${live_reload}" != "1" ]]; then
    if [[ -n "${payload_srcversion}" &&
          "${payload_srcversion}" == "${loaded_srcversion}" &&
          "${#existing_groad_nodes[@]}" -gt 0 ]]; then
        echo "Active KU5P render node uses driver source version ${loaded_srcversion}, matching the installation."
        if [[ "${module_changed}" -ne 0 ]]; then
            echo "The rebuilt module file is installed for the next boot; the current session keeps its loaded binary."
        fi
    else
        echo "Installed XDMA + GROAD DRM persistently: ${module_path}"
        echo
        echo "REBOOT REQUIRED: groadgpu_ku5p is already active."
        echo "It was not unloaded because live DRM hotplug can terminate the graphical session."
        echo "Reboot once, then run: make check"
        echo "For text-console diagnostics only, a live replacement can be forced with:"
        echo "  make install-driver LIVE_RELOAD=1"
        exit 0
    fi
elif [[ "${ku5p_loaded}" -eq 1 ]]; then
    echo "WARNING: forcing a live XDMA/DRM replacement; the graphical session may restart." >&2
    rmmod groadgpu_ku5p
    ku5p_loaded=0
fi

if [[ "${ku5p_loaded}" -eq 0 ]]; then
    modprobe drm_dma_helper
    modprobe groadgpu_ku5p "$@"
    echo "Loaded persistent groadgpu_ku5p module."
fi

if [[ -r /sys/module/groadgpu_ku5p/parameters/dma_address_bits ]]; then
    echo "XDMA host DMA address width: $(cat /sys/module/groadgpu_ku5p/parameters/dma_address_bits) bits"
fi

xdma_nodes=(/dev/xdma*)
groad_nodes=()
for node in /dev/dri/renderD*; do
    base="$(basename "${node}")"
    driver_path="$(readlink -f "/sys/class/drm/${base}/device/driver" 2>/dev/null || true)"
    pci_driver="$(basename "${driver_path}" 2>/dev/null || true)"
    vendor="$(cat "/sys/class/drm/${base}/device/vendor" 2>/dev/null || true)"
    if [[ "${pci_driver}" == "groadgpu_ku5p" && "${vendor}" == "0x10ee" ]]; then
        groad_nodes+=("${node}")
    fi
done

if [[ "${#xdma_nodes[@]}" -eq 0 || "${#groad_nodes[@]}" -eq 0 ]]; then
    echo >&2
    echo "ERROR: groadgpu_ku5p module loaded, but the Xilinx PCI probe did not complete." >&2
    echo "Expected both /dev/xdma* and a GROAD render node owned by PCI driver groadgpu_ku5p." >&2
    echo "An existing Intel i915 render node is not a GROAD device." >&2
    echo >&2
    echo "Relevant kernel messages:" >&2
    dmesg | grep -Ei 'xdma|groad|drm' | tail -n 120 >&2 || true
    exit 1
fi

echo "XDMA device nodes:"
ls -l "${xdma_nodes[@]}"
echo "GROAD DRM render node:"
ls -l "${groad_nodes[@]}"
target_user="${SUDO_USER:-}"
if [[ -n "${target_user}" ]] && ! id -nG "${target_user}" | tr ' ' '\n' | grep -qx render; then
    echo
    echo "User ${target_user} is not in the render group. FPGA applications must not run through sudo."
    echo "Run: sudo usermod -aG render ${target_user}"
    echo "Then log out and log in again."
fi
