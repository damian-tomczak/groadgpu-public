#!/usr/bin/env bash
# Cross-build the KU5P and Tang release modules for an explicitly selected x86-64 kernel.
set -euo pipefail
die() { echo "GROADGPU module build: $*" >&2; exit 1; }

if (( $# < 3 || $# > 4 )); then
    die "Usage: $0 KERNEL_RELEASE KERNEL_BUILD_DIR OUTPUT_DIR [SOURCE_ROOT]"
fi
release=$1
[[ $release =~ ^[[:alnum:]][[:alnum:].+_-]*$ ]] || die "Invalid kernel release: $release"
script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
root=$(realpath -e -- "${4:-$script_dir/..}")
output=$(realpath -m -- "$3")
headers=$(realpath -e -- "$2") || die "Missing target kernel build tree: $2"
[[ -f "$headers/include/config/kernel.release" &&
   $(<"$headers/include/config/kernel.release") == "$release" ]] ||
    die "Expected headers for $release in $headers"
[[ -s "$headers/Module.symvers" ]] || die "Missing target kernel symbol versions in $headers"
grep -qx 'CONFIG_X86_64=y' "$headers/.config" || die "Expected the x86-64 target kernel configuration"
jobs=${JOBS:-2}
[[ $jobs =~ ^[1-9][0-9]*$ ]] || die "Invalid JOBS: $jobs"

build_args=(-C "$headers" -j"$jobs" ARCH=x86_64)
if [[ -n ${CC:-} ]]; then build_args+=("CC=$CC"); fi
if [[ -n ${GROAD_KMD_WORK_DIR:-} ]]; then
    # Kbuild tracks header dependencies and compiler flags in the .cmd files.
    # A tool or kernel ABI replaced in place must also invalidate those objects.
    read -ra compiler <<< "${CC:-gcc}"
    cc1=$("${compiler[@]}" -print-prog-name=cc1)
    tools=("$(command -v -- "${compiler[0]}")" "$(command -v -- "${LD:-ld}")" "$(command -v -- "${AS:-as}")")
    if [[ -f $cc1 ]]; then tools+=("$cc1"); fi
    key=$(sha256sum -- "$script_dir/build_release_modules.sh" "$headers/.config" "$headers/Module.symvers" "${tools[@]}" | sha256sum)
    tmp=$(realpath -m -- "$GROAD_KMD_WORK_DIR/${key%% *}")
    mkdir -p -- "$tmp"
    exec 7<"$tmp"
    flock -x 7
else
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp"' EXIT
fi
# Normalize source and SDK paths in compiler-generated diagnostics and DWARF.
build_args+=("KCFLAGS=${KCFLAGS:-} -ffile-prefix-map=$tmp=/usr/src/groadgpu -ffile-prefix-map=$headers=/usr/src/linux-headers-$release")
xdma=third_party/dma_ip_drivers/XDMA/linux-kernel
tang=upscaler/vendor/gowin_pcie_demo
ku5p_dir=$tmp/$xdma/xdma
tang_dir=$tmp/$tang/driver

# Mirror release sources into Kbuild's private tree, keeping generated .mod.c
# and objects. Updating timestamps only on content changes also handles cherry-
# picks or checkouts that preserve the old timestamps on modified sources.
stage_inputs() {
    local dest=$1 file name
    shift
    mkdir -p -- "$dest"
    local -A inputs=()
    for file in "$@"; do
        [[ $file != *.mod.c ]] || continue
        name=${file##*/}
        inputs["$name"]=1
        if ! cmp -s -- "$file" "$dest/$name"; then install -m644 -- "$file" "$dest/$name"; fi
    done
    for file in "$dest"/Makefile "$dest"/*.h "$dest"/*.c; do
        name=${file##*/}
        if [[ -f $file && $file != *.mod.c && ! ${inputs[$name]+set} ]]; then rm -- "$file"; fi
    done
}
shopt -s nullglob
stage_inputs "$ku5p_dir" "$root/$xdma/xdma/Makefile" "$root/$xdma/xdma/"*.{h,c}
stage_inputs "$tang_dir" "$root/$tang/driver/Makefile" "$root/$tang/driver/"*.{h,c}
stage_inputs "$tmp/$xdma/include" "$root/$xdma/include/"*.h
stage_inputs "$tmp/include/uapi/drm" "$root/include/uapi/drm/groad_drm.h"
stage_inputs "$tmp/$tang/include" "$root/$tang/include/"*.h

make "${build_args[@]}" "M=$ku5p_dir" modules
make "${build_args[@]}" "M=$tang_dir" GROADGPU_TANG_RELEASE=1 modules

python3 "$script_dir/publish_release_modules.py" "$release" "$headers/Module.symvers" "$output" \
    "$ku5p_dir/groadgpu_ku5p.ko" "$tang_dir/groadgpu_tang.ko"
