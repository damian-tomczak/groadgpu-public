#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname "${vivado}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
work_dir="$(mktemp -d /tmp/groadgpu_palette_burst_cdc.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT
cd "${work_dir}"
cp "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem" .
cp "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem" .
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
    "${repo_dir}/rtl/mygpu_fury_bilinear_stream.v" \
    "${repo_dir}/rtl/mygpu_fury_texture_unit.v" \
    "${repo_dir}/rtl/mygpu_async_fifo.v" \
    "${repo_dir}/rtl/mygpu_texture_cache.v" \
    "${repo_dir}/rtl/mygpu_texture_clock_bridge.v"
"${tool_dir}/xvlog" --sv "${repo_dir}/sim/tb_mygpu_palette_burst_cdc.sv"
for clock_case in fury slow_tmu; do
    tmu_half_ps=1042
    if [[ "${clock_case}" == slow_tmu ]]; then
        tmu_half_ps=3001
    fi
    "${tool_dir}/xelab" tb_mygpu_palette_burst_cdc -mt 2 \
        --generic_top "TMU_HALF_PS=${tmu_half_ps}" \
        -s "palette_burst_cdc_${clock_case}" -a -R 2>&1 | \
        tee "${clock_case}.log"
    if grep -Eq '(^FAIL|Fatal:|^ERROR:|^Error:)' "${clock_case}.log" ||
       ! grep -Fq 'PASS palette burst CDC' "${clock_case}.log"; then
        echo "Palette burst CDC regression failed for ${clock_case}" >&2
        exit 1
    fi
done
