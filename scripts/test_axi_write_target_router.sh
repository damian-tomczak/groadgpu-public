#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname "${vivado}")"
work_dir="$(mktemp -d /tmp/groadgpu5_axi_target_router_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_axi_write_target_router.v" \
    "${repo_dir}/sim/tb_mygpu_axi_write_target_router.v"
"${tool_dir}/xelab" tb_mygpu_axi_write_target_router \
    -s axi_write_target_router_sim -a -R 2>&1 | \
    tee "${work_dir}/simulation.log"

if grep -q '^FAIL' "${work_dir}/simulation.log" ||
   ! grep -Fq 'PASS AXI target router preserves DDR/host read and write routing' \
       "${work_dir}/simulation.log"; then
    echo "AXI write target router simulation failed" >&2
    exit 1
fi
