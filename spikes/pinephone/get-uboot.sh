#!/usr/bin/env bash
# Fetches Fedora's U-Boot builds for the PinePhone and for QEMU from the
# uboot-images-armv8 package, in a Fedora container, and writes
# OUTDIR/u-boot-sunxi-with-spl.bin, OUTDIR/qemu_arm64-u-boot.bin and
# OUTDIR/uboot.txt (package version and sha256 of each). factory#250.
#
#   get-uboot.sh OUTDIR [RELEASE]      RELEASE defaults to 45
set -euo pipefail

out="${1:?usage: get-uboot.sh OUTDIR [RELEASE]}"
release="${2:-45}"
mkdir -p "${out}"
out="$(cd "${out}" && pwd)"

podman run --rm -v "${out}:/out:z" "registry.fedoraproject.org/fedora:${release}" bash -euc '
    dnf -y -q --setopt=install_weak_deps=False install uboot-images-armv8 >/dev/null
    cp /usr/share/uboot/pinephone/u-boot-sunxi-with-spl.bin /out/
    cp /usr/share/uboot/qemu_arm64/u-boot.bin /out/qemu_arm64-u-boot.bin
    {
        echo "uboot-images-armv8 $(rpm -q --qf "%{VERSION}-%{RELEASE}" uboot-images-armv8)"
        cd /out && sha256sum u-boot-sunxi-with-spl.bin qemu_arm64-u-boot.bin
    } > /out/uboot.txt
    chmod a+r /out/*
'
cat "${out}/uboot.txt"
