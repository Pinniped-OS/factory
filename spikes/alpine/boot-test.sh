#!/usr/bin/env bash
# Boots a disk made by `bootc install to-disk` from the Alpine spike image on
# QEMU's x86_64 q35 machine with OVMF (UEFI), and checks the serial log.
#
#   spikes/alpine/boot-test.sh disk.raw boot.log
#
# Passes when the deployed system reaches a console login on a composefs
# root set up by bootc's initramfs, running Alpine's kernel and Nura's
# systemd. Fails on a kernel panic, an emergency shell, or no login within
# BOOT_TIMEOUT seconds. Uses KVM when the runner has it, TCG otherwise.
set -euo pipefail

DISK="${1:?disk image}"
LOG="${2:-boot.log}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-900}"
CODE="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
VARS_TEMPLATE="${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}"
PRETTY="${EXPECT_PRETTY_NAME:-Pinniped OS Monk (Alpine spike)}"

work="$(mktemp -d)"
cp "${VARS_TEMPLATE}" "${work}/vars.fd"
: > "${LOG}"

accel=(-accel tcg)
if [ -w /dev/kvm ]; then
    accel=(-accel kvm -cpu host)
    echo "Using KVM"
else
    echo "No usable /dev/kvm, using TCG"
fi

qemu-system-x86_64 \
    -machine q35 "${accel[@]}" -smp 2 -m 2048 \
    -drive if=pflash,format=raw,readonly=on,file="${CODE}" \
    -drive if=pflash,format=raw,file="${work}/vars.fd" \
    -drive if=virtio,format=raw,file="${DISK}" \
    -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
    -device virtio-rng-pci \
    -display none -serial "file:${LOG}" -monitor none \
    -no-reboot &
qemu=$!
trap 'kill "${qemu}" 2>/dev/null || true' EXIT

fail() {
    echo "::error::$1"
    echo "--- key lines ---"
    sed 's/\r//' "${LOG}" | grep -a -E 'Linux version|Kernel command line|composefs|bootc|systemd\[1\]: systemd|Welcome to|login:|getty' | cut -c1-400 || true
    echo "--- last lines ---"
    sed 's/\r//' "${LOG}" | tail -n 120
    exit 1
}

deadline=$((SECONDS + BOOT_TIMEOUT))
while ((SECONDS < deadline)); do
    if ! kill -0 "${qemu}" 2>/dev/null; then
        fail "QEMU exited before a login prompt"
    fi
    if grep -a -q -E 'Kernel panic|Entering emergency mode|You are in emergency mode|Failed to start bootc-root-setup' "${LOG}"; then
        sleep 5
        fail "The boot failed"
    fi
    if grep -a -q 'login:' "${LOG}"; then
        break
    fi
    # Once systemd is up, a getty that hasn't printed a prompt within two
    # minutes won't; stop waiting so the log shows why.
    if [ -z "${multi_user_at:-}" ] && grep -a -q 'Reached target .*Multi-User System' "${LOG}"; then
        multi_user_at=${SECONDS}
    fi
    if [ -n "${multi_user_at:-}" ] && ((SECONDS - multi_user_at > 120)); then
        fail "Reached multi-user.target but no login prompt after 120s"
    fi
    sleep 5
done
((SECONDS < deadline)) || fail "No login prompt within ${BOOT_TIMEOUT}s"
sleep 3

# The login prompt alone isn't enough: check it is the bootc deployment of
# this image, on Alpine's kernel and under systemd.
grep -a -q -E 'Kernel command line:.*composefs' "${LOG}" ||
    fail "The kernel wasn't booted with a composefs root from bootc"
grep -a -q -E 'Finished .*bootc-root-setup|bootc setup root' "${LOG}" ||
    fail "bootc's initramfs root setup didn't run"
grep -a -q -F "${PRETTY}" "${LOG}" ||
    fail "systemd didn't report the image's PRETTY_NAME"
grep -a -q -E 'Linux version [^ ]+-lts' "${LOG}" ||
    fail "Alpine's linux-lts kernel didn't boot"

echo "Booted to a login prompt in ${SECONDS}s:"
sed 's/\r//' "${LOG}" | grep -a -E 'Linux version|Kernel command line|bootc-root-setup|systemd\[1\]: systemd [0-9]|Welcome to|login:'
