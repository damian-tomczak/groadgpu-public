#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname -- "${vivado}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
work_dir="$(mktemp -d /tmp/groadgpu_fury_bilinear_stream.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT
cd "${work_dir}"
cp "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem" .
cp "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem" .

run_sim() {
    local top="$1"
    local snapshot="$2"
    local marker="$3"
    shift 3
    "${tool_dir}/xelab" "${top}" "$@" -mt 2 -L unisims_ver \
        -s "${snapshot}" -a -R 2>&1 | tee "${snapshot}.log"
    if grep -Eq '(^FAIL|Fatal:|^ERROR:|^Error:)' "${snapshot}.log" ||
       ! grep -Fq "${marker}" "${snapshot}.log"; then
        echo "Fury bilinear stream simulation ${snapshot} failed" >&2
        return 1
    fi
}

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
    "${TMU_RTL:-${repo_dir}/rtl/mygpu_fury_texture_unit.v}"
"${tool_dir}/xvlog" --sv \
    "${repo_dir}/sim/tb_mygpu_fury_bilinear_stream.sv" \
    "${repo_dir}/sim/tb_mygpu_fury_stream_ownership.sv"

run_sim tb_mygpu_fury_bilinear_stream fury_bilinear_stream_sim \
    'PASS Fury bilinear stream accepted='
run_sim tb_mygpu_fury_stream_ownership fury_stream_ownership_sim \
    'PASS Fury stream ownership accepted='

# Primitive simulation exercises the DSP48E2 AREG/MREG/PREG datapath and its
# metadata alignment. It supplies functional evidence, not synthesis or STA.
"${tool_dir}/xvlog" -d SYNTHESIS \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${tool_dir}/../data/verilog/src/glbl.v"
run_sim tb_mygpu_fury_bilinear_stream fury_bilinear_stream_primitive_sim \
    'PASS Fury bilinear stream accepted=' glbl
