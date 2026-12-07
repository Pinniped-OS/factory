#!/usr/bin/env bash
# Builds the PinePhone microSD image: installs a generic bootc image to a raw
# disk, then writes Fedora's U-Boot into the gap before the first partition
# (write-firmware.sh). factory#250.
#
#   build-image.sh IMAGE OUT.raw U-BOOT-BIN [TARGET-IMGREF]
#
# IMAGE must be an aarch64 bootc image in root's container storage (run on an
# aarch64 machine, or the install fails on QEMU user emulation), for example
# the published one after `sudo podman pull ghcr.io/pinniped-os/monk:45`.
# TARGET-IMGREF is what the installed system tracks for updates (default IMAGE
# without a registry's localhost prefix).
#
# The disk is the same one the VM boot gate (tests/vm/boot.sh) makes, bootc's
# own layout with an ext4 root: GPT, a 512 MiB ESP at 1 MiB and a root
# partition with /boot on it. Nothing here touches a phone; the output is a file.
#
#   DISK_SIZE   size of the image (default 8G)
#   CONSOLE     kernel console (default ttyS0,115200, the PinePhone's uart0
#               on the headphone-jack UART; the bootc install karg)
set -euo pipefail

image="${1:?usage: build-image.sh IMAGE OUT.raw U-BOOT-BIN [TARGET-IMGREF]}"
out="${2:?usage: build-image.sh IMAGE OUT.raw U-BOOT-BIN [TARGET-IMGREF]}"
uboot="${3:?usage: build-image.sh IMAGE OUT.raw U-BOOT-BIN [TARGET-IMGREF]}"
target="${4:-${image#localhost/}}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ((EUID == 0)); then sudo=(); else sudo=(sudo); fi

[[ "$(uname -m)" == aarch64 ]] || echo "::warning::not an aarch64 machine; bootc install will probably fail" >&2

rm -f "${out}"
mkdir -p "$(dirname "${out}")"
truncate -s "${DISK_SIZE:-8G}" "${out}"
abs_out="$(cd "$(dirname "${out}")" && pwd)/$(basename "${out}")"

# Same call as tests/vm/boot.sh, minus the SSH key.
"${sudo[@]}" podman run --rm --privileged --pid=host \
    --security-opt label=type:unconfined_t \
    -v /dev:/dev -v /var/lib/containers:/var/lib/containers \
    -v "${abs_out}:/output/disk.raw" \
    "${image}" bootc install to-disk \
    --via-loopback --generic-image --wipe \
    --filesystem ext4 \
    --target-imgref "${target}" --skip-fetch-check \
    --karg "console=${CONSOLE:-ttyS0,115200}" \
    /output/disk.raw

"${sudo[@]}" chown "$(id -u):$(id -g)" "${abs_out}"
"${here}/write-firmware.sh" "${abs_out}" "${uboot}"
