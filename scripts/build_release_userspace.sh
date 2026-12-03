#!/usr/bin/env bash
# Compile release applications and their shared drivers inside the target userspace.
set -euo pipefail
(( $# == 1 || $# == 2 )) || { echo "Usage: $0 PAYLOAD_DIR [PREPARED_BUILD_TREE]" >&2; exit 2; }
src=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
payload=$(realpath -e -- "$1")
jobs=${JOBS:-2}
[[ $jobs =~ ^[1-9][0-9]*$ ]] || { echo "JOBS must be a positive integer" >&2; exit 2; }
if (( $# == 2 )); then
    work=$2
else
    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    mkdir -p "$work/host/linux" "$work/tyrquake"
    ln -s "$src"/{Makefile,include,third_party,tests,scripts,upscaler} "$work/"
    ln -s "$src"/host/linux/{Makefile,protocols,*.[ch]} "$work/host/linux/"
    ln -s "$src"/tyrquake/{Makefile,NQ,QW,common,include,scripts} "$work/tyrquake/"
fi

cd "$work"
apps=(groad_drm_info groad_lighting xdma_wayland_textured_cube)
for scene in triangle primitives cube texture_quad model fragment_texture_test fragment_rop_test; do
    apps+=("xdma_wayland_$scene" "xdma_wayland_${scene}_software")
done
make -C host/linux -j"$jobs" APP_LIBS=build/libgroadumd.so \
    "${apps[@]}" build/quake piglit-release
make -j"$jobs" QUAKE_BASEDIR=. quake-fpga
make -j"$jobs" QUAKE_BASEDIR=. quake-fpga-upscaler-read-stream

install -d "$payload/bin" "$payload/lib"
install -C -m644 host/linux/build/{libgroadumd.so.1,libgroadgl1.so.1} "$payload/lib/"
for app in "${apps[@]}"; do install -C -m755 "host/linux/$app" "$payload/bin/"; done
install -C -m755 host/linux/build/{quake,piglit} tyrquake/bin/groad/tyr-glquake "$payload/bin/"
install -C -m755 tyrquake/bin/groad-tang-read-stream/tyr-glquake "$payload/bin/tyr-glquake-tang-read-stream"
