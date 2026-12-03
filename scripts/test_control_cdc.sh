#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vivado="${VIVADO:-$(command -v vivado || true)}"
tool_dir="$(dirname "${vivado}")"
work_dir="$(mktemp -d /tmp/mygpu_control_cdc.XXXXXX)"
if [[ "${KEEP_TEST_ARTIFACTS:-0}" == "1" ]]; then
    echo "Control CDC test artifacts: ${work_dir}"
else
    trap 'rm -rf "${work_dir}"' EXIT
fi

cd "${work_dir}"
"${tool_dir}/xvlog" --sv \
    "${repo_dir}/rtl/mygpu_control_addr_decode.v" \
    "${repo_dir}/rtl/mygpu_axi_control_slave.v" \
    "${repo_dir}/rtl/mygpu_async_fifo.v" \
    "${repo_dir}/rtl/mygpu_axi_control_cdc.v" \
    "${repo_dir}/sim/tb_mygpu_axi_control_cdc.v"
for profile in stable fury; do
    top="tb_mygpu_axi_control_cdc_${profile}"
    snapshot="control_cdc_${profile}_sim"
    log_file="${work_dir}/${profile}.log"
    # On current Linux kernels XSim 2020.1 can fail with an empty "unknown
    # error" while reopening a separately elaborated snapshot. Running the
    # same kernel directly through xelab is reliable and still propagates
    # simulation failures through pipefail.
    "${tool_dir}/xelab" "${top}" -s "${snapshot}" -a -R 2>&1 | \
        tee "${log_file}"

    if ! grep -Fq \
        'PASS: AXI control CDC preserves identity, bursts, ordering and backpressure' \
        "${log_file}"; then
        echo "AXI control CDC ${profile} simulation failed" >&2
        exit 1
    fi
done
