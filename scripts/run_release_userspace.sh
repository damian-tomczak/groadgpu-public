#!/usr/bin/env bash
# Compile against the same userspace ABI as the Ubuntu 24.04 amd64 FPGA host.
set -euo pipefail
(( $# == 1 || $# == 2 )) || { echo "Usage: $0 PAYLOAD_DIR [CACHE_DIR]" >&2; exit 2; }
[[ $(uname -m) == x86_64 ]] || { echo "The release build requires an x86-64 laptop." >&2; exit 1; }
repo=$(realpath -- "$(dirname -- "$0")/..")
payload=$(realpath -e -- "$1")
cache=${XDG_CACHE_HOME:-$HOME/.cache}/groadgpu/userspace
# Bump the SDK version when changing its package set or the base root filesystem.
sdk=$cache/noble-amd64-v1
mkdir -p -- "$cache"
(
    flock -x 9
    [[ ! -d $sdk ]] || exit 0
    tmp=$(mktemp -d -- "$cache/.noble.XXXXXXXX")
    trap 'rm -rf -- "$tmp"' EXIT
    root=$tmp/root
    mkdir "$root"
    image=ubuntu-base-24.04.5-base-amd64.tar.gz
    curl --fail --location --retry 3 --output "$tmp/$image" \
        "https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/$image"
    # SHA256SUMS signed by the Ubuntu CD Image Automatic Signing Key.
    (cd "$tmp" && echo "e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86  $image" | sha256sum --check)
    tar --no-same-owner -xzf "$tmp/$image" -C "$root"
    cat > "$root/etc/apt/sources.list.d/ubuntu.sources" <<'SOURCES'
Types: deb
URIs: https://archive.ubuntu.com/ubuntu
Suites: noble noble-updates noble-security
Components: main universe
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
SOURCES
    # APT checks the archive signatures and downloads dependencies. Extracting
    # the debs creates a compiler sysroot without running system-wide installers.
    mkdir -p "$root/etc/ssl/certs"
    apt=(bwrap --unshare-all --share-net --uid 0 --gid 0 --bind "$root" /
         --dev /dev --proc /proc --ro-bind /etc/resolv.conf /etc/resolv.conf
         --ro-bind /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
         --chdir / -- apt-get -o APT::Sandbox::User=root -o Acquire::Languages=none -o Acquire::Retries=3)
    "${apt[@]}" update
    "${apt[@]}" install --yes --no-install-recommends --download-only \
        gcc make libc6-dev binutils python3 pkg-config libwayland-dev wayland-protocols \
        libdrm-dev libgbm-dev libdecor-0-dev libxkbcommon-dev libgl-dev libglu1-mesa-dev zlib1g-dev
    for deb in "$root"/var/cache/apt/archives/*.deb; do dpkg-deb -x "$deb" "$root"; done
    ln -sfn gcc "$root/usr/bin/cc"
    rm -rf -- "$root/var/cache/apt/archives" "$root/var/lib/apt/lists"
    mkdir -p "$root/src" "$root/payload"
    mv -T -- "$root" "$sdk"
) 9<"$cache"

# TyrQuake embeds its compilation date. Only changes to its build inputs
# should advance that date; source archives without Git metadata use epoch 0.
epoch=${SOURCE_DATE_EPOCH:-$(git -C "$repo/tyrquake" log -1 --format=%ct -- \
    Makefile NQ QW common include scripts 2>/dev/null || true)}
epoch=${epoch:-0}
mounts=()
args=()
if (( $# == 2 )); then
    mkdir -p -- "$2"
    state=$(realpath -e -- "$2")
    exec 8<"$state"
    flock -x 8
    cd "$repo"
    # A change to the build rules or compiler may invalidate any object.
    # Applications and headers, in contrast, use the actual Make dependencies.
    tree=$state/release-userspace-tree
    rules=$({ sha256sum Makefile host/linux/Makefile tests/gl1/build.mk tyrquake/Makefile \
                         scripts/{run,build}_release_userspace.sh scripts/piglit_sources.py \
                         tests/gl1/piglit/{gl10-manifest,upstream-manifest}.json
              stat -c '%d:%i:%y' "$sdk"
           } | sha256sum)
    if [[ ! -f $state/userspace.rules || $(<"$state/userspace.rules") != "$rules" ]]; then
        rm -rf -- "$tree"
    fi
    # An interrupted compiler or linker can leave a truncated, newer target.
    # Trust this tree on the next invocation only after make succeeds.
    rm -f -- "$state/userspace.rules"
    mkdir -p -- "$tree"
    # Compare content and assign new timestamps only on content changes. This
    # works for checkouts with older mtimes and keeps generated objects private.
    piglit=tests/gl1/piglit
    sources=$(python3 -B scripts/piglit_sources.py "$piglit")
    rsync -rcpR --delete --exclude=__pycache__/ --exclude="/$piglit/upstream/" \
        Makefile include tests/gl1 tyrquake/{Makefile,NQ,QW,common,include,scripts} \
        scripts/{build_piglit_release,run_piglit_gl10,gl1_conformance,piglit_sources}.py "$tree/"
    mkdir -p -- "$tree/$piglit/upstream"
    rsync -rcp --files-from=- "$piglit/upstream/" "$tree/$piglit/upstream/" <<< "$sources"
    for dir in host/linux third_party/dma_ip_drivers/XDMA/linux-kernel/xdma \
               upscaler/{client,driver,include,vendor/gowin_pcie_demo/{driver,include}}; do
        mkdir -p -- "$tree/$dir"
        rsync -rcp --delete --include='protocols/' --include='*.xml' --include='Makefile' \
            --include='*.[ch]' --exclude='*' "$dir/" "$tree/$dir/"
    done
    if [[ ! -f $state/userspace.epoch || $(<"$state/userspace.epoch") != "$epoch" ]]; then
        # These NQ objects embed __DATE__ and __TIME__ from SOURCE_DATE_EPOCH.
        touch "$tree"/tyrquake/{NQ/host.c,NQ/host_cmd.c,common/common.c}
        printf '%s\n' "$epoch" > "$state/userspace.epoch"
    fi
    mounts=(--bind "$tree" /tmp/groadgpu-work)
    args=(/tmp/groadgpu-work)
fi
bwrap --unshare-all --die-with-parent --ro-bind "$sdk" / --dev /dev --proc /proc \
    --tmpfs /tmp --ro-bind "$repo" /src --bind "$payload" /payload --chdir /src \
    --clearenv --setenv HOME /tmp --setenv PATH /usr/bin:/bin --setenv LC_ALL C \
    --setenv SOURCE_DATE_EPOCH "$epoch" --setenv JOBS "${JOBS:-1}" \
    "${mounts[@]}" /bin/bash scripts/build_release_userspace.sh /payload "${args[@]}"
if (( $# == 2 )); then
    printf '%s\n' "$rules" > "$state/userspace.rules"
fi
