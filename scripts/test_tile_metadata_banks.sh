#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
tool_dir="$(dirname -- "${VIVADO:-$(command -v vivado || true)}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
store_source="$(realpath -- "${METADATA_STORE_RTL:-${repo_dir}/rtl/mygpu_tile_metadata_store.v}")"
work_dir="$(mktemp -d /tmp/groadgpu_metadata_banks.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: $work_dir"; else rm -rf "$work_dir"; fi' EXIT
cd "${work_dir}"
sha256sum "${store_source}" "${repo_dir}/sim/tb_mygpu_tile_metadata_banks.sv"
"${tool_dir}/xvlog" "${store_source}"
registered_modes=(0 1)
bench_options=()
if ! grep -q 'REGISTER_INPUTS' "${store_source}"; then
    registered_modes=(0)
    bench_options=(-d LEGACY_METADATA_STORE)
fi
"${tool_dir}/xvlog" --sv "${bench_options[@]}" "${repo_dir}/sim/tb_mygpu_tile_metadata_banks.sv"
for registered_inputs in "${registered_modes[@]}"; do
    for configuration in "13 13" "11 12" "4 4" "4 6"; do
        read -r address_bits storage_bits <<< "${configuration}"
        snapshot="metadata_banks_${address_bits}_${storage_bits}_${registered_inputs}"
        "${tool_dir}/xelab" tb_mygpu_tile_metadata_banks \
            -generic_top "ADDR_WIDTH=${address_bits}" \
            -generic_top "STORAGE_ADDR_WIDTH=${storage_bits}" \
            -generic_top "REGISTER_INPUTS=${registered_inputs}" \
            -mt 2 -s "${snapshot}" -a -R 2>&1 | tee "${snapshot}.log"
        if grep -Eq '(^FAIL|Fatal:|^ERROR:|^Error:)' "${snapshot}.log" ||
           ! grep -Fq "PASS metadata bank interface addr=${address_bits} storage=${storage_bits} registered=${registered_inputs}" "${snapshot}.log"; then
            exit 1
        fi
    done
done
