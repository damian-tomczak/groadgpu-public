#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "${repo_dir}/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "${repo_dir}/scripts/limit_build_resources.sh" --check-only
tool_dir="$(dirname "${VIVADO:-$(command -v vivado || true)}")"
compatibility="${tool_dir}/../lib/lnx64.o/Ubuntu/24"
if [[ -d "${compatibility}" ]]; then
    export LD_LIBRARY_PATH="${compatibility}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi
work_dir="$(mktemp -d /tmp/groadgpu_setup_publication.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: $work_dir"; else rm -rf "$work_dir"; fi' EXIT
cd "$work_dir"
"$tool_dir/xvlog" "$repo_dir/rtl/mygpu_fixed_round_pipeline.v" \
    "$repo_dir/rtl/mygpu_setup_cache_bank.v" \
    "$repo_dir/rtl/mygpu_setup_cache.v" "$repo_dir/sim/tb_mygpu_setup_cache.v"
"$tool_dir/xelab" tb_mygpu_setup_cache -mt 2 -s setup_cache -a -R \
    2>&1 | tee setup_cache.log
if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' setup_cache.log ||
   ! grep -Fq 'PASS shared banked two-way setup cache with coalesced misses' setup_cache.log; then exit 1; fi
for configuration in "64 128 2" "64 64 1" "64 128 4"; do
    read -r address_bits data_bits set_bits <<< "$configuration"
    snapshot="setup_publish_${address_bits}_${data_bits}_${set_bits}"
    "$tool_dir/xelab" tb_mygpu_setup_cache_publication \
        -generic_top "ADDR_WIDTH=$address_bits" \
        -generic_top "DATA_WIDTH=$data_bits" \
        -generic_top "SET_INDEX_WIDTH=$set_bits" \
        -mt 2 -s "$snapshot" -a -R 2>&1 | tee "$snapshot.log"
    if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' "$snapshot.log" ||
       ! grep -Fq "PASS setup fill publication addr=$address_bits data=$data_bits sets=$set_bits" "$snapshot.log"; then exit 1; fi
done
