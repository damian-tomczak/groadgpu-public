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
raster_core_source="$(realpath -- "${RASTER_CORE_RTL:-$repo_dir/rtl/mygpu_raster_core.v}")"
work_dir="$(mktemp -d /tmp/groadgpu_command_decode.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: $work_dir"; else rm -rf "$work_dir"; fi' EXIT
cd "$work_dir"
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_high.mem" .
rtl_sources=()
for source in "$repo_dir"/rtl/*.v; do
    if [[ "$(basename "$source")" == mygpu_raster_core.v ]]; then
        rtl_sources+=("$raster_core_source")
    else
        rtl_sources+=("$source")
    fi
done
sha256sum "$raster_core_source" "$repo_dir/sim/tb_mygpu_command_decode.sv"
"$tool_dir/xvlog" "${rtl_sources[@]}"
"$tool_dir/xvlog" --sv "$repo_dir/sim/tb_mygpu_command_decode.sv"
for profile in 1 0; do
    "$tool_dir/xelab" tb_mygpu_command_decode --generic_top "FURY_PROFILE=$profile" \
        -mt 2 -s "command_decode_$profile" -a -R 2>&1 | tee "command_decode_$profile.log"
    if grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' "command_decode_$profile.log" ||
       ! grep -Fq "PASS command AXI decode profile=$profile jobs=" "command_decode_$profile.log"; then exit 1; fi
done
