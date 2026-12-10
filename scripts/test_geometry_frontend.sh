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
work_dir="$(mktemp -d /tmp/groadgpu5_geometry_frontend_test.XXXXXX)"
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
    "${repo_dir}/rtl/mygpu_vertex_transform.v" \
    "${repo_dir}/rtl/mygpu_viewport_transform.v" \
    "${repo_dir}/rtl/mygpu_homogeneous_clipper.v" \
    "${repo_dir}/rtl/mygpu_primitive_assembler.v" \
    "${repo_dir}/rtl/mygpu_geometry_frontend.v" \
    "${repo_dir}/sim/tb_mygpu_fixed_round_pipeline.v" \
    "${repo_dir}/sim/tb_mygpu_vertex_transform_stream.v" \
    "${repo_dir}/sim/tb_mygpu_geometry_frontend.v" \
    "${repo_dir}/sim/tb_mygpu_homogeneous_clipper.v"
"${tool_dir}/xelab" tb_mygpu_fixed_round_pipeline \
    -mt 2 -s fixed_round_pipeline_sim -a -R 2>&1 | \
    tee fixed_round_pipeline.log

if grep -q '^FAIL' fixed_round_pipeline.log ||
   ! grep -Fq 'PASS fixed round pipelines match 65-bit reference' \
       fixed_round_pipeline.log; then
    echo "Fixed round pipeline simulation failed" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_vertex_transform_stream \
    -mt 2 -s vertex_transform_stream_sim -a -R 2>&1 | \
    tee vertex_transform_stream.log

if grep -q '^FAIL' vertex_transform_stream.log ||
   ! grep -Fq 'PASS compact pipelined vertex transform accepts one vertex every six cycles' \
       vertex_transform_stream.log; then
    echo "Streaming vertex transform simulation failed" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_geometry_frontend \
    -mt 2 -s geometry_frontend_sim -a -R 2>&1 | \
    tee geometry_frontend.log

if grep -q '^FAIL' geometry_frontend.log ||
   ! grep -Fq 'PASS hardware vertex transform and primitive assembly' \
       geometry_frontend.log; then
    echo "Geometry frontend simulation failed" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_geometry_frontend_axi \
    -mt 2 -s geometry_frontend_axi_sim -a -R 2>&1 | \
    tee geometry_frontend_axi.log

if grep -q '^FAIL' geometry_frontend_axi.log ||
   ! grep -Fq 'PASS read-only geometry frontend emits ordered triangle tokens and registers draw validation' \
       geometry_frontend_axi.log; then
    echo "Geometry AXI frontend simulation failed" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_homogeneous_clipper \
    -mt 2 -s homogeneous_clipper_sim -a -R 2>&1 | \
    tee homogeneous_clipper.log

if grep -q '^FAIL' homogeneous_clipper.log ||
   ! grep -Fq 'PASS homogeneous six-plane clipping and varying interpolation' \
       homogeneous_clipper.log; then
    echo "Homogeneous clipper simulation failed" >&2
    exit 1
fi
