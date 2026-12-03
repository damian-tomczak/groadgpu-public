#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
tool_dir="$(dirname -- "${VIVADO:-$(command -v vivado || true)}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
tmu_source="$(realpath -- "${TMU_RTL:-${repo_dir}/rtl/mygpu_fury_texture_unit.v}")"
work_dir="$(mktemp -d /tmp/groadgpu_fury_selected_tap.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: $work_dir"; else rm -rf "$work_dir"; fi' EXIT
cd "${work_dir}"
cp "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem" .
cp "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem" .
sha256sum "$tmu_source" "$repo_dir/sim/tb_mygpu_fury_selected_tap.sv"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_elastic_fifo2.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_color_lerp_pipeline.v" \
    "${repo_dir}/rtl/mygpu_texture_l1_store.v" \
    "${repo_dir}/rtl/mygpu_palette_ram.v" \
    "${repo_dir}/rtl/mygpu_fury_mip_offset_rom.v" \
    "${repo_dir}/rtl/mygpu_fury_lod_input_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fury_lod_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fury_texture_address_pipeline.v" \
    "$tmu_source"
"${tool_dir}/xvlog" --sv \
    "${repo_dir}/sim/tb_mygpu_fury_texture_overlap.sv" \
    "${repo_dir}/sim/tb_mygpu_fury_selected_tap.sv"
"${tool_dir}/xelab" tb_mygpu_fury_selected_tap -mt 2 \
    -s fury_selected_tap_sim -a -R 2>&1 | tee simulation.log
if grep -Eq '(^FAIL|Fatal:|^ERROR:|^Error:)' simulation.log ||
   ! grep -Fq 'PASS Fury texture lookup/filter overlap' simulation.log ||
   ! grep -Fq 'PASS Fury selected-tap lookup' simulation.log; then
    echo 'Fury selected-tap simulation failed' >&2
    exit 1
fi
