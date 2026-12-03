#!/usr/bin/env bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tool_dir="$(dirname "${VIVADO:-$(command -v vivado || true)}")"
work_dir="$(mktemp -d /tmp/groadgpu5_pixel_inputs.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT
cd "$work_dir"
"$tool_dir/xvlog" "$repo_dir"/rtl/*.v "$repo_dir/sim/tb_mygpu_tile_store_bram.v"
"$tool_dir/xvlog" --sv "$repo_dir/sim/tb_mygpu_rop_input_observer.sv"
"$tool_dir/xelab" tb_mygpu_rop_input_observer -s observer_sim -a -R 2>&1 | tee observer.log
grep -Fq 'PASS PIN1 observer' observer.log
! grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' observer.log
for passive in 0 1; do
  for bank in 0 1 2 3; do
    if [[ $passive == 0 && $bank != 0 ]]; then continue; fi
    for fraction in 0 8; do
      if [[ $passive == 0 && $fraction != 0 ]]; then continue; fi
      name="lane_${passive}_${bank}_${fraction}"
    "$tool_dir/xelab" tb_mygpu_tile_raster_lane_textured_probe_prefetch \
        -generic_top "PASSIVE=$passive" -generic_top "BANK=$bank" \
        -generic_top "FRACTION=$fraction" -s "$name" -a -R 2>&1 | tee "$name.log"
    grep -Fq 'PASS textured fragment probe survives next-quad prefetch' "$name.log"
    ! grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' "$name.log"
    done
  done
done
for mode in untextured alpha-reject; do
    textured=0; reject=0
    if [[ $mode == alpha-reject ]]; then textured=1; reject=1; fi
    "$tool_dir/xelab" tb_mygpu_tile_raster_lane_textured_probe_prefetch \
        -generic_top PASSIVE=1 -generic_top FRACTION=8 \
        -generic_top "TEXTURED=$textured" -generic_top "REJECT=$reject" \
        -s "$mode" -a -R 2>&1 | tee "$mode.log"
    grep -Fq 'PASS textured fragment probe survives next-quad prefetch' "$mode.log"
    ! grep -Eq '^FAIL|^Fatal:|^Error:|^ERROR:' "$mode.log"
done
make -C "$repo_dir/host/linux" test-pixel-probe
