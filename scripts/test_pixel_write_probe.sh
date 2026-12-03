#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tool_dir="$(dirname "${VIVADO:-$(command -v vivado || true)}")"
work_dir="$(mktemp -d /tmp/groadgpu5_pixel_probe.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "$work_dir"
"$tool_dir/xvlog" "$repo_dir/rtl/mygpu_pixel_write_probe.v" \
    "$repo_dir/rtl/mygpu_tile_store_bram.v" "$repo_dir/rtl/mygpu_framebuffer_writer.v" \
    "$repo_dir/rtl/mygpu_dsp_mul_pipeline.v" "$repo_dir/rtl/mygpu_fixed_round_pipeline.v"
"$tool_dir/xvlog" --sv "$repo_dir/sim/tb_mygpu_pixel_write_probe.sv"
"$tool_dir/xelab" tb_mygpu_pixel_write_probe -s pixel_probe_sim -a -R 2>&1 | tee probe.log
if grep -Eq '^FAIL|^Fatal:|^Error:' probe.log ||
   ! grep -Fq 'PASS PXP1 actual BRAM/writer' probe.log; then exit 1; fi
make -C "$repo_dir/host/linux" test-pixel-probe
