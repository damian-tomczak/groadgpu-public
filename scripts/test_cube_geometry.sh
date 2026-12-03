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
work_dir="$(mktemp -d /tmp/groadgpu5_cube_geometry_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT
frame0_angle="${CUBE_FRAME0_ANGLE:-0.0}"
frame1_angle="${CUBE_FRAME1_ANGLE:-4.21875}"

make -C "${repo_dir}/host/linux" build/libmygpubackend.a

cc -O2 -Wall -Wextra -Werror -std=c11 \
    -I"${repo_dir}/host/linux" \
    -o "${work_dir}/gen_cube_geometry_fixture" \
    "${repo_dir}/sim/gen_cube_geometry_fixture.c" \
    "${repo_dir}/host/linux/build/libmygpubackend.a" -lm

cd "${work_dir}"
ln -s "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem" .
./gen_cube_geometry_fixture cube_frame0_memory.mem \
    cube_frame0_expected.mem cube_frame0_reference.ggeo "${frame0_angle}"
./gen_cube_geometry_fixture cube_frame1_memory.mem \
    cube_frame1_expected.mem cube_frame1_reference.ggeo "${frame1_angle}"
./gen_cube_geometry_fixture --sequence cube_sequence_memory.mem 64

"${tool_dir}/xvlog" "${repo_dir}"/rtl/*.v \
    "${repo_dir}/sim/tb_mygpu_cube_geometry.v" \
    "${repo_dir}/sim/tb_mygpu_cube_pipeline.v"
"${tool_dir}/xelab" tb_mygpu_cube_geometry \
    -mt 2 -s cube_geometry_sim -a -R 2>&1 | tee cube_geometry.log

if grep -q '^FAIL' cube_geometry.log ||
   ! grep -Fq \
       'PASS exact UMD cube geometry survives AXI/stream backpressure and consecutive launches' \
       cube_geometry.log; then
    echo "Exact cube geometry regression failed" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_cube_pipeline \
    -mt 2 -s cube_pipeline_sim -a -R 2>&1 | tee cube_pipeline.log

if grep -q '^FAIL' cube_pipeline.log ||
   ! grep -Fq \
       'PASS exact UMD cube reaches Fury tile renderer for 64 consecutive frames with persistent DDR scratch and alternating framebuffers' \
       cube_pipeline.log; then
    echo "Exact cube pipeline regression failed" >&2
    exit 1
fi
