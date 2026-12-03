#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'EOF'
Usage: groad_trace_bisect --trace FILE --output DIR [options]

Options:
  --replay FILE              groad_trace_replay executable
  --frame-compare FILE       groad_frame_compare executable
  --geometry-compare FILE    groad_geometry_compare executable (required for scale)
  --scan                    Check every nonempty prefix in order
  --probe-count N           Probe N differing pixels before/after the candidate (scan only)
  --watch-pixel X,Y         Stop on this pixel's exact mismatch; still compare full frames
  --pixel-limit N            allowed differing pixels (default: 0)
  --channel-tolerance N      ignored per-channel delta (default: 0)
  -h, --help                 show this help
EOF
}

trace=
output=
replay=./bin/groad_trace_replay
frame_compare=./bin/groad_frame_compare
geometry_compare=./bin/groad_geometry_compare
pixel_limit=0
channel_tolerance=0
scan=0
probe_count=1
watch_pixel=

while (($#)); do
    case "$1" in
        --trace)
            trace="${2:-}"
            shift 2
            ;;
        --output)
            output="${2:-}"
            shift 2
            ;;
        --replay)
            replay="${2:-}"
            shift 2
            ;;
        --frame-compare)
            frame_compare="${2:-}"
            shift 2
            ;;
        --geometry-compare)
            geometry_compare="${2:-}"
            shift 2
            ;;
        --pixel-limit)
            pixel_limit="${2:-}"
            shift 2
            ;;
        --channel-tolerance)
            channel_tolerance="${2:-}"
            shift 2
            ;;
        --scan)
            scan=1
            shift
            ;;
        --probe-count)
            probe_count="${2:-}"
            shift 2
            ;;
        --watch-pixel)
            watch_pixel="${2:-}"
            [[ -n "${watch_pixel}" ]] || { echo "Missing watched pixel" >&2; exit 2; }
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage
            exit 2
            ;;
    esac
done

if [[ -z "${trace}" || -z "${output}" ]]; then
    usage
    exit 2
fi
if [[ ! -s "${trace}" ]]; then
    echo "Trace does not exist or is empty: ${trace}" >&2
    exit 2
fi
for executable in "${replay}" "${frame_compare}" "${geometry_compare}"; do
    if [[ ! -x "${executable}" ]]; then
        echo "Missing executable: ${executable}" >&2
        exit 2
    fi
done
if [[ ! "${pixel_limit}" =~ ^[0-9]+$ ||
      ! "${channel_tolerance}" =~ ^[0-9]+$ ||
      "${channel_tolerance}" -gt 255 ||
      ! "${probe_count}" =~ ^[0-9]+$ ||
      "${probe_count}" -lt 1 || "${probe_count}" -gt 4096 ]]; then
    echo "Invalid comparison thresholds" >&2
    exit 2
fi
if [[ -n "${watch_pixel}" ]]; then
    if [[ "${scan}" != 1 || ! "${watch_pixel}" =~ ^[0-9]{1,10},[0-9]{1,10}$ ]]; then
        echo "--watch-pixel requires --scan and unsigned decimal X,Y" >&2
        exit 2
    fi
    watch_x=$((10#${watch_pixel%,*}))
    watch_y=$((10#${watch_pixel#*,}))
    if ((watch_x > 4294967295 || watch_y > 4294967295)); then exit 2; fi
    watch_pixel="${watch_x},${watch_y}"
fi

if [[ -e "${output}" ]]; then
    echo "Refusing to overwrite existing evidence: ${output}" >&2
    exit 2
fi
mkdir -p "${output}"
trace_hash="$(sha256sum -- "${trace}")"
printf '%s\n' "${trace_hash}" > "${output}/trace.sha256"
result_written=0
current_prefix=metadata
finish_incomplete() {
    local rc=$?
    if ((result_written == 0)); then
        printf 'status=incomplete\nphase_prefix=%s\nexit_code=%s\n' \
            "${current_prefix}" "${rc}" > "${output}/result.txt"
    fi
}
trap finish_incomplete EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Diagnostic replay must not inherit capture, mip overrides or frame limits.
replay_env=(env -u GROAD_TRACE_CAPTURE -u GROAD_TRACE_FRAME -u GROAD_TRACE_AND_EXIT
    -u GROAD_TEXTURE_FORCE_MIP -u GROAD_REPLAY_RENDER_SCALE
    -u GROAD_GEOMETRY_TRACE -u GROAD_DESCRIPTOR_TRACE -u GROAD_FRAGMENT_PROBE
    -u GROAD_DUMP_AND_EXIT -u GROAD_DUMP_DIR -u GROAD_DUMP_PREFIX
    -u GROAD_DUMP_LIMIT -u GROAD_DUMP_SKIP -u GROAD_DUMP_SKIP_FRAMES
    -u GROAD_BENCHMARK_FRAMES -u GROAD_BENCHMARK_SKIP_FRAMES
    GROAD_DUMP=off GROAD_FRAME_PROBE=off GROAD_PROFILE=off
    GROAD_LOG=info GROAD_STATS_EVERY=0)
info="$("${replay_env[@]}" "${replay}" --trace "${trace}" --info-only)"
printf '%s\n' "${info}" | tee "${output}/trace-info.log"
total_draws="$(sed -n \
    's/^GROAD replay prefix: draws=[0-9][0-9]*\/\([0-9][0-9]*\).*/\1/p' \
    <<<"${info}")"
if [[ ! "${total_draws}" =~ ^[0-9]+$ || "${total_draws}" -eq 0 ]]; then
    echo "Cannot determine a nonzero draw count from trace metadata" >&2
    exit 2
fi

last_compare_rc=2
last_geometry_rc=2
full_compare_rc=2
full_geometry_rc=2
render_scale=
step=0
last_criterion_rc=2
any_frame_mismatch=0
any_geometry_mismatch=0
matching_endpoint_frame_rc=unavailable
candidate_frame_rc=unavailable
declare -A first_directory=()

run_prefix() {
    local prefix="$1"
    local label="$2"
    local pixel="${3:-}"
    local directory="${output}/${label}"
    local software_frame="${directory}/software-frame-000000.ppm"
    local fpga_frame="${directory}/fpga-frame-000000.ppm"
    local -a software_env=(
        GROAD_DUMP=first
        GROAD_DUMP_AND_EXIT=1
        GROAD_DUMP_DIR="${directory}"
        GROAD_DUMP_PREFIX=software
    )
    local -a fpga_env=(
        GROAD_DUMP=first
        GROAD_DUMP_AND_EXIT=1
        GROAD_DUMP_DIR="${directory}"
        GROAD_DUMP_PREFIX=fpga
    )
    local scale
    local -a compare_args=()

    current_prefix="${prefix}"
    mkdir -p "${directory}"
    software_env+=(GROAD_GEOMETRY_TRACE="${directory}/software.ggeo")
    fpga_env+=(GROAD_GEOMETRY_TRACE="${directory}/fpga.ggeo")
    if [[ -n "${pixel}" ]]; then
        software_env+=(GROAD_FRAGMENT_PROBE="${pixel}")
        fpga_env+=(GROAD_FRAGMENT_PROBE="${pixel}")
    fi

    echo
    echo "PREFIX probe: draws=${prefix}/${total_draws} output=${directory}"
    if ! "${replay_env[@]}" "${fpga_env[@]}" "${replay}" --backend fpga \
        --no-wait --draw-limit "${prefix}" --trace "${trace}" \
        2>&1 | tee "${directory}/fpga.log"; then
        echo "FPGA replay failed at prefix ${prefix}" >&2
        exit 2
    fi
    if ! scale="$("${geometry_compare}" --print-render-scale "${directory}/fpga.ggeo")"; then
        echo "Cannot read FPGA render scale at prefix ${prefix}" >&2
        exit 2
    fi
    if [[ -n "${render_scale}" && "${scale}" != "${render_scale}" ]]; then
        echo "Render scale changed across prefixes: ${render_scale} -> ${scale}" >&2
        exit 2
    fi
    render_scale="${scale}"
    echo "Matched prefix render scale: ${scale}"
    if ! "${replay_env[@]}" "${software_env[@]}" "${replay}" --backend software \
        --render-scale "${scale}" --no-wait --draw-limit "${prefix}" --trace "${trace}" \
        2>&1 | tee "${directory}/software.log"; then
        echo "Software replay failed at prefix ${prefix}" >&2
        exit 2
    fi
    if [[ ! -s "${software_frame}" || ! -s "${fpga_frame}" ]]; then
        echo "Replay did not produce both PPM files for prefix ${prefix}" >&2
        exit 2
    fi

    last_compare_rc=0
    if [[ -n "${watch_pixel}" ]]; then
        compare_args=(--watch-pixel "${watch_pixel}" --watch-output "${directory}/watched-pixel.tsv")
    fi
    "${frame_compare}" \
        --pixel-limit "${pixel_limit}" \
        --channel-tolerance "${channel_tolerance}" \
        "${compare_args[@]}" \
        "${software_frame}" "${fpga_frame}" \
        2>&1 | tee "${directory}/frame-compare.log" || last_compare_rc=$?
    if ((last_compare_rc > 1)); then
        echo "Frame comparison failed for prefix ${prefix}" >&2
        exit 2
    fi
    last_geometry_rc=0
    "${geometry_compare}" "${directory}/software.ggeo" "${directory}/fpga.ggeo" \
        2>&1 | tee "${directory}/geometry-compare.log" || last_geometry_rc=$?
    if ((last_geometry_rc > 1)); then
        echo "Geometry evidence is invalid at prefix ${prefix}" >&2
        exit 2
    fi
    if ((last_compare_rc == 1)); then any_frame_mismatch=1; fi
    if ((last_geometry_rc == 1)); then any_geometry_mismatch=1; fi
    last_criterion_rc=${last_compare_rc}
    if [[ -n "${watch_pixel}" ]]; then
        local x y sw_rgb fpga_rgb max_delta different extra
        local -a observation
        [[ -s "${directory}/watched-pixel.tsv" ]] || {
            echo "Missing watched pixel evidence; update groad_frame_compare" >&2; exit 2;
        }
        mapfile -t observation < "${directory}/watched-pixel.tsv"
        [[ ${#observation[@]} == 2 && "${observation[0]}" == $'x\ty\tsoftware_rgb\tfpga_rgb\tmax_delta\tdifferent' ]] || exit 2
        IFS=$'\t' read -r x y sw_rgb fpga_rgb max_delta different extra <<< "${observation[1]}"
        [[ "${x},${y}" == "${watch_pixel}" && "${sw_rgb}" =~ ^[0-9a-f]{6}$ &&
           "${fpga_rgb}" =~ ^[0-9a-f]{6}$ && "${max_delta}" =~ ^[0-9]{1,3}$ &&
           "${different}" =~ ^[01]$ && -z "${extra}" ]] || exit 2
        ((max_delta <= 255 && different == (max_delta != 0))) || exit 2
        last_criterion_rc=${different}
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "${prefix}" "${x}" "${y}" "${sw_rgb}" "${fpga_rgb}" "${max_delta}" \
            "${different}" "${last_compare_rc}" "${scale}" "${label}" >> "${output}/pixel-history.tsv"
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "${prefix}" "${last_compare_rc}" \
        "${last_geometry_rc}" "${scale}" "${label}" >> "${output}/prefixes.tsv"
    if [[ ! -v first_directory[${prefix}] ]]; then
        first_directory[${prefix}]="${directory}"
    fi
}

check_repeat() {
    local prefix="$1" directory="$2" backend
    for backend in software fpga; do
        "${frame_compare}" --pixel-limit 0 --channel-tolerance 0 \
            "${first_directory[${prefix}]}/${backend}-frame-000000.ppm" \
            "${directory}/${backend}-frame-000000.ppm" \
            > "${directory}/${backend}-repeatability.log" 2>&1 || {
                echo "${backend} prefix ${prefix} changed on repeat; see ${directory}" >&2
                exit 2
            }
    done
}

write_result() {
    [[ "$(sha256sum -- "${trace}")" == "${trace_hash}" ]] || {
        echo "Trace changed during replay; evidence is invalid" >&2; exit 2;
    }
    cat > "${output}/result.txt" <<EOF
status=$1
search=$([[ "${scan}" == 1 ]] && echo sequential || echo bisection)
criterion=$([[ -n "${watch_pixel}" ]] && echo watched-pixel || echo full-frame)
watch_pixel=${watch_pixel:-none}
watch_channel_tolerance=0
total_draws=${total_draws}
last_matching_prefix=$([[ "${low:-0}" != 0 ]] && echo "${low}" || echo unavailable)
empty_prefix=unsupported-by-current-exec
first_divergent_prefix=${high:-unavailable}
candidate_draw_index=${candidate_draw:-unavailable}
pixel_limit=${pixel_limit}
channel_tolerance=${channel_tolerance}
render_scale=${render_scale}
full_frame_compare_rc=${full_compare_rc}
full_geometry_compare_rc=${full_geometry_rc}
candidate_geometry_compare_rc=${last_geometry_rc}
candidate_frame_compare_rc=${candidate_frame_rc}
matching_endpoint_frame_compare_rc=${matching_endpoint_frame_rc}
any_frame_mismatch=${any_frame_mismatch}
any_geometry_mismatch=${any_geometry_mismatch}
EOF
    result_written=1
}

echo "Trace prefix search: draws=${total_draws} sequential=${scan} pixel_limit=${pixel_limit} channel_tolerance=${channel_tolerance}"
printf 'prefix\tframe_rc\tgeometry_rc\trender_scale\tdirectory\n' > "${output}/prefixes.tsv"
if [[ -n "${watch_pixel}" ]]; then
    echo "Search watches presentation pixel ${watch_pixel} at zero tolerance; other differences remain in full-frame reports."
    printf 'prefix\tx\ty\tsoftware_rgb\tfpga_rgb\tmax_delta\tdifferent\tframe_rc\trender_scale\tdirectory\n' > "${output}/pixel-history.tsv"
fi
run_prefix "${total_draws}" "probe-full"
full_compare_rc=${last_compare_rc}
full_geometry_rc=${last_geometry_rc}
if ((scan == 0 && full_compare_rc == 0)); then
    write_result full-frame-match
    echo "Complete frame matches; intermediate prefixes were NOT checked."
    exit "${full_geometry_rc}"
fi

low=0
high=${total_draws}
# Current UMD/KMD reject zero vertices/triangles. Never invent a passing baseline.
echo "Empty prefix unavailable: current EXEC requires nonempty geometry."
if ((scan == 1)); then
    high=0
    # Later draws can hide an earlier error. Test every prefix, not midpoints.
    for ((prefix=1; prefix<=total_draws; prefix++)); do
        printf -v label 'prefix-%06d' "${prefix}"
        run_prefix "${prefix}" "${label}"
        if ((last_criterion_rc != 0)); then high=${prefix}; break; fi
        low=${prefix}
    done
    if ((high == 0)); then
        if [[ -n "${watch_pixel}" ]]; then
            write_result watched-pixel-prefixes-match
            echo "Watched pixel matches in every nonempty prefix; this is NOT a whole-frame pass."
            exit "$((any_frame_mismatch || any_geometry_mismatch))"
        fi
        write_result all-prefixes-match
        echo "Every prefix and the complete frame match within the configured limits."
        exit "${full_geometry_rc}"
    fi
else
    run_prefix 1 "prefix-000001"
    if ((last_compare_rc != 0)); then high=1; else low=1; fi
    while ((high - low > 1)); do
        mid=$(((low + high) / 2))
        step=$((step + 1))
        printf -v label 'step-%02d-prefix-%06d' "${step}" "${mid}"
        run_prefix "${mid}" "${label}"
        if ((last_compare_rc == 0)); then low=${mid}; else high=${mid}; fi
        echo "PREFIX interval: matching=${low} divergent=${high}"
    done
fi

candidate_draw=$((high - 1))
"${replay_env[@]}" "${replay}" --trace "${trace}" --draw-limit "${high}" \
    --info-only | tee "${output}/candidate-draw.log"
if ((low != 0)); then
    run_prefix "${low}" "result-last-matching-prefix-${low}"
    matching_endpoint_frame_rc=${last_compare_rc}
    if ((last_criterion_rc != 0)); then
        echo "Matching endpoint ${low} is not reproducible" >&2
        exit 2
    fi
    check_repeat "${low}" "${output}/result-last-matching-prefix-${low}"
fi
run_prefix "${high}" "result-first-divergent-prefix-${high}"
candidate_frame_rc=${last_compare_rc}
if ((last_criterion_rc == 0)); then
    echo "Divergent endpoint ${high} is not reproducible" >&2
    exit 2
fi
check_repeat "${high}" "${output}/result-first-divergent-prefix-${high}"

if ((scan == 1)); then
    if [[ -n "${watch_pixel}" ]]; then
        printf '%s\n' "${watch_pixel}" > "${output}/pixels.txt"
    else
        candidate_dir="${output}/result-first-divergent-prefix-${high}"
        selection_rc=0
        "${frame_compare}" --pixel-limit "${pixel_limit}" \
            --channel-tolerance "${channel_tolerance}" --select-count "${probe_count}" \
            --selection-threshold "${channel_tolerance}" \
            --selection-output "${output}/pixels.txt" \
            "${candidate_dir}/software-frame-000000.ppm" \
            "${candidate_dir}/fpga-frame-000000.ppm" \
            2>&1 | tee "${output}/pixel-selection.log" || selection_rc=$?
        [[ "${selection_rc}" == 1 && -s "${output}/pixels.txt" ]] || {
            echo "No usable candidate pixel selection" >&2; exit 2;
        }
    fi
    probe_number=0
    while IFS= read -r pixel; do
        [[ "${pixel}" =~ ^[0-9]+,[0-9]+$ ]] || exit 2
        probe_number=$((probe_number + 1))
        for endpoint in "${low}" "${high}"; do
            if ((endpoint == 0)); then continue; fi
            label="pixel-${probe_number}-${pixel//,/-}-prefix-${endpoint}"
            run_prefix "${endpoint}" "${label}" "${pixel}"
            directory="${output}/${label}"
            for backend in fpga software; do
                grep -Fq "GROAD fragment probe: backend=${backend} " "${directory}/${backend}.log" || {
                    echo "Missing ${backend} fragment probe" >&2; exit 2;
                }
                # Check the complete probed frame, not just the selected pixel.
                reference="${output}/result-first-divergent-prefix-${high}"
                if [[ "${endpoint}" == "${low}" ]]; then
                    reference="${output}/result-last-matching-prefix-${low}"
                fi
                "${frame_compare}" --pixel-limit 0 --channel-tolerance 0 \
                    "${reference}/${backend}-frame-000000.ppm" \
                    "${directory}/${backend}-frame-000000.ppm" \
                    > "${directory}/${backend}-probe-passivity.log" 2>&1 || {
                        echo "${backend} frame changed on probe replay; see ${directory}" >&2; exit 2;
                    }
            done
            awk '
                /^GROAD pixel inputs: / {
                    count++
                    for (i=4; i<=NF; i++) {
                        split($i, pair, "="); field[pair[1]]=pair[2]
                    }
                    if (field["available"] != "1" || field["fault"] != "0" ||
                        (field["valid"] != "0" && field["valid"] != "1") ||
                        (field["valid"] == "1" && field["associated"] != "1")) bad=1
                }
                END { exit (count != 1 || bad) }
            ' "${directory}/fpga.log" || {
                echo "PIN1 unavailable, faulted or unassociated; see ${directory}/fpga.log" >&2
                echo "Requires debug 100/120 and KMD UAPI 1.21." >&2; exit 2;
            }
        done
    done < "${output}/pixels.txt"
fi
write_result divergent

echo
echo "TRACE PREFIX RESULT:"
if [[ -n "${watch_pixel}" ]]; then
    echo "  endpoint matching refers ONLY to pixel ${watch_pixel}; see prefixes.tsv for full-frame results."
    echo "  pixel history:          ${output}/pixel-history.tsv"
fi
if ((low == 0)); then
    echo "  last matching prefix:  unavailable (no hardware clear-only baseline)"
else
    echo "  last matching prefix:  ${low} draw(s)"
fi
echo "  first divergent prefix: ${high} draw(s)"
echo "  candidate draw index:   ${candidate_draw} (zero based)"
echo "  result:                 ${output}/result.txt"
echo "  candidate evidence:     ${output}/result-first-divergent-prefix-${high}"
if ((scan == 1)); then
    echo "Every preceding nonempty prefix was checked. Full-frame and available endpoint PIN1 evidence retained."
    exit 1
fi
echo "Note: bisection only identifies a candidate. Use --scan to prove the first divergent prefix."
