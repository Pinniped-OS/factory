#!/usr/bin/env bash
# Boots a disk image under QEMU with U-Boot's `qemu_arm64` build as the
# firmware and checks the flow the PinePhone image relies on: U-Boot's distro
# boot finds the ESP, runs EFI/BOOT/BOOTAA64.EFI, and the bootloader finds
# the BLS entry and shows its menu. factory#250.
#
#   boot-test.sh DISK QEMU-ARM64-U-BOOT-BIN [LOG]
#
# QEMU has no Allwinner A64 model, so this tests the flow (ESP, bootloader,
# BLS), not the board: not the SPL, not the PL6 revision pick, not the
# firmware offset. TCG is used when there is no KVM.
#
#   TIMEOUT   seconds to wait for the menu (default 900)
set -euo pipefail

disk="${1:?usage: boot-test.sh DISK QEMU-ARM64-U-BOOT-BIN [LOG]}"
uboot="${2:?usage: boot-test.sh DISK QEMU-ARM64-U-BOOT-BIN [LOG]}"
log="${3:-boot-test.log}"
timeout="${TIMEOUT:-900}"

: > "${log}"
accel=(-accel tcg)
cpu=cortex-a57
if [[ -w /dev/kvm && "$(uname -m)" == aarch64 ]]; then
    accel=(-accel kvm)
    cpu=host
fi

# A copy: the bootloader may write to the ESP or /boot.
work="$(mktemp -d)"
cp --sparse=always "${disk}" "${work}/disk.raw"

qemu=""
cleanup() {
    if [[ -n "${qemu}" ]] && kill -0 "${qemu}" 2>/dev/null; then
        kill "${qemu}" 2>/dev/null || true
        wait "${qemu}" 2>/dev/null || true
    fi
    rm -rf "${work}"
}
trap cleanup EXIT

qemu-system-aarch64 \
    -machine virt "${accel[@]}" -cpu "${cpu}" -smp 2 -m 2048 \
    -bios "${uboot}" \
    -drive if=none,id=hd0,format=raw,file="${work}/disk.raw" \
    -device virtio-blk-device,drive=hd0 \
    -nic none -display none -monitor none -serial "file:${log}" \
    -no-reboot &
qemu=$!

# What each stage prints. -a: the log has terminal escapes in it.
want=(
    'U-Boot 20'                                                  # firmware started
    'Found EFI removable media binary|Booting /EFI/BOOT/BOOTAA64.EFI|Booting /efi.boot.bootaa64.efi' # distro boot found the ESP binary
    'GNU GRUB'                                                   # the bootloader is running
    'ostree:[0-9]'                                               # ... and it read the BLS entry bootc wrote
)
next=0
start=${SECONDS}
while ((next < ${#want[@]})); do
    if grep -a -q -E "${want[next]}" "${log}"; then
        echo "ok   ${want[next]} (${SECONDS}s)"
        next=$((next + 1))
        continue
    fi
    if ! kill -0 "${qemu}" 2>/dev/null; then
        echo "QEMU exited before: ${want[next]}" >&2
        break
    fi
    if ((SECONDS - start > timeout)); then
        echo "timed out after ${timeout}s waiting for: ${want[next]}" >&2
        break
    fi
    sleep 2
done

echo "--- serial log (last 60 lines)"
tr -d '\r' < "${log}" | tail -n 60 | cat -v
((next == ${#want[@]})) || exit 1
echo "The bootloader menu was reached through U-Boot's EFI"
