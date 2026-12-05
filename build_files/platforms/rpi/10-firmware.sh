#!/usr/bin/env bash
set -euo pipefail

packages=(bcm283x-firmware bcm283x-overlays bcm2835-firmware bcm2711-firmware bcm2712-firmware)
dnf -y install "${packages[@]}" uboot-images-armv8

payload=/usr/lib/pinniped-rpi/firmware
mkdir -p "${payload}"
while IFS= read -r file; do
    [[ "${file}" == /boot/efi/* && -f "${file}" ]] || continue
    relative="${file#/boot/efi/}"
    install -D -m 0644 "${file}" "${payload}/${relative}"
    rm -f "${file}"
done < <(rpm -ql "${packages[@]}")
install -m 0644 /usr/share/uboot/rpi_arm64/u-boot.bin "${payload}/rpi-u-boot.bin"
install -m 0644 /usr/share/licenses/bcm283x-firmware/LICENCE.broadcom "${payload}/LICENCE.broadcom"

chmod 0755 /usr/libexec/pinniped-os/rpi-esp-sync
systemctl enable pinniped-rpi-esp-sync.service
