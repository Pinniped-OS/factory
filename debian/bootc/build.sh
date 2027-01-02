#!/usr/bin/env bash
# Builds bootc from source for the Debian lane, in debian/Containerfile's
# bootc-build stage. bootc isn't packaged in Debian. The stage runs on the
# build machine's own arch: a native build when that is the target arch
# (amd64 on x86_64 runners, arm64 on arm64 runners), a cross build for armhf.
#
#   build.sh deps    the toolchain and the target's -dev packages
#   build.sh build   clone the pinned release, patch it, build it into /src
#
# Two steps, so a cached toolchain layer survives a change to the bootc
# version. TARGETARCH and BUILDARCH are BuildKit's (amd64, arm64, arm).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

step="${1:?deps or build}"
: "${TARGETARCH:?}" "${BUILDARCH:?}" "${BOOTC_VERSION:?}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "${TARGETARCH}" in
    amd64) rust=x86_64-unknown-linux-gnu deb=amd64 triplet=x86_64-linux-gnu ;;
    arm64) rust=aarch64-unknown-linux-gnu deb=arm64 triplet=aarch64-linux-gnu ;;
    arm) rust=armv7-unknown-linux-gnueabihf deb=armhf triplet=arm-linux-gnueabihf ;;
    *) echo "No bootc build for ${TARGETARCH}" >&2; exit 1 ;;
esac
cross=false
[[ "${TARGETARCH}" == "${BUILDARCH}" ]] || cross=true

export CARGO_HOME=/opt/rust RUSTUP_HOME=/opt/rust PATH="/opt/rust/bin:${PATH}"

if [[ "${step}" == deps ]]; then
    libs=(libostree-dev libzstd-dev libssl-dev libselinux1-dev)
    tools=(ca-certificates curl file git make gcc libc6-dev pkgconf clang libclang-dev)
    if ${cross}; then
        dpkg --add-architecture "${deb}"
        tools+=("gcc-${triplet}" "libc6-dev-${deb}-cross")
        libs=("${libs[@]/%/:${deb}}")
    fi
    apt-get update
    apt-get install -y --no-install-recommends "${tools[@]}" "${libs[@]}"
    # To a file, not a pipe, so a retry can't leave half a script in front.
    curl --proto '=https' --tlsv1.2 -sSf --retry 5 --retry-all-errors \
        -o /tmp/rustup-init.sh https://sh.rustup.rs
    sh /tmp/rustup-init.sh -y --profile minimal --default-toolchain stable --no-modify-path
    rm /tmp/rustup-init.sh
    rustup target add "${rust}"
    exit 0
fi

[[ "${step}" == build ]] || { echo "Unknown step ${step}" >&2; exit 1; }

if ${cross}; then
    # selinux-sys runs bindgen, which needs libclang and the target's headers.
    #
    # Debian armhf's C libraries use 64-bit time_t (the t64 transition), but
    # Rust's armv7 gnueabihf target still uses 32-bit time_t, and the libc
    # crate's opt-in for 64-bit time breaks crates bootc uses (rustix,
    # socket2). bootc's FFI to libostree and glib passes no time_t, and glibc
    # still exports the 32-bit time symbols Rust calls, so this builds with
    # the target's default ABI. That leaves bootc itself with a 2038 limit on
    # armhf.
    var="${rust//-/_}"
    upper="${var^^}"
    export PKG_CONFIG_ALLOW_CROSS=1 PKG_CONFIG_SYSROOT_DIR=/ \
        PKG_CONFIG_LIBDIR="/usr/lib/${triplet}/pkgconfig:/usr/share/pkgconfig"
    export "CC_${var}=${triplet}-gcc" "AR_${var}=${triplet}-ar" \
        "CARGO_TARGET_${upper}_LINKER=${triplet}-gcc" \
        "BINDGEN_EXTRA_CLANG_ARGS_${var}=--target=${triplet} -I/usr/include/${triplet}"
fi

# git doesn't retry a dropped connection. It removes /src when a clone fails.
for try in 1 2 3 4; do
    git clone --depth 1 --branch "${BOOTC_VERSION}" https://github.com/bootc-dev/bootc /src && break
    [[ ${try} -lt 4 ]] || exit 1
    echo "Cloning bootc failed; trying again in $((try * 20))s" >&2
    sleep $((try * 20))
done
cd /src
# Lets `bootc install` lay out an EFI disk on 32-bit ARM (factory#142). It
# only adds target_arch = "arm", so it changes nothing on amd64 or arm64.
git apply "${here}/arm32-efi.patch"
# v1.17.6's /var migration code passes rustix's 64-bit inode number where
# libc's ino_t is wanted, which is 32 bits on armv7, so it doesn't build
# there. The conversion is a no-op on amd64 and arm64.
git apply "${here}/arm32-ino.patch"
cargo build --release --locked --target "${rust}" \
    -p bootc -p system-reinstall-bootc -p bootc-initramfs-setup
mkdir -p target/release
cp "target/${rust}/release/bootc" \
    "target/${rust}/release/system-reinstall-bootc" \
    "target/${rust}/release/bootc-initramfs-setup" target/release/
rm -rf "target/${rust}"
file target/release/bootc
