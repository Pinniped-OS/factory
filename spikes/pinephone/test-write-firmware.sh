#!/usr/bin/env bash
# Tests write-firmware.sh on synthetic disks and a synthetic firmware blob: no
# image, no root, no network. Each case says what the script must do; a case
# that does the opposite fails the run. factory#250.
#
#   test-write-firmware.sh
#
# Needs sfdisk, jq, mkfs.fat (dosfstools), dd, cmp.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/write-firmware.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
cd "${work}"

failures=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1" >&2; failures=$((failures + 1)); }
expect_ok()   { local n="$1"; shift; if "$@" >"${work}/out.log" 2>&1; then pass "${n}"; else fail "${n}: failed, expected success"; sed 's/^/     /' "${work}/out.log" >&2; fi; }
expect_fail() { local n="$1"; shift; if "$@" >"${work}/out.log" 2>&1; then fail "${n}: succeeded, expected failure"; else pass "${n}"; fi; }

# A firmware blob: eGON.BT0 magic at offset 4, then data. 512 KiB fits easily
# in the 896 KiB between 128 KiB and the first partition at 1 MiB.
fw=fw.bin
head -c 524288 /dev/urandom > "${fw}"
printf 'eGON.BT0' | dd of="${fw}" bs=1 seek=4 conv=notrunc status=none  # hw-lint: allow a scratch file made by this test

# A bootc-like disk: GPT, 512 MiB ESP, 510 MiB boot, root. $2 moves the first
# usable LBA (and with it the first partition) to make a disk too tight.
mkdisk() {
    local name="$1" first="${2:-}"
    truncate -s 3G "${name}"
    {
        echo "label: gpt"
        [[ -z "${first}" ]] || echo "first-lba: ${first}"
        [[ -z "${first}" ]] || echo "start=${first}, size=512MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=\"EFI-SYSTEM\""
        [[ -n "${first}" ]] || echo "size=512MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=\"EFI-SYSTEM\""
        echo "size=510MiB, name=\"boot\""
        echo "type=B921B045-1DF0-41C3-AF44-4C6F280D3FAE, name=\"root\""
    } | sfdisk --wipe=always -q "${name}"
    # Something in the first partition, so that the script's "first partition
    # unchanged" check has data to compare.
    head -c 1000000 /dev/urandom | dd of="${name}" bs=1M seek=100 conv=notrunc status=none  # hw-lint: allow a scratch file made by this test
}

mkdisk good.raw
expect_ok   "writes the firmware into a bootc-like disk" "${script}" good.raw "${fw}"
if cmp -s -n "$(stat -c %s "${fw}")" "${fw}" <(dd if=good.raw bs=512 skip=256 status=none); then
    pass "the firmware is at sector 256 (128 KiB)"
else
    fail "the firmware is not at sector 256"
fi
expect_ok   "a second run is a no-op" "${script}" good.raw "${fw}"
expect_ok   "--check passes on a written disk" "${script}" --check good.raw "${fw}"
if sfdisk --verify good.raw >/dev/null 2>&1; then pass "the GPT is still valid"; else fail "the GPT is damaged"; fi

mkdisk fresh.raw
expect_fail "--check fails on a disk without the firmware" "${script}" --check fresh.raw "${fw}"

mkdisk tight.raw 1000
expect_fail "refuses a first partition that starts too close" "${script}" tight.raw "${fw}"

mkdisk dirty.raw
printf x | dd of=dirty.raw bs=1 seek=$((200 * 512)) conv=notrunc status=none
expect_fail "refuses a non-empty gap before 128 KiB" "${script}" dirty.raw "${fw}"

mkdisk other.raw
printf y | dd of=other.raw bs=1 seek=$((256 * 512 + 5)) conv=notrunc status=none
expect_fail "refuses different data at 128 KiB" "${script}" other.raw "${fw}"

head -c 1000 /dev/urandom > bad.bin
expect_fail "refuses a blob without the eGON.BT0 magic" "${script}" fresh.raw bad.bin

truncate -s 1G mbr.raw
printf 'label: dos\nstart=2048, size=100MiB\n' | sfdisk -q mbr.raw
expect_fail "refuses an MBR disk" "${script}" mbr.raw "${fw}"

head -c 1048576 /dev/zero > big.bin
printf 'eGON.BT0' | dd of=big.bin bs=1 seek=4 conv=notrunc status=none
expect_fail "refuses a 1 MiB firmware that would run into the first partition" "${script}" fresh.raw big.bin

((failures == 0)) || { echo "${failures} case(s) failed" >&2; exit 1; }
echo "all cases passed"
