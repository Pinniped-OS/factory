#!/usr/bin/env bash
# Boots a disk made by install.sh on QEMU's x86_64 q35 machine with OVMF
# (UEFI) and checks, over the serial console, that Android came up on a bootc
# composefs root and that bootc works from inside it.
#
#   spikes/android/boot-test.sh disk.raw [boot.log]
#
# Passes when:
#   - the kernel was booted by systemd-boot with bootc's composefs digest,
#   - Android's init ran both stages and sys.boot_completed is 1,
#   - `bootc status` inside Android names the booted image.
#
# With SWITCH_TO=<image the guest can reach> it then runs `bootc switch`,
# reboots, and checks that the new image is booted, the old one is the
# rollback, and a file written to /data before the switch is still there;
# then `bootc rollback`, another reboot, and the same checks the other way.
# The build host's localhost is 10.0.2.2 in the guest, so a registry on the
# host is 10.0.2.2:5000/pinniped-os/android:<tag>.
#
# GPU=virtio or GPU=virgl gives the guest a virtio GPU; see below.
#
# Uses KVM when the runner has it, TCG otherwise (Android then takes three to
# four minutes to boot).
set -euo pipefail

DISK="${1:?disk image}"
LOG="${2:-boot.log}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-1500}"
SWITCH_TO="${SWITCH_TO:-}"
CODE="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
VARS_TEMPLATE="${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}"

work="$(mktemp -d)"
sock="${work}/serial.sock"
cp "${VARS_TEMPLATE}" "${work}/vars.fd"
: > "${LOG}"

# Android for x86_64 needs SSE4.2 and POPCNT, which QEMU's default TCG CPU
# doesn't have.
accel=(-accel tcg,thread=multi -cpu max)
if [ -w /dev/kvm ]; then
    accel=(-accel kvm -cpu host)
    echo "Using KVM"
else
    echo "No usable /dev/kvm, using TCG"
fi

# QEMU's default VGA card and no window, unless GPU says otherwise:
#   virtio  a virtio GPU as the only display device. For an image built for
#           real hardware, whose initramfs loads a driver for whatever card
#           is there: Cuttlefish's allocator doesn't know the default one's.
#   virgl   the same, rendered by the host's GL. Steller needs this.
display=(-display none)
case "${GPU:-}" in
    virtio) display=(-vga none -device virtio-gpu-pci -display none) ;;
    virgl) display=(-vga none -device virtio-vga-gl -display egl-headless) ;;
esac

qemu-system-x86_64 \
    -machine q35 "${accel[@]}" -smp "$(nproc)" -m 6144 \
    -drive if=pflash,format=raw,readonly=on,file="${CODE}" \
    -drive if=pflash,format=raw,file="${work}/vars.fd" \
    -drive if=virtio,format=raw,file="${DISK}" \
    -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
    -device virtio-rng-pci \
    "${display[@]}" -monitor none \
    -chardev "socket,id=serial,path=${sock},server=on,wait=off,logfile=${LOG}" \
    -serial chardev:serial &
qemu=$!
trap 'kill "${qemu}" 2>/dev/null || true; rm -rf "${work}"' EXIT

clean() { sed 's/\r//' "${LOG}"; }

# True when the serial log, from the Nth kernel boot on (default: all of it),
# has a line matching the pattern. Counts instead of `grep -q`, which would
# close the pipe early and fail the pipeline under pipefail.
logged() {
    [ "$(clean | awk -v n="${2:-0}" '/Linux version/ {b++} b >= n' | grep -a -c -E "$1")" -gt 0 ]
}

fail() {
    echo "::error::$1"
    echo "--- key lines ---"
    clean | grep -a -E 'Linux version|Kernel command line|pinniped-initramfs|init (first|second) stage|Kernel panic|bootc' | cut -c1-300 | tail -n 40 || true
    echo "--- last lines ---"
    clean | tail -n 60 | cut -c1-300
    exit 1
}

# Runs a command in Android's console shell and prints what it wrote. The
# end marker is typed as two quoted halves, so the console's echo of the
# command doesn't match it; the real one carries the exit status.
# Returns 2 when the guest doesn't answer in time.
ask() {
    local cmd="$1" timeout="${2:-120}" tag="${RANDOM}${RANDOM}" start out deadline
    start="$(wc -c < "${LOG}")"
    printf '%s; echo "PIN""DONE-%s-$?"\n' "${cmd}" "${tag}" | socat - "UNIX-CONNECT:${sock}"
    deadline=$((SECONDS + timeout))
    until [ "$(tail -c "+$((start + 1))" "${LOG}" | grep -a -c "PINDONE-${tag}-")" -gt 0 ]; do
        ((SECONDS < deadline)) || return 2
        kill -0 "${qemu}" 2>/dev/null || fail "QEMU exited while running: ${cmd}"
        sleep 2
    done
    out="$(tail -c "+$((start + 1))" "${LOG}" | sed 's/\r//')"
    # Drop the echoed command, kernel log lines and the marker. (0, not 1:
    # the echo is usually the first line.)
    printf '%s\n' "${out}" | sed -e '0,/PIN""DONE/d' -e "/PINDONE-${tag}-/,\$d" | grep -a -v -E '^\[ *[0-9]+\.[0-9]+\]' || true
    [ "$(printf '%s\n' "${out}" | grep -a -o "PINDONE-${tag}-[0-9]*" | tail -n 1)" = "PINDONE-${tag}-0" ]
}

# The same, but no answer is a failed test.
guest() {
    local rc=0
    ask "$@" || rc=$?
    [ "${rc}" != 2 ] || fail "No answer from the guest to: $1"
    return "${rc}"
}

# Waits for the Nth kernel boot in the log to reach a finished Android boot.
# The console shell is asked directly: the kernel rate-limits init's log
# lines, so the log can't say when the console is up.
wait_for_android() {
    local nth="$1" deadline=$((SECONDS + BOOT_TIMEOUT))
    while :; do
        kill -0 "${qemu}" 2>/dev/null || fail "QEMU exited before Android finished booting"
        if logged 'Kernel panic|pinniped-initramfs: FAILED' "${nth}"; then
            fail "The boot failed"
        fi
        if logged 'init: init second stage started' "${nth}" &&
            ask 'test "$(getprop sys.boot_completed)" = 1' 20 > /dev/null; then
            return
        fi
        ((SECONDS < deadline)) || fail "sys.boot_completed wasn't 1 within ${BOOT_TIMEOUT}s"
        sleep 10
    done
}

wait_for_android 1
echo "Android finished booting after ${SECONDS}s"

logged 'Kernel command line:.*composefs\.digest=' ||
    fail "The kernel wasn't booted with a sealed composefs root from bootc"
logged 'pinniped-initramfs: mounted' ||
    fail "The spike's initramfs didn't run bootc's root setup"

# The composefs image is the root itself, or, for stock Android, sits under
# the layer that makes /etc a symlink again and is kept at image-root
# (initramfs/init). Either way it has to be there and the root read-only.
guest 'echo "Android $(getprop ro.build.version.release), kernel $(uname -r)"; grep -c -E "^composefs:.* (/|/usr/lib/pinniped/image-root) overlay ro" /proc/mounts && grep -c -E "^[^ ]+ / overlay ro" /proc/mounts' ||
    fail "The root filesystem isn't a read-only composefs mount"
guest 'ps -A -o NAME | grep -x -E "system_server|surfaceflinger|zygote64|com.android.systemui"' ||
    fail "Android's core processes aren't all running"

# EXPECT_PROP=name=value: a property a layer of the image should have set.
if [ -n "${EXPECT_PROP:-}" ]; then
    guest "test \"\$(getprop ${EXPECT_PROP%%=*})\" = \"${EXPECT_PROP#*=}\"" ||
        fail "${EXPECT_PROP%%=*} isn't ${EXPECT_PROP#*=}"
    echo "${EXPECT_PROP%%=*} is ${EXPECT_PROP#*=}"
fi

status="$(guest 'su 0 /usr/bin/pinniped-bootc status --format humanreadable' 180)" || {
    echo "${status}"
    fail "bootc status failed inside Android"
}
echo "${status}"
grep -q 'Booted image:' <<< "${status}" || fail "bootc status didn't name the booted image"

if [ -n "${SWITCH_TO}" ]; then
    registry="${SWITCH_TO%%/*}"
    guest "su 0 sh -c \"echo '[[registry]]' > /tmp/registry.conf; echo 'location = \\\"${registry}\\\"' >> /tmp/registry.conf; echo 'insecure = true' >> /tmp/registry.conf\"" ||
        fail "Couldn't write the registry configuration"
    guest 'su 0 sh -c "echo before-switch > /data/local/tmp/pinniped-marker"' || fail "Couldn't write to /data"

    echo "Switching to ${SWITCH_TO}"
    guest "su 0 env CONTAINERS_REGISTRIES_CONF=/tmp/registry.conf /usr/bin/pinniped-bootc switch ${SWITCH_TO}" 1500 ||
        fail "bootc switch failed"
    guest 'su 0 /usr/bin/pinniped-bootc status --format humanreadable' 180 | tee "${work}/staged" || fail "bootc status failed after the switch"
    grep -q 'Staged image:' "${work}/staged" || fail "bootc switch didn't stage the new image"

    # Android's init runs bootc's finalize step from its shutdown trigger.
    printf 'su 0 reboot\n' | socat - "UNIX-CONNECT:${sock}"
    wait_for_android 2
    echo "Android finished booting the new image after ${SECONDS}s"

    guest 'su 0 /usr/bin/pinniped-bootc status --format humanreadable' 180 | tee "${work}/after" || fail "bootc status failed after the reboot"
    grep -q "Booted image: ${SWITCH_TO}" "${work}/after" || fail "The new image isn't the booted one"
    grep -q 'Rollback image:' "${work}/after" || fail "The first image isn't kept as the rollback"
    guest 'su 0 cat /data/local/tmp/pinniped-marker' > "${work}/marker" || fail "The file written to /data is gone"
    grep -q before-switch "${work}/marker" || fail "/data didn't survive the switch"
    echo "Switched, rebooted, and /data survived"

    guest 'su 0 /usr/bin/pinniped-bootc rollback' 300 || fail "bootc rollback failed"
    printf 'su 0 reboot\n' | socat - "UNIX-CONNECT:${sock}"
    wait_for_android 3
    echo "Android finished booting the rollback after ${SECONDS}s"

    guest 'su 0 /usr/bin/pinniped-bootc status --format humanreadable' 180 | tee "${work}/rolled" || fail "bootc status failed after the rollback"
    grep -q "Rollback image: ${SWITCH_TO}" "${work}/rolled" || fail "The rollback didn't boot the first image"
    guest 'su 0 cat /data/local/tmp/pinniped-marker' > "${work}/marker" || fail "The file written to /data is gone after the rollback"
    grep -q before-switch "${work}/marker" || fail "/data didn't survive the rollback"
    echo "Rolled back, and /data survived"
fi

echo "Passed in ${SECONDS}s"
