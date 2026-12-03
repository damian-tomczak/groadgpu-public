#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
tool_dir="$(dirname "${VIVADO:-$(command -v vivado || true)}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
work_dir="$(mktemp -d /tmp/groadgpu_native_resolution.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: $work_dir"; else rm -rf "$work_dir"; fi' EXIT
cd "$work_dir"
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_high.mem" .
"$tool_dir/xvlog" "$repo_dir"/rtl/*.v
"$tool_dir/xvlog" --sv "$repo_dir/sim/tb_mygpu_native_resolution.sv" \
    "$repo_dir/sim/tb_mygpu_framebuffer_clear_capacity.sv" \
    "$repo_dir/sim/tb_mygpu_light_axil_cdc.sv"
for top in tb_mygpu_native_resolution tb_mygpu_native_triangle tb_mygpu_framebuffer_clear_capacity tb_mygpu_light_axil_cdc; do
    case "$top" in
        tb_mygpu_native_resolution) marker='PASS native metadata preserves' ;;
        tb_mygpu_light_axil_cdc) marker='PASS lighting through Fury raster core AXI/CDC' ;;
        tb_mygpu_framebuffer_clear_capacity) marker='PASS clear error response remains latched' ;;
        *) marker='PASS native triangle edges' ;;
    esac
    "$tool_dir/xelab" "$top" -mt 2 -s "$top" -a -R 2>&1 | tee "$top.log"
    if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' "$top.log" ||
       ! grep -Fq "$marker" "$top.log"; then exit 1; fi
done

# Both version families expose native present, so elaborate the standard core
# too; its texture-unit branch differs from Fury even at the same dimensions.
"$tool_dir/xelab" tb_mygpu_native_resolution -generic_top FURY_PROFILE=0 \
    -mt 2 -s native_standard -a -R 2>&1 | tee native_standard.log
if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' native_standard.log ||
   ! grep -Fq 'PASS native metadata preserves' native_standard.log; then exit 1; fi
