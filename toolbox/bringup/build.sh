#!/usr/bin/env bash
# Installs the bring-up toolbox's tools on top of fedora-toolbox. Runs
# inside toolbox/bringup/Containerfile with the repository mounted at /ctx.
#
# Every package here is checked: one that Fedora doesn't have fails the
# build, unless it has a fallback below, and bringup-check then fails the
# build if any tool is still missing. A tool never goes missing quietly.
set -euo pipefail

ctx=/ctx

packages=(
    # Kernel builds: arm64 cross GCC, LLVM (perpetua builds with LLVM=1),
    # Rust for Rust drivers, and the host tools Kbuild needs.
    gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu
    clang lld llvm
    rust rust-src bindgen-cli
    gcc gcc-c++ make bc bison flex perl perl-FindBin dwarves
    elfutils-libelf-devel elfutils-devel openssl openssl-devel openssl-devel-engine
    ncurses-devel python3 python3-devel rsync cpio kmod
    xz lz4 zstd gzip bzip2 patch diffutils findutils hostname which tar
    ccache sparse codespell
    # Fedora's own kernel and RPMs: configs, source RPMs, packaging.
    rpm-build rpmdevtools fedpkg koji
    # Device trees and patches.
    dtc libfdt-devel python3-libfdt python3-dtschema yamllint
    b4 git-email
    # Android boot chain: adb, fastboot, mkbootimg, unpack_bootimg,
    # avbtool, sparse images, super partitions.
    android-tools
    # lk2nd and other 32-bit ARM bootloaders.
    arm-none-eabi-gcc-cs arm-none-eabi-binutils-cs
    python3-pyasn1-modules python3-pycryptodomex
    # Reading Nura and postmarketOS device packages.
    pmbootstrap
    # QEMU for arm64 boot tests, with UEFI firmware.
    qemu-system-aarch64-core qemu-img edk2-aarch64 qemu-user-static-aarch64
    # bootc images: building, inspecting, signing.
    bootc ostree podman buildah skopeo cosign
    # Disks, partitions and filesystems for flashable images.
    e2fsprogs dosfstools mtools erofs-utils squashfs-tools parted gdisk
    # USB and serial.
    usbutils picocom
    # Everyday tools.
    git gh jq just ripgrep fd-find ShellCheck tmux vim-enhanced file unzip
    nodejs nodejs-npm python3-pip pipx
)

dnf -y install --skip-unavailable "${packages[@]}"

missing=()
for pkg in "${packages[@]}"; do
    rpm -q "${pkg}" > /dev/null 2>&1 || missing+=("${pkg}")
done

pip_install() {
    pip install --no-cache-dir --root-user-action=ignore --prefix=/usr/local "$@"
}

cosign_from_github() {
    local version=v2.6.3 arch
    case "$(uname -m)" in
        x86_64) arch=amd64 ;;
        aarch64) arch=arm64 ;;
        *) return 1 ;;
    esac
    local base="https://github.com/sigstore/cosign/releases/download/${version}"
    curl -fsSL --retry 5 -o /tmp/cosign "${base}/cosign-linux-${arch}"
    curl -fsSL --retry 5 -o /tmp/cosign_checksums.txt "${base}/cosign_checksums.txt"
    (cd /tmp && grep " cosign-linux-${arch}\$" cosign_checksums.txt | sed "s/cosign-linux-${arch}/cosign/" | sha256sum -c -)
    install -m 0755 /tmp/cosign /usr/local/bin/cosign
}

# Packages Fedora 45 may not carry, with the upstream way in.
unresolved=()
for pkg in "${missing[@]}"; do
    case "${pkg}" in
        pmbootstrap) pip_install pmbootstrap ;;
        python3-dtschema) pip_install dtschema ;;
        b4) pip_install b4 ;;
        cosign) cosign_from_github ;;
        *) unresolved+=("${pkg}"); continue ;;
    esac
    echo "${pkg}: not in Fedora ${RELEASE}, installed from upstream instead"
done
if (( ${#unresolved[@]} )); then
    echo "Not available in Fedora ${RELEASE} and no fallback: ${unresolved[*]}" >&2
    exit 1
fi

# Homebrew, like every Pinniped OS image. The seed lives under /usr/share;
# /etc/profile.d/pinniped-bringup.sh copies it into place on first login
# when the host doesn't already share its own /home/linuxbrew.
BREW_SEED_ONLY=1 bash "${ctx}/build_files/shared/30-homebrew.sh"

chmod 0755 /usr/bin/pinniped-bringup /usr/libexec/pinniped-os/bringup-check \
    /usr/libexec/pinniped-os/brew-setup

if [[ -n "${IMAGE_VERSION}" ]]; then
    echo "${IMAGE_VERSION}" > /usr/share/pinniped-os/bringup/version
fi

dnf clean all
rm -rf /var/cache/libdnf5/* /var/log/dnf5.log* /root/.cache

# Fail the build if anything a bring-up session needs is missing.
/usr/libexec/pinniped-os/bringup-check
