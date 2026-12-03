#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname "${vivado}")"
work_dir="$(mktemp -d /tmp/groadgpu5_geometry_trace_writer_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_geometry_trace_writer.v" \
    "${repo_dir}/sim/tb_mygpu_geometry_trace_writer.v"
"${tool_dir}/xelab" tb_mygpu_geometry_trace_writer \
    -s geometry_trace_writer_sim -a -R 2>&1 | tee geometry_trace_writer.log

if grep -q '^FAIL' geometry_trace_writer.log ||
   ! grep -Fq \
       'PASS geometry trace writer stores accepted post-clip tokens and propagates AXI errors' \
       geometry_trace_writer.log; then
    echo "Geometry trace writer simulation did not report its PASS marker" >&2
    exit 1
fi
