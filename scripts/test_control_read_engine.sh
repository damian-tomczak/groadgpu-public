#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname "${vivado}")"
work_dir="$(mktemp -d /tmp/groadgpu5_control_read_engine_test.XXXXXX)"
trap 'rm -rf "${work_dir}"' EXIT

cd "${work_dir}"
"${tool_dir}/xvlog" \
    "${repo_dir}/rtl/mygpu_control_addr_decode.v" \
    "${repo_dir}/rtl/mygpu_control_read_engine.v" \
    "${repo_dir}/rtl/mygpu_control_read_mux.v" \
    "${repo_dir}/rtl/mygpu_control_regs.v" \
    "${repo_dir}/sim/tb_mygpu_control_read_engine.v" \
    "${repo_dir}/sim/tb_mygpu_control_read_mux_nodebug.v" \
    "${repo_dir}/sim/tb_mygpu_control_regs_fault.v"
"${tool_dir}/xelab" tb_mygpu_control_read_engine \
    -s control_read_engine_sim -a -R 2>&1 | tee control_read_engine.log

if grep -q '^FAIL' control_read_engine.log ||
   ! grep -Fq \
       'PASS control read engine serializes banked diagnostics' \
       control_read_engine.log; then
    echo "Control read engine simulation did not report its PASS marker" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_control_read_mux_nodebug \
    -s control_read_mux_nodebug_sim -a -R 2>&1 | tee control_read_mux.log

if grep -q '^FAIL' control_read_mux.log ||
   ! grep -Fq \
       'PASS minimal control path preserves operational ABI, fault syndrome and geometry trace counts' \
       control_read_mux.log; then
    echo "No-debug control read simulation did not report its PASS marker" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_control_regs_fault \
    -s control_regs_fault_sim -a -R 2>&1 | tee control_regs_fault.log

if grep -q '^FAIL' control_regs_fault.log ||
   ! grep -Fq \
       'PASS control registers retain the first fault syndrome per render' \
       control_regs_fault.log; then
    echo "Control-register fault syndrome simulation did not report its PASS marker" >&2
    exit 1
fi

"${tool_dir}/xelab" tb_mygpu_control_read_mux_probe_disabled \
    -s control_read_mux_probe_disabled_sim -a -R 2>&1 | tee probe_disabled.log
if grep -q '^FAIL' probe_disabled.log ||
   ! grep -q '^PASS' probe_disabled.log; then
    echo "Disabled probe must return zero data and zero capability" >&2
    exit 1
fi
