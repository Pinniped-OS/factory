#!/usr/bin/env bash
# Boots the backup card image on QEMU with a stand-in eMMC (a virtio disk with
# the serial "pinephone-fake-emmc") and checks, from the disks afterwards, that
# the card holds a copy matching the stand-in, that the stand-in is unchanged,
# and that a second boot with different contents does not replace the copy.
# factory#251.
#
#   backup-test.sh CARD-IMAGE QEMU-ARM64-U-BOOT-BIN [LOG-DIR]
#
# What this cannot test: the PinePhone itself, its eMMC detection (an MMC
# device and its boot areas), its status light.
#
#   TIMEOUT   seconds per boot (default 1800; there is usually no KVM)
set -euo pipefail

card="${1:?usage: backup-test.sh CARD-IMAGE QEMU-ARM64-U-BOOT-BIN [LOG-DIR]}"
uboot="${2:?usage: backup-test.sh CARD-IMAGE QEMU-ARM64-U-BOOT-BIN [LOG-DIR]}"
logs="${3:-backup-test-logs}"
timeout="${TIMEOUT:-1800}"
mkdir -p "${logs}"

work="$(mktemp -d "${TMPDIR:-/var/tmp}/backup-test.XXXXXX")"
trap 'rm -rf "${work}"' EXIT

accel=(-accel "tcg,thread=multi")
cpu=cortex-a57
if [[ -w /dev/kvm && "$(uname -m)" == aarch64 ]]; then
    accel=(-accel kvm)
    cpu=host
fi

# Bigger than the image, as a real card is.
cp --sparse=always "${card}" "${work}/card.raw"
truncate -s 24G "${work}/card.raw"

# make_emmc FILE SIZE: a partitioned disk with some data at both ends. Mostly
# holes, so a big one costs little on disk.
make_emmc() {
    rm -f "$1"
    truncate -s "$2" "$1"
    printf 'label: dos\nstart=2048, size=200MiB\n' | sfdisk -q "$1"
    head -c 100M /dev/urandom | dd of="$1" bs=1M seek=1 conv=notrunc status=none  # hw-lint: allow a scratch image file made by this test
    head -c 1M /dev/urandom >> "$1"
}

# press_power LOG QEMU-PID: once the copy is under way, press a power key (on a
# virtio keyboard) and show what the QEMU monitor answered.
press_power() {
    while kill -0 "$2" 2>/dev/null; do
        if grep -a -q 'pinephone-backup: copying emmc' "$1"; then
            python3 -I - "${work}/monitor" <<'PY'
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
s.sendall(b"sendkey power\n")
time.sleep(2)
print(s.recv(4096).decode(errors="replace"))
PY
            echo "pressed the power key during the copy"
            return
        fi
        sleep 2
    done
}

boot() { # log-name emmc-file [press-power]
    local rc=0 qemu
    : > "${logs}/$1.log"
    command timeout "${timeout}" qemu-system-aarch64 \
        -machine virt "${accel[@]}" -cpu "${cpu}" -smp 4 -m 2048 \
        -bios "${uboot}" \
        -drive if=none,id=card,format=raw,file="${work}/card.raw" \
        -drive if=none,id=emmc,format=raw,file="$2" \
        -device virtio-blk-device,drive=emmc,serial=pinephone-fake-emmc \
        -device virtio-blk-device,drive=card \
        -global virtio-mmio.force-legacy=false -device virtio-keyboard-device \
        -nic none -display none -serial "file:${logs}/$1.log" \
        -monitor "unix:${work}/monitor,server=on,wait=off" \
        -no-reboot &
    qemu=$!
    [[ -z "${3:-}" ]] || press_power "${logs}/$1.log" "${qemu}"
    wait "${qemu}" || rc=$?
    grep -a 'pinephone-backup:' "${logs}/$1.log" || true
    if ((rc != 0)); then
        echo "QEMU did not power off (exit ${rc}); last lines of the console:" >&2
        tr -d '\r' < "${logs}/$1.log" | tail -n 60 | cat -v >&2
        exit 1
    fi
}

# fetch NAME: copy a result file off the card's root partition.
fetch() {
    local start
    start="$(sfdisk --json "${work}/card.raw" | jq -r '[.partitiontable.partitions[] | select(.name == "root")][0].start')"
    rm -f "${work}/$1"
    debugfs -R "dump /ostree/deploy/default/var/pinephone-backup/$1 ${work}/$1" \
        "${work}/card.raw?offset=$((start * 512))" >/dev/null 2>&1
    [[ -f "${work}/$1" ]] || { echo "backup-test: no $1 on the card" >&2; exit 1; }
}

check_copy() { # expected-sha
    fetch STATUS
    cat "${work}/STATUS"
    grep -q '^OK' "${work}/STATUS" || { fetch log.txt; cat "${work}/log.txt" >&2; exit 1; }
    fetch emmc.img.zst
    local got
    got="$(zstd -q -dc "${work}/emmc.img.zst" | sha256sum | cut -d' ' -f1)"
    [[ "${got}" == "$1" ]] || { echo "backup-test: the copy does not match the stand-in eMMC" >&2; exit 1; }
}

# Bigger than the free space in the image's root partition, as the phone's
# 32 GB eMMC is, so that the copy only fits once the card's root has grown.
make_emmc "${work}/emmc.raw" 7G
first="$(sha256sum "${work}/emmc.raw" | cut -d' ' -f1)"
echo "== first boot"
boot first "${work}/emmc.raw" press-power
check_copy "${first}"
for f in journal.txt dmesg.txt; do
    fetch "${f}"
    cp "${work}/${f}" "${logs}/${f}"
done
if ! grep -a -q 'Power key pressed short' "${logs}/journal.txt"; then
    grep -a -i -E 'input:|system buttons|virtio_input|gpio-keys' "${logs}/journal.txt" >&2 || true
    echo "backup-test: the power key press never arrived, so ignoring it is untested" >&2
    exit 1
fi
echo "ok   a power key press during the copy was ignored"
grep -a -q "pinephone-backup: growing the card's root partition" "${logs}/first.log" \
    || { echo "backup-test: the root partition was not grown, so growing it is untested" >&2; exit 1; }
[[ "$(sha256sum "${work}/emmc.raw" | cut -d' ' -f1)" == "${first}" ]] || { echo "backup-test: the stand-in eMMC was written to" >&2; exit 1; }
echo "ok   the copy matches and the stand-in is unchanged"
for f in log.txt system.txt SHA256SUMS sizes.txt emmc-partition-table.txt emmc-bootloader-offsets.txt dmesg.txt; do
    fetch "${f}"
    cp "${work}/${f}" "${logs}/${f}"
done
cat "${logs}/system.txt"

make_emmc "${work}/emmc2.raw" 1G
echo "== second boot, different eMMC contents"
boot second "${work}/emmc2.raw"
check_copy "${first}"
echo "ok   a second boot kept the first copy"
