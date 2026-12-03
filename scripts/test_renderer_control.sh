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
work_dir="$(mktemp -d /tmp/groadgpu5_renderer_control.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: $work_dir"; else rm -rf "$work_dir"; fi' EXIT
cd "$work_dir"
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_high.mem" .
"$tool_dir/xvlog" "$repo_dir"/rtl/*.v "$repo_dir/sim/tb_mygpu_tile_metadata_store.v"
"$tool_dir/xvlog" --sv "$repo_dir/sim/tb_mygpu_renderer_control.sv" \
    "$repo_dir/sim/tb_mygpu_renderer_w_slice.sv" "$repo_dir/sim/tb_mygpu_command_length.sv"
for top in tb_mygpu_tile_metadata_store tb_mygpu_renderer_control tb_mygpu_renderer_w_slice tb_mygpu_command_length; do
    case "$top" in
        tb_mygpu_tile_metadata_store) marker='PASS tile metadata fields and FIFO page order' ;;
        tb_mygpu_renderer_control) marker='PASS renderer registered control boundaries' ;;
        tb_mygpu_command_length) marker='PASS command length at first AXI transfer' ;;
        tb_mygpu_renderer_w_slice) marker='PASS renderer W source slice' ;;
    esac
    "$tool_dir/xelab" "$top" -mt 2 -s "$top" -a -R 2>&1 | tee "$top.log"
    if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' "$top.log" ||
       ! grep -Fq "$marker" "$top.log"; then exit 1; fi
done
