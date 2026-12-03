#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
trace="${QUAKE_PAIR_TRACE:?Set QUAKE_PAIR_TRACE to the preserved Quake .gtrace (body hash bb8f219e6c5cb8a4)}"
geometry="${QUAKE_PAIR_GGEO:?Set QUAKE_PAIR_GGEO to its FPGA .ggeo (payload hash b8c452a450b5912d)}"
missing=0
for file in "$trace" "$geometry"; do
    if [[ ! -f "$file" || ! -r "$file" ]]; then
        echo "Missing or unreadable capture: $file" >&2
        missing=1
    fi
done
if (( missing )); then
    echo "Set QUAKE_PAIR_TRACE and QUAKE_PAIR_GGEO to the preserved capture pair (bb8f219e6c5cb8a4 / b8c452a450b5912d)." >&2
    exit 1
fi
trace="$(realpath -- "$trace")"
geometry="$(realpath -- "$geometry")"
if [[ "${GROAD_BUILD_LIMITED:-0}" != 1 ]]; then
    exec bash "$repo_dir/scripts/limit_build_resources.sh" bash "${BASH_SOURCE[0]}" "$@"
fi
bash "$repo_dir/scripts/limit_build_resources.sh" --check-only
if ! vivado="$(command -v -- "${VIVADO:-vivado}")"; then
    echo "Set VIVADO to the Vivado executable or add Vivado to PATH." >&2
    exit 1
fi
tool_dir="$(dirname "$(realpath -- "$vivado")")"
compatibility="$tool_dir/../lib/lnx64.o/Ubuntu/24"
if [[ -d "$compatibility" ]]; then
    export LD_LIBRARY_PATH="$compatibility${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
work_dir="$(mktemp -d /tmp/groadgpu5_quake_pair.XXXXXX)"
trap 'if [[ "${KEEP_TEST_OUTPUT:-0}" == 1 ]]; then echo "Test output: ${work_dir}"; else rm -rf "${work_dir}"; fi' EXIT
make -C "$repo_dir/host/linux" build/libmygpubackend.a build/groad_trace.o
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -I"$repo_dir/host/linux" \
    "$repo_dir/sim/gen_quake_pair_fixture.c" "$repo_dir/host/linux/build/groad_trace.o" \
    "$repo_dir/host/linux/build/libmygpubackend.a" -lm -o "$work_dir/gen_fixture"
cd "$work_dir"
./gen_fixture "$trace" "$geometry"
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_low.mem" .
ln -s "$repo_dir/rtl/mygpu_fury_mip_offset_high.mem" .
"$tool_dir/xvlog" "$repo_dir"/rtl/*.v
"$tool_dir/xvlog" --sv -i "$repo_dir/sim" "$repo_dir/sim/tb_mygpu_tile_writeback.sv"
"$tool_dir/xelab" tb_mygpu_quake_pair --generic_top "PROBE=${QUAKE_PAIR_PROBE:-1}" \
    -mt 2 -s quake_pair_sim -a -R 2>&1 | tee pair.log
if grep -Eq '^FAIL|^Fatal:|^Error:' pair.log ||
   ! grep -Fq 'PASS Quake pair RTL storage and coverage:' pair.log; then exit 1; fi
python3 -B "$repo_dir/sim/check_quake_pair.py" pair_reference.json pair.log
if [[ "${QUAKE_PAIR_BACKEND:-0}" == 1 ]]; then
    "$tool_dir/xvlog" --sv "$repo_dir/sim/tb_mygpu_quake_backend.sv"
    probe_modes=("${QUAKE_BACKEND_PROBE:-0}")
    if [[ "${QUAKE_BACKEND_PROBE_COMPARE:-0}" == 1 ]]; then probe_modes=(0 1); fi
    for probe in "${probe_modes[@]}"; do
        "$tool_dir/xelab" tb_mygpu_quake_backend \
            --generic_top "TRIANGLES=${QUAKE_BACKEND_TRIANGLES:-113}" \
            --generic_top "FRAME_ROWS=${QUAKE_BACKEND_ROWS:-368}" \
            --generic_top "INTERLEAVE_READS=${QUAKE_BACKEND_INTERLEAVE:-0}" \
            --generic_top "WRITE_PROBE=$probe" \
            --generic_top "CHECK_PASSIVE=${QUAKE_BACKEND_PROBE_COMPARE:-0}" \
            -mt 2 -s quake_backend_sim -a -R 2>&1 | tee backend.log
        if grep -Eq '^FAIL|^Fatal:|^Error:' backend.log ||
           ! grep -Fq 'PASS Quake captured backend replay completed' backend.log; then exit 1; fi
        if (( ${QUAKE_BACKEND_ROWS:-368} >= 192 )); then
            python3 -B "$repo_dir/sim/check_quake_backend.py" pair.log backend.log
        else
            echo "Cropped replay: compare backend_framebuffer.mem; the row-178 pair check is outside this crop."
        fi
        if [[ "${QUAKE_BACKEND_PROBE_COMPARE:-0}" == 1 ]]; then
            cp backend_framebuffer.mem "backend_framebuffer_probe${probe}.mem"
            cp backend_bus.log "backend_bus_probe${probe}.log"
            cp backend.log "backend_probe${probe}.log"
        fi
    done
    if [[ "${QUAKE_BACKEND_PROBE_COMPARE:-0}" == 1 ]]; then
        cmp backend_framebuffer_probe0.mem backend_framebuffer_probe1.mem
        cmp backend_bus_probe0.log backend_bus_probe1.log
        echo 'PASS passive probe: identical framebuffer, AXI transactions/cycles and tile lane scheduling'
    fi
fi
