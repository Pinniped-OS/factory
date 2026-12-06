#!/usr/bin/env bash
# Boots a disk made by `bootc install to-disk` from the armhf spike image on
# QEMU's 32-bit arm virt machine, with EDK2 (AAVMF32) as UEFI firmware and
# 1 GB of RAM like the HP TouchPad, and checks the serial log.
#
#   spikes/arm32/boot-test.sh disk.raw boot.log
#
# Passes when the deployed system reaches a console login, as host
# `pinniped`, on a composefs root set up by bootc's initramfs (the kernel
# command line carries composefs.digest= and bootc-root-setup finished). Fails on a kernel panic, an emergency
# shell, or no login within BOOT_TIMEOUT seconds (TCG is slow).
set -euo pipefail

DISK="${1:?disk image}"
LOG="${2:-boot.log}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-1500}"
CODE="${AAVMF_CODE:-/usr/share/AAVMF/AAVMF32_CODE.fd}"
VARS_TEMPLATE="${AAVMF_VARS:-/usr/share/AAVMF/AAVMF32_VARS.fd}"

work="$(mktemp -d)"
cp "${VARS_TEMPLATE}" "${work}/vars.fd"
: > "${LOG}"

qemu-system-arm \
    -machine virt,highmem=off \
    -cpu cortex-a15 -smp 2 -m 1024 \
    -drive if=pflash,format=raw,readonly=on,file="${CODE}" \
    -drive if=pflash,format=raw,file="${work}/vars.fd" \
    -drive if=none,id=hd0,format=raw,file="${DISK}" \
    -device virtio-blk-device,drive=hd0 \
    -netdev user,id=net0 -device virtio-net-device,netdev=net0 \
    -device virtio-rng-device \
    -display none -serial "file:${LOG}" -monitor none \
    -no-reboot &
qemu=$!
trap 'kill "${qemu}" 2>/dev/null || true' EXIT

fail() {
    echo "::error::$1"
    echo "--- key lines ---"
    sed 's/\r//' "${LOG}" | grep -a -E 'Linux version|Kernel command line|composefs|bootc|Welcome to|login:' | cut -c1-400 || true
    echo "--- last lines ---"
    tail -n 80 "${LOG}"
    exit 1
}

deadline=$((SECONDS + BOOT_TIMEOUT))
while ((SECONDS < deadline)); do
    if ! kill -0 "${qemu}" 2>/dev/null; then
        fail "QEMU exited before a login prompt"
    fi
    if grep -q -E 'Kernel panic|Entering emergency mode|You are in emergency mode|Failed to start bootc-root-setup' "${LOG}"; then
        sleep 5
        fail "The boot failed"
    fi
    if grep -q -E '(^|[^a-z])login: ?$|login:' "${LOG}"; then
        break
    fi
    sleep 10
done
((SECONDS < deadline)) || fail "No login prompt within ${BOOT_TIMEOUT}s"

# The login prompt alone isn't enough: check it is the bootc deployment.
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

echo "Booted to a login prompt in ${SECONDS}s:"
grep -a -E 'Linux version|Kernel command line|bootc-root-setup|Welcome to|login:' "${LOG}" | sed 's/\r//'
