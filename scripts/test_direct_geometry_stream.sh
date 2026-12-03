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
work_dir="$(mktemp -d /tmp/groadgpu5_direct_geometry_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

cd "${work_dir}"
"${tool_dir}/xvlog" "${repo_dir}"/rtl/*.v \
    "${repo_dir}/sim/tb_mygpu_direct_geometry_stream.v"
"${tool_dir}/xelab" tb_mygpu_direct_geometry_stream \
    -mt 2 -s direct_geometry_stream_sim -a -R 2>&1 | tee direct_geometry_stream.log

if grep -Eq '^FAIL|^Fatal:|^Error:' direct_geometry_stream.log ||
   ! grep -Fq 'PASS registered pending RAM preserves all 30 ordered appends' direct_geometry_stream.log ||
   ! grep -Fq 'PASS geometry event boundary handles continuous VALID' direct_geometry_stream.log ||
   ! grep -Fq 'PASS direct geometry stream performs one-pass setup' \
       direct_geometry_stream.log ||
   ! grep -Fq 'PASS direct geometry trace stores accepted stream vertices and indexed primitives in DDR' \
       direct_geometry_stream.log ||
   ! grep -Fq 'PASS Fury geometry-only profile rejects pretransformed input' \
       direct_geometry_stream.log; then
    echo "Direct geometry stream simulation did not report its PASS marker" >&2
    exit 1
fi

# Same accepted tokens with optional projection residuals: verify transport
# through the real renderer and lossless debug capture, without a second model.
"${tool_dir}/xelab" tb_mygpu_direct_geometry_stream -generic_top TEST_FRACTIONS=1 \
    -mt 2 -s direct_geometry_fraction_sim -a -R 2>&1 | tee direct_geometry_fraction.log
if grep -Eq '^FAIL|^Fatal:|^Error:' direct_geometry_fraction.log ||
   ! grep -Fq 'PASS direct geometry trace stores accepted stream vertices and indexed primitives in DDR' direct_geometry_fraction.log; then
    exit 1
fi
