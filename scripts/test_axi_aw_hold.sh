#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname "${vivado}")"
work_dir="$(mktemp -d /tmp/groadgpu5_axi_aw_hold_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_axi_aw_hold.v" \
    "${repo_dir}/sim/tb_mygpu_axi_aw_hold.v"
"${tool_dir}/xelab" tb_mygpu_axi_aw_hold \
    -s axi_aw_hold_sim -a -R 2>&1 | \
    tee "${work_dir}/simulation.log"

if grep -q '^FAIL' "${work_dir}/simulation.log" ||
   ! grep -Fq \
       'PASS AXI AW hold registers address before VALID and survives backpressure' \
       "${work_dir}/simulation.log"; then
    echo "AXI AW hold simulation failed" >&2
    exit 1
fi
