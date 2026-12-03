#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tool_dir="$(dirname "${VIVADO:-$(command -v vivado || true)}")"
work_dir="$(mktemp -d /tmp/groadgpu5_texture_binding.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
cd "${work_dir}"
ln -s "${repo_dir}/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "${repo_dir}/rtl/mygpu_fury_mip_offset_high.mem" .
"${tool_dir}/xvlog" "${repo_dir}"/rtl/*.v
"${tool_dir}/xvlog" --sv -i "${repo_dir}/sim" \
    "${repo_dir}/sim/tb_mygpu_texture_binding.sv" \
    "${repo_dir}/sim/tb_mygpu_tile_writeback.sv"
for seed in 1 17 12345; do
    "${tool_dir}/xelab" tb_mygpu_texture_binding --generic_top "RANDOM_SEED=${seed}" \
        -s "texture_binding_${seed}_sim" -a -R 2>&1 | tee "binding_${seed}.log"
    if grep -Eq '^FAIL|^Fatal:|^Error:' "binding_${seed}.log" ||
       ! grep -Fq 'PASS Fury texture binding:' "binding_${seed}.log"; then exit 1; fi
done
for fault in 1 2; do
    rc=0
    "${tool_dir}/xelab" tb_mygpu_texture_binding --generic_top "INJECT_FAULT=${fault}" \
        -s "texture_binding_fault_${fault}_sim" -a -R >"fault_${fault}.log" 2>&1 || rc=$?
    if ! grep -Fq 'Fatal: binding local TMU mismatch' "fault_${fault}.log" ||
       grep -Fq 'PASS Fury texture binding:' "fault_${fault}.log"; then
        cat "fault_${fault}.log"
        echo "Negative control ${fault} failed to detect injected corruption (rc=${rc})" >&2
        exit 1
    fi
    echo "PASS negative control ${fault}: injected texture/texel substitution detected"
done
"${tool_dir}/xelab" tb_mygpu_texture_binding_raster -s binding_raster_sim -a -R 2>&1 | tee raster.log
if grep -Eq '^FAIL|^Fatal:|^Error:' raster.log ||
   ! grep -Fq 'PASS Fury texture binding raster -> BRAM -> AXI:' raster.log; then exit 1; fi
