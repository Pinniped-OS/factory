#!/usr/bin/env bash
# Boots a disk made by `bootc install to-disk` from the armhf spike image on
# QEMU's 32-bit arm virt machine with UEFI firmware and 1 GB of RAM like the
# HP TouchPad, and checks the serial log.
#
#   spikes/arm32/boot-test.sh disk.raw boot.log
#
# The firmware is EDK2 (AAVMF32, Debian/Ubuntu's qemu-efi-arm) or U-Boot's
# EFI (qemu_arm/u-boot.bin from u-boot-qemu). EDK2 upstream is winding down
# 32-bit ARM and Debian may drop qemu-efi-arm; U-Boot still supports it, and
# its distro boot finds the ESP's EFI/BOOT/BOOTARM.EFI with nothing typed.
# FIRMWARE picks one:
#
#   auto   (default) EDK2 if its CODE and VARS files are there, else U-Boot
#   edk2   EDK2 only, failing if it is missing
#   uboot  U-Boot only, failing if it is missing
#
# The choice is made on the files alone: a failed EDK2 boot is not retried
# under U-Boot, so a broken image can't hide behind the other firmware. CI
# boots the disk under each firmware it has, as separate steps.
#
# Passes when the kernel says it was started by the chosen firmware and the
# deployed system reaches a console login, as host `pinniped`, on a composefs
# root set up by bootc's initramfs (the kernel command line carries
# composefs.digest= and bootc-root-setup finished). Fails on a kernel panic,
# an emergency shell, a firmware that finds nothing to boot, or no login
# within BOOT_TIMEOUT seconds (TCG is slow). The disk is opened with
# snapshot=on, so a boot never changes it and each boot sees the install.
set -euo pipefail

DISK="${1:?disk image}"
LOG="${2:-boot.log}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-1500}"
POLL="${POLL:-10}"
FIRMWARE="${FIRMWARE:-auto}"
QEMU="${QEMU:-qemu-system-arm}"
CODE="${AAVMF_CODE:-/usr/share/AAVMF/AAVMF32_CODE.fd}"
VARS_TEMPLATE="${AAVMF_VARS:-/usr/share/AAVMF/AAVMF32_VARS.fd}"
UBOOT="${UBOOT_BIN:-/usr/lib/u-boot/qemu_arm/u-boot.bin}"

edk2_present() { [[ -s "${CODE}" && -r "${CODE}" && -s "${VARS_TEMPLATE}" && -r "${VARS_TEMPLATE}" ]]; }
uboot_present() { [[ -s "${UBOOT}" && -r "${UBOOT}" ]]; }

case "${FIRMWARE}" in
    auto)
        if edk2_present; then
            FIRMWARE=edk2
        elif uboot_present; then
            echo "::warning::EDK2 (${CODE}, ${VARS_TEMPLATE}) is missing: booting through U-Boot's EFI instead"
            FIRMWARE=uboot
        else
            echo "::error::No 32-bit ARM UEFI firmware: neither EDK2 (${CODE}) nor U-Boot (${UBOOT})"
            exit 1
        fi
        ;;
    edk2)
        edk2_present || { echo "::error::EDK2 was asked for, but ${CODE} or ${VARS_TEMPLATE} is missing or empty"; exit 1; }
        ;;
    uboot)
        uboot_present || { echo "::error::U-Boot was asked for, but ${UBOOT} is missing or empty"; exit 1; }
        ;;
    *)
        echo "::error::FIRMWARE must be auto, edk2 or uboot, not '${FIRMWARE}'"
        exit 1
        ;;
esac

work="$(mktemp -d)"
case "${FIRMWARE}" in
    edk2)
        cp "${VARS_TEMPLATE}" "${work}/vars.fd"
        firmware_args=(
            -drive "if=pflash,format=raw,readonly=on,file=${CODE}"
            -drive "if=pflash,format=raw,file=${work}/vars.fd"
        )
        # What the kernel's EFI code logs about the firmware that started it.
        vendor='EDK II'
        firmware_name="EDK2 (${CODE})"
        ;;
    uboot)
        firmware_args=(-bios "${UBOOT}")
        vendor='Das U-Boot'
        firmware_name="U-Boot's EFI (${UBOOT})"
        ;;
esac
echo "::notice::Booting ${DISK} with ${firmware_name}"
: > "${LOG}"

"${QEMU}" \
    -machine virt,highmem=off \
    -cpu cortex-a15 -smp 2 -m 1024 \
    "${firmware_args[@]}" \
    -drive if=none,id=hd0,format=raw,snapshot=on,file="${DISK}" \
    -device virtio-blk-device,drive=hd0 \
    -netdev user,id=net0 -device virtio-net-device,netdev=net0 \
    -device virtio-rng-device \
    -display none -serial "file:${LOG}" -monitor none \
    -no-reboot &
qemu=$!
trap 'kill "${qemu}" 2>/dev/null || true; rm -rf "${work}"' EXIT

fail() {
    echo "::error::${1} (firmware: ${firmware_name})"
    echo "--- key lines ---"
    sed 's/\r//' "${LOG}" | grep -a -E 'U-Boot 20|UEFI firmware|BdsDxe|Booting /|efi: EFI v|Linux version|Kernel command line|composefs|bootc|Welcome to|login:' | cut -c1-400 || true
    echo "--- last lines ---"
    tail -n 80 "${LOG}"
    exit 1
}

# Firmware that found nothing to boot: EDK2 drops to its shell or says so,
# U-Boot runs out of boot devices (it then sits at its prompt).
firmware_dead='UEFI Interactive Shell|No bootable option or device was found|No more bootdevs'
os_dead='Kernel panic|Entering emergency mode|You are in emergency mode|Failed to start bootc-root-setup'

deadline=$((SECONDS + BOOT_TIMEOUT))
while ((SECONDS < deadline)); do
    if grep -a -q -E 'login:' "${LOG}"; then
        break
    fi
    if ! kill -0 "${qemu}" 2>/dev/null; then
        fail "QEMU exited before a login prompt"
    fi
    if grep -a -q -E "${firmware_dead}" "${LOG}"; then
        sleep 2
        fail "The firmware found nothing to boot"
    fi
    if grep -a -q -E "${os_dead}" "${LOG}"; then
        sleep 5
        fail "The boot failed"
    fi
    sleep "${POLL}"
done
((SECONDS < deadline)) || fail "No login prompt within ${BOOT_TIMEOUT}s"

# The login prompt alone isn't enough: check which firmware started the
# kernel, and that it is the bootc deployment.
grep -a -q -E "efi: EFI v[0-9.]+ by ${vendor}" "${LOG}" ||
    fail "The kernel doesn't report being started by ${vendor}"
grep -a -q -E 'Kernel command line:.*composefs\.digest=' "${LOG}" ||
    fail "The kernel command line has no composefs.digest= from bootc"
grep -a -q -E 'Finished .*bootc-root-setup' "${LOG}" ||
    fail "bootc-root-setup didn't finish in the initramfs"
grep -a -q 'pinniped login:' "${LOG}" ||
    fail "The login prompt doesn't carry the image's hostname (pinniped)"
grep -a -q 'Pinniped OS Monk forky' "${LOG}" ||
    fail "systemd didn't report the image's PRETTY_NAME"
grep -a -q -E 'Linux version .*armmp' "${LOG}" ||
    fail "The image's armmp kernel didn't boot"

echo "Booted to a login prompt with ${firmware_name} in ${SECONDS}s:"
grep -a -E 'efi: EFI v|Linux version|Kernel command line|bootc-root-setup|Welcome to|login:' "${LOG}" | sed 's/\r//'
