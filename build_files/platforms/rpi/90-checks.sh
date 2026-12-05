#!/usr/bin/env bash
set -euo pipefail

fail() { echo "rpi check failed: $*" >&2; exit 1; }
payload=/usr/lib/pinniped-rpi/firmware
for file in config.txt start4.elf fixup4.dat bcm2711-rpi-4-b.dtb bcm2712-rpi-5-b.dtb \
    overlays/README overlays/upstream-pi4.dtbo rpi-u-boot.bin LICENCE.broadcom; do
    [[ -s "${payload}/${file}" ]] || fail "missing ${payload}/${file}"
done
grep -qx 'kernel=rpi-u-boot.bin' "${payload}/config.txt" || fail "config.txt does not select U-Boot"
[[ -s /usr/share/uboot/rpi_arm64/u-boot.bin ]] || fail "missing Fedora U-Boot"
[[ -x /usr/libexec/pinniped-os/rpi-esp-sync ]] || fail "ESP sync script is missing"
systemctl is-enabled --quiet pinniped-rpi-esp-sync.service || fail "ESP sync service is not enabled"
echo "rpi checks passed"
