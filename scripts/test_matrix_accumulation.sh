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
work_dir="$(mktemp -d /tmp/groadgpu_matrix_accumulation_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT
cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_dsp_mul_pipeline.v" \
    "${repo_dir}/rtl/mygpu_abs_pair_pipeline.v" \
    "${repo_dir}/rtl/mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_math_pipeline.v" \
    "${repo_dir}/rtl/mygpu_perspective_pipeline.v" \
    "${repo_dir}/rtl/mygpu_signed_divider.v" \
    "${repo_dir}/rtl/mygpu_vertex_quotient_fraction.v" \
    "${repo_dir}/rtl/mygpu_vertex_quotient_lane.v" \
    "${repo_dir}/rtl/mygpu_vertex_transform_stream.v" \
    "${repo_dir}/rtl/mygpu_vertex_transform_compact_stream.v" \
    "${repo_dir}/sim/tb_mygpu_matrix_accumulation.v" \
    "${repo_dir}/sim/tb_mygpu_matrix_arithmetic.v"
"${tool_dir}/xelab" tb_mygpu_matrix_accumulation \
    -mt 2 -s matrix_accumulation_sim -a -R 2>&1 | tee matrix_accumulation.log
if grep -q 'FAIL' matrix_accumulation.log ||
   ! grep -Fq 'PASS matrix accumulation wide reference, stalls and reset' matrix_accumulation.log; then
    echo "Matrix accumulation simulation failed" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_matrix_accumulation_legacy \
    -mt 2 -s matrix_accumulation_legacy_sim -a -R 2>&1 | tee matrix_accumulation_legacy.log
if grep -q 'FAIL' matrix_accumulation_legacy.log ||
   ! grep -Fq 'PASS matrix accumulation wide reference, stalls and reset' matrix_accumulation_legacy.log; then
    echo "Legacy matrix accumulation simulation failed" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_matrix_arithmetic \
    -mt 2 -s matrix_arithmetic_sim -a -R 2>&1 | tee matrix_arithmetic.log
if grep -q 'FAIL' matrix_arithmetic.log ||
   ! grep -Fq 'PASS 65-bit matrix arithmetic:' matrix_arithmetic.log; then
    echo "Matrix arithmetic simulation failed" >&2
    exit 1
fi
