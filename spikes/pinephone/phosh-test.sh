#!/usr/bin/env bash
# Boots the Phosh test card on QEMU with a virtual screen, keyboard and tablet,
# waits for the card to report that its user is set up and Phosh is running, and
# takes a screenshot. Under a virtual machine the card prints its whole report
# to the console, so a failure explains itself in the log.
# factory#251.
#
#   phosh-test.sh CARD-IMAGE QEMU-ARM64-U-BOOT-BIN [LOG-DIR]
#
# QEMU draws on the CPU through a virtio GPU: this shows the login and session
# setup work, and nothing about the PinePhone's panel, Mali-400 (lima), touch
# or speed.
#
#   TIMEOUT   seconds to wait (default 2400; there is usually no KVM)
set -euo pipefail

card="${1:?usage: phosh-test.sh CARD-IMAGE QEMU-ARM64-U-BOOT-BIN [LOG-DIR]}"
uboot="${2:?usage: phosh-test.sh CARD-IMAGE QEMU-ARM64-U-BOOT-BIN [LOG-DIR]}"
logs="${3:-phosh-test-logs}"
timeout="${TIMEOUT:-2400}"
mkdir -p "${logs}"
logs="$(cd "${logs}" && pwd)"
log="${logs}/console.log"
: > "${log}"

work="$(mktemp -d "${TMPDIR:-/var/tmp}/phosh-test.XXXXXX")"
qemu=""
cleanup() {
    if [[ -n "${qemu}" ]]; then
        kill "${qemu}" 2>/dev/null || true
        wait "${qemu}" 2>/dev/null || true
    fi
    rm -rf "${work}"
}
trap cleanup EXIT

accel=(-accel "tcg,thread=multi")
cpu=cortex-a57
if [[ -w /dev/kvm && "$(uname -m)" == aarch64 ]]; then
    accel=(-accel kvm)
    cpu=host
fi

cp --sparse=always "${card}" "${work}/card.raw"
# 2 GB of memory, the smaller PinePhone's. force-legacy=false: QEMU's virtio-mmio is the
# legacy kind by default, which virtio-gpu and virtio-input silently refuse.
qemu-system-aarch64 \
    -machine virt "${accel[@]}" -cpu "${cpu}" -smp 4 -m 2048 \
    -global virtio-mmio.force-legacy=false \
    -bios "${uboot}" \
    -drive if=none,id=card,format=raw,file="${work}/card.raw" \
    -device virtio-blk-device,drive=card \
    -device virtio-gpu-device,xres=720,yres=1440 \
    -device virtio-keyboard-device -device virtio-tablet-device \
    -nic none -display none -serial "file:${log}" \
    -monitor "unix:${work}/monitor,server=on,wait=off" \
    -no-reboot &
qemu=$!

screenshot() {
    python3 -I - "${work}/monitor" "${logs}/screen.png" <<'PY' || echo "no screenshot" >&2
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
s.sendall(f"screendump {sys.argv[2]} -f png\n".encode())
time.sleep(20)
PY
}

result=""
start=${SECONDS}
while [[ -z "${result}" ]]; do
    if grep -a -q 'pinephone-phosh: shell running' "${log}"; then
        result=ok
    elif grep -a -q 'pinephone-phosh: shell did not start' "${log}"; then
        result="the card reported that Phosh did not start"
        sleep 30
    elif ! kill -0 "${qemu}" 2>/dev/null; then
        result="QEMU exited"
    elif ((SECONDS - start > timeout)); then
        result="timed out after ${timeout}s"
    else
        sleep 10
    fi
done

# Give the shell a moment to draw.
[[ "${result}" != ok ]] || sleep 60
# The hardware dump runs 90 s after boot and, here, only dumps (not an A64).
if [[ "${result}" == ok ]]; then
    for ((i = 0; i < 60; i++)); do
        grep -a -q 'pinephone-shotgun: done' "${log}" && break
        sleep 10
    done
    grep -a 'pinephone-shotgun' "${log}" | tail -n 5 || true
    grep -a -q 'pinephone-shotgun: done' "${log}" || result="the hardware dump did not finish"
fi
if kill -0 "${qemu}" 2>/dev/null; then screenshot; fi
grep -a 'pinephone-phosh:' "${log}" || true
if [[ "${result}" == ok ]] && ! grep -a -q 'pinephone-phosh: user ready' "${log}"; then
    result="the test user was not set up"
fi
if [[ "${result}" == ok ]] && ! grep -a -q 'pinephone-phosh: usb ssh listening' "${log}"; then
    result="sshd was not listening on the USB link's address"
fi
if [[ "${result}" != ok ]]; then
    echo "phosh-test: ${result}; last lines of the console:" >&2
    tr -d '\r' < "${log}" | tail -n 150 | cat -v >&2
    exit 1
fi
echo "ok   Phosh is running (${SECONDS}s)"
