#!/usr/bin/env bash
# Build and package Blossom with Neutron Clang.
set -euo pipefail

upload=false
case "${1:-}" in
    --upload)
        upload=true
        shift
        ;;
    -h|--help)
        cat <<'EOF'
Usage: ./build.sh [--upload]

Build Image.gz-dtb and package an AnyKernel3 ZIP.
  --upload  Publish the ZIP to GitHub Releases using authenticated gh.

Build settings: OUT_DIR, JOBS, NEUTRON_CLANG_DIR.
ccache is used when installed. Set USE_CCACHE=0 to disable it, or set
CCACHE_DIR to share a cache across output directories.
Release settings: RELEASE_REPO (default xc112lg/blossom-4.19-stock-port),
RELEASE_TAG (default kernel release plus ZIP checksum prefix), RELEASE_TARGET
(optional branch or commit for a new tag).
EOF
        exit 0
        ;;
esac
if [[ $# -ne 0 ]]; then
    printf 'Unexpected argument: %s\n' "$1" >&2
    exit 2
fi
if $upload; then
    command -v gh >/dev/null || { printf 'GitHub CLI (gh) is required for --upload.\n' >&2; exit 1; }
    gh auth status --hostname github.com
fi

source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
output_dir=${OUT_DIR:-"$source_dir/.out"}
mkdir -p -- "$output_dir"
output_dir=$(cd -- "$output_dir" && pwd)
exec 9>"$output_dir/.build.lock"
flock 9

neutron_version() {
    local version
    version=$("$1" --version 2>/dev/null) && [[ $version == "Neutron clang version "* ]]
}

download_neutron() (
    local_release=06092026
    local_archive="neutron-clang-$local_release.tar.zst"
    release_url=https://github.com/Neutron-Toolchains/clang-build-catalogue/releases/download
    antman_revision=0b32c45e3ad83a953b4bc3fd2feb4ad3cc87c1e8

    staging=$(mktemp -d "$output_dir/toolchains/.neutron.XXXXXX")
    trap 'rm -rf -- "$staging"' EXIT
    curl --fail --location --retry 3 --output "$staging/$local_archive" \
        "$release_url/$local_release/$local_archive"
    cd -- "$staging"
    printf '%s  %s\n' 531083928c8e37f6b31e324dbfd0b5a8323f989b1c57ff2c1368b889b5b1bd30 "$local_archive" |
        sha256sum --check
    mkdir toolchain
    tar -I zstd -xf "$local_archive" -C toolchain

    if ! neutron_version "$staging/toolchain/bin/clang"; then
        curl --fail --location --retry 3 --output antman \
            "https://raw.githubusercontent.com/Neutron-Toolchains/antman/$antman_revision/antman"
        printf '%s  antman\n' deef2dcf11568403c712432ecb7678ef62c3244054ccfee8510ef94a8a8fb04d |
            sha256sum --check
        # Keep the compatibility libraries at a stable path for the ELF interpreters.
        export NEUTRON_GLIBC_DIR="$output_dir/toolchains/glibc-$local_release"
        sed -i 's|GLIBC_DIR="${HOME}/.neutron-tc/glibc"|GLIBC_DIR="$NEUTRON_GLIBC_DIR"|' antman
        cd toolchain
        bash ../antman --patch=glibc --noconfirm --noaxel
        cd ..
    fi

    "$staging/toolchain/bin/clang" --version
    neutron_version "$staging/toolchain/bin/clang"
    mv -T -- toolchain "$toolchain_dir"
)

if [[ -n ${NEUTRON_CLANG_DIR:-} ]]; then
    clang_path="$NEUTRON_CLANG_DIR/bin/clang"
    if ! neutron_version "$clang_path"; then
        printf 'No working Neutron Clang at %s\n' "$clang_path" >&2
        exit 1
    fi
    clang_path=$(realpath -- "$clang_path")
else
    clang_path=$(type -P clang || true)
    if ! neutron_version "$clang_path"; then
        toolchain_dir="$output_dir/toolchains/neutron-06092026"
        clang_path="$toolchain_dir/bin/clang"
        if ! neutron_version "$clang_path"; then
            mkdir -p -- "$output_dir/toolchains"
            download_neutron
        fi
    fi
fi

export PATH="$(dirname -- "$clang_path"):$PATH"

cc=clang
hostcxx=clang++
if [[ ${USE_CCACHE:-1} != 0 ]] && command -v ccache >/dev/null; then
    export CCACHE_DIR="${CCACHE_DIR:-$output_dir/ccache}"
    export CCACHE_TEMPDIR="${CCACHE_TEMPDIR:-$output_dir/.ccache-tmp}"
    compiler_wrapper="$output_dir/ccache-compiler"
    # Kbuild tests compiler and assembler features via stdin and /dev/null.
    cat > "$compiler_wrapper" <<'EOF'
#!/bin/sh
compiler=$1
shift
for arg in "$@"; do
    case "$arg" in
        -|/dev/null) exec "$compiler" "$@" ;;
    esac
done
exec ccache "$compiler" "$@"
EOF
    chmod +x "$compiler_wrapper"
    cc="$compiler_wrapper clang"
    hostcxx="$compiler_wrapper clang++"
    printf 'Compiler cache: %s\n' "$CCACHE_DIR"
fi

make_args=(
    -C "$source_dir" O="$output_dir" ARCH=arm64
    LLVM=1 LLVM_IAS=1 CC="$cc" LD=ld.lld AR=llvm-ar NM=llvm-nm
    OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump READELF=llvm-readelf
    HOSTCC="$cc" HOSTCXX="$hostcxx" CLANG_TRIPLE=aarch64-linux-gnu-
    CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}
    CROSS_COMPILE_ARM32=${CROSS_COMPILE_ARM32:-arm-linux-gnueabi-}
    CROSS_COMPILE_COMPAT=${CROSS_COMPILE_COMPAT:-arm-linux-gnueabi-}
)

make "${make_args[@]}" blossom_defconfig
make "${make_args[@]}" -j"${JOBS:-$(nproc)}" Image.gz-dtb
kernel_image="$output_dir/arch/arm64/boot/Image.gz-dtb"
printf 'Kernel image: %s\n' "$kernel_image"

anykernel_revision=41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1
anykernel_sha256=792b37fec7d1221570a4f1deb777a2d2cb8261596b1465a70bd7abfb30e268a2
anykernel_archive="$output_dir/toolchains/anykernel3-$anykernel_revision.tar.gz"
staging=$(mktemp -d "$output_dir/.anykernel.XXXXXX")
trap 'rm -rf -- "$staging"' EXIT
if [[ ! -f "$anykernel_archive" ]]; then
    curl --fail --location --retry 3 --output "$staging/anykernel3.tar.gz" \
        "https://codeload.github.com/osm0sis/AnyKernel3/tar.gz/$anykernel_revision"
    printf '%s  %s\n' "$anykernel_sha256" "$staging/anykernel3.tar.gz" | sha256sum --check
    mkdir -p -- "$output_dir/toolchains"
    mv -- "$staging/anykernel3.tar.gz" "$anykernel_archive"
else
    printf '%s  %s\n' "$anykernel_sha256" "$anykernel_archive" | sha256sum --check
fi

tar -xzf "$anykernel_archive" --strip-components=1 -C "$staging"
install -m 755 "$source_dir/packaging/anykernel.sh" "$staging/anykernel.sh"
cp -- "$kernel_image" "$staging/Image.gz-dtb"
installer="$staging/META-INF/com/google/android/update-binary"
sed -i \
    -e 's/local device devicename match product testname vendordevice vendorproduct;/local device devicename match product testname vendordevice vendorproduct hwname;/' \
    -e '/^  for testname in .*device\.name/i\  hwname=$(getprop ro.boot.hwname 2>/dev/null);' \
    -e 's/for devicename in \$device \$product \$vendordevice \$vendorproduct;/for devicename in $device $product $vendordevice $vendorproduct $hwname;/' \
    "$installer"
grep -Fq 'vendorproduct $hwname;' "$installer"
kernel_release=$(cat "$output_dir/include/config/kernel.release")
package="Blossom-$kernel_release-AnyKernel3.zip"
(
    cd -- "$staging"
    zip -q -r -9 "$package" anykernel.sh Image.gz-dtb META-INF tools LICENSE
    unzip -tq "$package"
)
mv -- "$staging/$package" "$output_dir/$package"
printf 'Recovery ZIP: %s/%s\n' "$output_dir" "$package"

if $upload; then
    repo=${RELEASE_REPO:-xc112lg/blossom-4.19-stock-port}
    archive="$output_dir/$package"
    checksum=$(sha256sum "$archive" | cut -d ' ' -f 1)
    tag=${RELEASE_TAG:-"blossom-$kernel_release-${checksum:0:12}"}
    target_args=()
    if [[ -n ${RELEASE_TARGET:-} ]]; then
        target_args=(--target "$RELEASE_TARGET")
    fi
    printf 'AnyKernel3 ZIP for compatible Blossom 4.19 setups.\n\nSHA-256: %s\n' \
        "$checksum" > "$staging/release-notes.txt"
    gh release create "$tag" "$archive" --repo "$repo" "${target_args[@]}" \
        --title "Blossom $kernel_release" --notes-file "$staging/release-notes.txt"
fi
