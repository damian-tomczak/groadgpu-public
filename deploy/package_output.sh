#!/usr/bin/env bash
# Assemble the installable package and optional local game data and board images.
set -euo pipefail
export LC_ALL=C

fail() { echo "GROADGPU output: $*" >&2; exit 1; }
package_dir=$(dirname -- "$(realpath -e -- "${BASH_SOURCE[0]}")")
full_release=false
if [[ ${1:-} == --release ]]; then
    (( $# == 4 )) || fail "Usage: $0 --release KERNEL PAYLOAD OUTPUT"
    full_release=true
    release=$2
    [[ $release =~ ^[[:alnum:]][[:alnum:].+_~-]*$ ]] || fail "Invalid target kernel release: $release"
    shift 2
else
    release=$(uname -r)
fi
(( $# <= 2 )) || fail "Usage: $0 [host-payload [output-directory]]"
payload=$(realpath -e -- "${1:-$HOME/mygpu}")
output=$(realpath -m -- "${2:-$payload/output}")
[[ "$payload/" != "$output/"* && "$output" != / ]] || fail "Invalid output directory: $output"
if $full_release; then
    assets=$(realpath -e -- "$package_dir/../assets")
    quake_assets="$assets/quake"
    installer="$package_dir/install-groadgpu-drivers.sh"
else
    assets="$payload/assets"
    quake_assets="$payload/tyrquake"
    installer="$payload/install-groadgpu-drivers.sh"
fi

check_module() {
    local file=$1 name=$2 kernel=$3 magic
    [[ -f "$file" && $(modinfo -F name "$file") == "$name" ]] || fail "Invalid $name module: $file"
    magic=$(modinfo -F vermagic "$file")
    [[ ${magic%% *} == "$kernel" ]] || fail "Kernel mismatch for $file (expected $kernel)"
}

modules=(groadgpu_ku5p groadgpu_tang)
prebuilt="$payload/modules/$release"
if [[ -e "$prebuilt" || -L "$prebuilt" ]]; then
    [[ -d "$prebuilt" && $(realpath -e -- "$prebuilt") == "$prebuilt" ]] ||
        fail "Expected a regular prebuilt module directory: $prebuilt"
    # Keep both lookups in the same directory if a publisher replaces the pair.
    exec 8<"$prebuilt"
    for module in "${modules[@]}"; do
        file="/proc/self/fd/8/$module.ko"
        [[ -f "$file" && ! -L "$file" ]] || fail "Missing regular prebuilt module: $prebuilt/$module.ko"
        check_module "$file" "$module" "$release"
    done
elif $full_release; then
    fail "Missing prebuilt modules for target kernel $release: $prebuilt"
else
    prebuilt=
fi

mkdir -p -- "$output"
exec 9<"$output"
flock -x 9

# Stage on the output filesystem; only publish after all checks, including
# recognition of the contents of an older package, have passed.
stage=$(mktemp -d -- "$output/.package-output.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
changed=()
legacy=()
declare -A exports=()

stage_file() {
    local source=$1 relative=$2 mode=$3 target="$output/$2"
    [[ -f "$source" && -r "$source" ]] || fail "Missing input: $source"
    [[ $(realpath -m -- "$target") == "$target" && ! -L "$target" &&
       ( ! -e "$target" || -f "$target" || ( $relative == apps/quake && -d "$target" ) ) ]] ||
        fail "Expected a regular package file: $target"
    exports["$relative"]=1
    if [[ -f "$target" && $(stat -c %a -- "$target") == "$mode" ]] && cmp -s -- "$source" "$target"; then
        return
    fi
    install -D -m "$mode" -- "$source" "$stage/$relative"
    changed+=("$relative")
}

elf_abi() {
    awk '/^[[:space:]]+(Class|Data|Machine):/'
}
has_dynamic_tag() {
    awk -v tag="($1)" -v value="[$2]" '$2 == tag && $NF == value { found=1 } END { exit !found }'
}
native_abi=$(readelf -h "/proc/$$/exe" | elf_abi)
[[ -n "$native_abi" ]] || fail "Could not identify the native ELF architecture"
umd=libgroadumd.so.1
adapter=libgroadgl1.so.1
for name in "$umd" "$adapter"; do
    library="$payload/lib/$name"
    [[ -f "$library" ]] || fail "Missing shared driver: $library"
    header=$(readelf -h -- "$library")
    dynamic=$(readelf -dW -- "$library")
    [[ $(elf_abi <<< "$header") == "$native_abi" && "$header" =~ Type:[[:space:]]+DYN[[:space:]] ]] &&
        has_dynamic_tag SONAME "$name" <<< "$dynamic" || fail "Expected native library with SONAME $name: $library"
    [[ "$dynamic" != *'(RUNPATH)'* && "$dynamic" != *'(RPATH)'* ]] ||
        fail "The privileged Tang executable requires system library paths: $library"
    if [[ $name == "$adapter" ]]; then
        has_dynamic_tag NEEDED "$umd" <<< "$dynamic" || fail "$adapter does not link to $umd"
    fi
    stage_file "$library" "mygpu/lib/$name" 644
done
stage_program() {
    local program=$1 source="$payload/bin/$1" header dynamic
    [[ -f "$source" && -x "$source" && ! -L "$source" ]] || fail "Missing native executable: $source"
    header=$(readelf -h -- "$source") || fail "Invalid ELF executable: $source"
    [[ $(elf_abi <<< "$header") == "$native_abi" && "$header" =~ Type:[[:space:]]+(EXEC|DYN)[[:space:]] ]] ||
        fail "Expected a native executable: $source"
    if [[ $program == piglit ]]; then
        # The native launcher carries the 50 UMD-linked test executables as a ZIP.
        python3 - "$source" <<'PIGLIT'
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from zipfile import BadZipFile, ZipFile

binary = Path(sys.argv[1])
try:
    with binary.open("rb") as stream:
        bootstrap = stream.read(20)
    with ZipFile(binary) as bundle:
        members = bundle.namelist()
        cases = [case["id"] for case in json.loads(bundle.read("gl10-manifest.json"))["cases"]]
        hashes = json.loads(bundle.read("binary-sha256.json"))
        resources = {"__main__.py", "run_piglit_gl10.py", "gl1_conformance.py",
                     "licenses/NOTICES", "licenses/COPYING", "licenses/COPYING.LGPL-2.1"}
        programs = {f"bin/piglit-gl10-{case}-fpga" for case in cases}
        expected = resources | programs | {"gl10-manifest.json", "binary-sha256.json"}
        if (len(members) != len(set(members)) or len(cases) != 50 or len(set(cases)) != 50
                or set(hashes) != set(cases) or set(members) != expected):
            raise ValueError("incomplete KU5P OpenGL 1.0 profile")
        for name in resources:
            bundle.read(name)  # Includes the ZIP CRC check.
        for case in cases:
            program = bundle.read(f"bin/piglit-gl10-{case}-fpga")
            if (program[:6] != bootstrap[:6] or program[18:20] != bootstrap[18:20]
                    or hashlib.sha256(program).hexdigest() != hashes[case]):
                raise ValueError(f"invalid test executable: {case}")
            with tempfile.NamedTemporaryFile() as elf:
                elf.write(program)
                elf.flush()
                dynamic = subprocess.check_output(["readelf", "-dW", elf.name], text=True)
            needed = set(re.findall(r"\(NEEDED\).*?\[([^\]]+)\]", dynamic))
            if not {"libgroadgl1.so.1", "libgroadumd.so.1"} <= needed:
                raise ValueError(f"missing shared adapter or UMD: {case}")
except (BadZipFile, KeyError, ValueError, TypeError, OSError, subprocess.CalledProcessError) as error:
    sys.exit(f"Invalid Piglit release application: {binary}: {error}")
PIGLIT
    elif [[ $program != groad_drm_info && $program != quake ]]; then
        dynamic=$(readelf -dW -- "$source")
        has_dynamic_tag NEEDED "$umd" <<< "$dynamic" ||
            fail "$program does not link to $umd. Run make groadgpu-install to rebuild the release applications."
        case $program in
            tyr-glquake|tyr-glquake-tang-read-stream|groad_lighting)
                has_dynamic_tag NEEDED "$adapter" <<< "$dynamic" ||
                    fail "$program does not link to $adapter. Rebuild the release applications." ;;
        esac
        if [[ $program == tyr-glquake-tang-read-stream && ( "$dynamic" == *'(RPATH)'* || "$dynamic" == *'(RUNPATH)'* ) ]]; then
            fail "The privileged Tang executable must use system library paths: $source"
        fi
    fi
    stage_file "$source" "apps/$program" 755
}

# The CPU reference programs use the same UMD as the hardware versions.
demo_programs=(groad_drm_info xdma_wayland_textured_cube)
for scene in triangle primitives cube texture_quad model fragment_texture_test fragment_rop_test; do
    demo_programs+=("xdma_wayland_$scene" "xdma_wayland_${scene}_software")
done
declare -A optional_files=()
for program in "${demo_programs[@]}" piglit tyr-glquake tyr-glquake-tang-read-stream; do
    optional_files["apps/$program"]=1
    if $full_release || [[ -e "$payload/bin/$program" || -L "$payload/bin/$program" ]]; then stage_program "$program"; fi
done
stage_program groad_lighting

model_dir=assets/models
skin=qw/skins/player_base.png
for asset in "$model_dir/stanford_bunny_res3.ply" "$model_dir/stanford_bunny_README.txt" "assets/quake/$skin"; do
    optional_files["apps/$asset"]=1
done

stage_demo_asset() {
    local source=$1 relative=$2
    [[ -f "$source" && -s "$source" && $(realpath -e -- "$source") == "$(realpath -ms -- "$source")" ]] ||
        fail "Missing regular demo asset: $source"
    stage_file "$source" "apps/$relative" 644
}
if [[ ${exports[apps/xdma_wayland_model]:-} || ${exports[apps/xdma_wayland_model_software]:-} ]]; then
    for file in stanford_bunny_res3.ply stanford_bunny_README.txt; do
        stage_demo_asset "$assets/models/$file" "$model_dir/$file"
    done
fi
if [[ ${exports[apps/xdma_wayland_texture_quad]:-} || ${exports[apps/xdma_wayland_texture_quad_software]:-} ||
      ${exports[apps/xdma_wayland_textured_cube]:-} ]]; then
    if [[ -e "$quake_assets/$skin" ]]; then
        stage_demo_asset "$quake_assets/$skin" "assets/quake/$skin"
    fi
fi

if [[ ${exports[apps/tyr-glquake]:-} || ${exports[apps/tyr-glquake-tang-read-stream]:-} ]]; then
    stage_program quake

    # Only game assets are release inputs. Saves and configuration belong to the player.
    id1=${GROADGPU_QUAKE_ID1:-$quake_assets/id1}
    if [[ -n ${GROADGPU_QUAKE_ID1:-} || -e "$id1/pak0.pak" ]]; then
        [[ -d "$id1" && $(realpath -e -- "$id1") == "$(realpath -ms -- "$id1")" ]] ||
            fail "Missing regular Quake data directory: $id1"
        [[ -f "$id1/pak0.pak" ]] || fail "Missing Quake game data: $id1/pak0.pak"
        for pak in "$id1/pak0.pak" "$id1/pak1.pak"; do
            [[ -e "$pak" || -L "$pak" ]] || continue
            [[ -f "$pak" && ! -L "$pak" ]] || fail "Expected a regular game archive: $pak"
            python3 - "$pak" <<'PAK'
from pathlib import Path
import struct
import sys

pak = Path(sys.argv[1])
size = pak.stat().st_size
with pak.open("rb") as stream:
    header = stream.read(12)
    if len(header) == 12:
        magic, start, length = struct.unpack("<4sII", header)
        if magic == b"PACK" and start >= 12 and length and length % 64 == 0 and start + length <= size:
            sys.exit(0)
sys.exit(f"Invalid Quake PAK header or directory: {pak}")
PAK
            stage_file "$pak" "apps/id1/${pak##*/}" 644
        done
        [[ ! -L "$id1/music" ]] || fail "Expected a regular music directory: $id1/music"
        for track in "$id1"/music/track[0-9][0-9].ogg; do
            [[ -e "$track" || -L "$track" ]] || continue
            [[ -f "$track" && ! -L "$track" && $(head -c 4 -- "$track") == OggS ]] ||
                fail "Invalid Quake music track: $track"
            stage_file "$track" "apps/id1/music/${track##*/}" 644
        done
    fi
fi

# Accept locally built images and preserve any checked image already in
# the output. The first package can be built without flash images.
images=(ku5p/fury.mcs tang/taau.fs)
sources=("${GROADGPU_KU5P_MCS:-}" "${GROADGPU_TANG_FS:-}")
sums=$stage/flash-sums
: > "$sums"
for i in "${!images[@]}"; do
    image=${images[i]}
    source=${sources[i]}
    if [[ -z "$source" && -f "$payload/flash/$image" ]]; then
        source="$payload/flash/$image"
    fi
    if [[ -z "$source" && -e "$output/flash/$image" ]]; then
        source="$output/flash/$image"
        expected=$(awk -v image="$image" '$2 == image { print $1 }' "$output/flash/SHA256SUMS")
        digest=$(sha256sum < "$source")
        [[ "${digest%% *}" == "$expected" ]] || fail "Existing image checksum differs: $source"
    fi
    [[ -n "$source" ]] || continue
    [[ -f "$source" && -s "$source" && ! -L "$source" ]] ||
        fail "Missing regular flash image: $source"
    stage_file "$source" "flash/$image" 644
    staged="$stage/flash/$image"
    [[ -f "$staged" ]] || staged="$output/flash/$image"
    digest=$(sha256sum < "$staged")
    printf '%s  %s\n' "${digest%% *}" "$image" >> "$sums"
done
if [[ -s "$sums" ]]; then
    stage_file "$sums" flash/SHA256SUMS 644
fi

for module in "${modules[@]}"; do
    if [[ -n "$prebuilt" ]]; then
        stage_file "/proc/self/fd/8/$module.ko" "mygpu/modules/$release/$module.ko" 644
        continue
    fi
    file="$payload/modules/$module.ko"
    if [[ ! -f "$file" ]]; then
        file=$(modinfo -k "$release" -n "$module") || fail "Missing $module for kernel $release"
    fi
    # Ship plain .ko files regardless of the packaging host's compression.
    case "$file" in
        *.ko) unpacker= ;;
        *.ko.gz) unpacker=gzip ;;
        *.ko.xz) unpacker=xz ;;
        *.ko.zst) unpacker=zstd ;;
        *) fail "Unknown kernel module format: $file" ;;
    esac
    if [[ -n "$unpacker" ]]; then
        "$unpacker" -dc -- "$file" > "$stage/$module.ko"
        file="$stage/$module.ko"
    fi
    check_module "$file" "$module" "$release"
    stage_file "$file" "mygpu/modules/$release/$module.ko" 644
done
stage_file "$installer" install.sh 755

# Keep legacy files (including Quake saves) outside output. Reject unrecognized
# entries so that a packaging mistake cannot delete personal files.
find "$output" -mindepth 1 \( -path "$stage" -prune \) -o \
    \( -path "$output/apps/quake" -print0 -prune \) -o -print0 > "$stage/inventory"
while IFS= read -r -d '' file; do
    relative=${file#"$output/"}
    if [[ $relative == apps/quake && -d "$file" && ! -L "$file" ]]; then
        legacy+=("$relative")
        continue
    fi
    if [[ ${exports[$relative]:-} ]]; then continue; fi
    if [[ ${optional_files[$relative]:-} && -f "$file" && ! -L "$file" ]]; then
        legacy+=("$relative")
        continue
    fi
    case "$relative" in
        Makefile|mygpu/host.mk|mygpu/groadgpu-runtime.tar.gz|apps/run_cpu_boost.py|apps/quake)
            legacy+=("$relative")
            continue ;;
    esac
    [[ ! -L "$file" ]] || fail "Unexpected symlink: $file"
    case "$relative" in
        apps/assets|apps/assets/models|apps/assets/quake|apps/assets/quake/qw|apps/assets/quake/qw/skins)
            [[ -d "$file" ]] || fail "Expected a demo asset directory: $file"
            continue ;;
    esac
    # Quake may have created player files after publication.
    if [[ ( "$relative" == apps/id1 || "$relative" == apps/id1/* ) && ( -d "$file" || -f "$file" ) ]]; then continue; fi
    if [[ -d "$file" && ( "$relative" == apps || "$relative" == flash || "$relative" == flash/ku5p ||
                            "$relative" == flash/tang || "$relative" == mygpu || "$relative" == mygpu/lib || "$relative" == mygpu/modules ||
                            "$relative" =~ ^mygpu/modules/[^/]+$ ) ]]; then continue; fi
    if [[ "$relative" =~ ^mygpu/modules/([^/]+)/(groadgpu_ku5p|groadgpu_tang|xdma|gowin_demo)\.ko(\.(gz|xz|zst))?$ ]]; then
        kernel=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]}
        check_module "$file" "$name" "$kernel"
        if [[ $kernel == "$release" || $name == xdma || $name == gowin_demo ]]; then
            legacy+=("$relative")
        fi
        continue
    fi
    fail "Unrecognized output entry: $file. Move it outside output and retry."
done < "$stage/inventory"

for dir in flash flash/ku5p flash/tang; do
    [[ ! -e "$output/$dir" || -d "$output/$dir" ]] || fail "Expected a release directory: $output/$dir"
done
if (( ${#legacy[@]} )); then
    backup=$(mktemp -d -- "$output.legacy.XXXXXXXX")
    printf 'Preserving previous package files in %s\n' "$backup"
    for relative in "${legacy[@]}"; do
        mkdir -p -- "$(dirname -- "$backup/$relative")"
        mv -T -- "$output/$relative" "$backup/$relative"
    done
fi
mkdir -p -- "$output/flash/ku5p" "$output/flash/tang"
for relative in "${changed[@]}"; do
    target="$output/$relative"
    mkdir -p -- "${target%/*}"
    mv -fT -- "$stage/$relative" "$target"
done
printf 'GROADGPU binaries and installer ready at %s (%d files updated).\n' "$output" "${#changed[@]}"
