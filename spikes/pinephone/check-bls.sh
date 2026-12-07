#!/usr/bin/env bash
# Reads the boot entries and the ESP out of an installed disk image (no root,
# no mounting) and reports what U-Boot and the bootloader will see. factory#250.
#
#   check-bls.sh DISK
#
# Fails if:
#   - the ESP has no EFI/BOOT/BOOTAA64.EFI, the path U-Boot's distro boot
#     looks for;
#   - a boot entry has a `devicetree` line: the bootloader would load that
#     file and override the device tree U-Boot picked from the PL6 pin
#     (factory#252);
#   - there is no boot entry with a kernel and an initramfs.
# An `fdtdir` line is recorded but is fine: ostree writes it when the kernel
# ships a dtb/ directory, as Fedora's does, and Fedora's GRUB (blscfg) does
# not read it, nor does U-Boot's EFI path.
set -euo pipefail

disk="${1:?usage: check-bls.sh DISK}"
for tool in sfdisk jq mdir mcopy debugfs; do
    command -v "${tool}" >/dev/null || { echo "check-bls: ${tool} is required" >&2; exit 1; }
done

json="$(sfdisk --json "${disk}")"
esp_type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
esp_off="$(jq -r --arg t "${esp_type}" '.partitiontable.partitions[] | select(.type | ascii_upcase == $t) | .start * 512' <<<"${json}" | head -n 1)"
boot_off="$(jq -r '.partitiontable.partitions[] | select(.name == "boot") | .start * 512' <<<"${json}" | head -n 1)"
[[ -n "${esp_off}" ]] || { echo "check-bls: no ESP in ${disk}" >&2; exit 1; }
[[ -n "${boot_off}" ]] || { echo "check-bls: no partition named boot in ${disk}" >&2; exit 1; }

echo "== ESP"
mdir -/ -b -i "${disk}@@${esp_off}" ::EFI | sort
if ! mdir -b -i "${disk}@@${esp_off}" ::EFI/BOOT | grep -qi 'BOOTAA64\.EFI'; then
    echo "check-bls: the ESP has no EFI/BOOT/BOOTAA64.EFI" >&2
    exit 1
fi

echo "== /boot"
fs="${disk}?offset=${boot_off}"
entries="$(debugfs -R 'ls -p /loader/entries' "${fs}" 2>/dev/null | awk -F/ '$6 ~ /\.conf$/ {print $6}')"
[[ -n "${entries}" ]] || { echo "check-bls: no boot entries in /boot/loader/entries" >&2; exit 1; }
status=0
for e in ${entries}; do
    echo "--- ${e}"
    conf="$(debugfs -R "cat /loader/entries/${e}" "${fs}" 2>/dev/null)"
    echo "${conf}"
    grep -q '^linux ' <<<"${conf}" || { echo "check-bls: ${e} has no linux line" >&2; status=1; }
    grep -q '^initrd ' <<<"${conf}" || { echo "check-bls: ${e} has no initrd line" >&2; status=1; }
    if grep -q '^devicetree ' <<<"${conf}"; then
        echo "check-bls: ${e} has a devicetree line; it would override U-Boot's device tree" >&2
        status=1
    fi
done
exit "${status}"
