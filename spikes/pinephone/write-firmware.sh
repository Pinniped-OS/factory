#!/usr/bin/env bash
# Puts Fedora's PinePhone U-Boot on a bootc disk image (or a microSD card)
# at 128 KiB, in the gap before the first partition, and checks that the GPT
# and the ESP are untouched. factory#250.
#
#   write-firmware.sh [--check] DISK U-BOOT-BIN
#
#   DISK       a raw disk image from `bootc install to-disk`, or a block device
#              (a block device needs ALLOW_BLOCK_DEVICE=1 and no mounted
#              partitions)
#   U-BOOT-BIN u-boot-sunxi-with-spl.bin from Fedora's uboot-images-armv8
#              (/usr/share/uboot/pinephone/)
#   --check    write nothing: only check that the firmware is already in place
#              and the layout is sound (for an image written earlier)
#
# Why 128 KiB: the Allwinner boot ROM looks for the SPL at 8 KiB first, where
# a GPT's partition entries live, and on every ARM64 SoC also at 128 KiB, past
# the GPT (U-Boot doc/board/allwinner/sunxi.rst). That the A64 does so has not
# been seen on a PinePhone yet (factory#251).
#
# What it checks, before writing and again after:
#   - the disk has a GPT with 512-byte sectors and at least one partition;
#   - the firmware starts with the boot ROM's `eGON.BT0` magic;
#   - the firmware, written at 128 KiB, ends before the first partition starts;
#   - the sectors from the end of the GPT up to the first partition are empty
#     (or already hold this same firmware);
#   - afterwards: the firmware reads back identical, the partition table
#     (`sfdisk --dump`), the protective MBR and primary GPT (first 34 sectors)
#     and the first partition (the ESP) hash the same as before, and
#     `sfdisk --verify` is clean.
set -euo pipefail

SECTOR=512
FW_SECTOR=256              # 128 KiB
GPT_SECTORS=34             # protective MBR, GPT header and 128 entries

die() { echo "write-firmware: $*" >&2; exit 1; }

mode="write"
if [[ "${1:-}" == --check ]]; then
    mode=check
    shift
fi
[[ $# -eq 2 ]] || die "usage: write-firmware.sh [--check] DISK U-BOOT-BIN"
disk="$1"
fw="$2"

for tool in sfdisk jq dd cmp sha256sum stat; do
    command -v "${tool}" >/dev/null || die "${tool} is required"
done
[[ -f "${fw}" && -s "${fw}" ]] || die "${fw} is not a non-empty file"
if [[ -b "${disk}" ]]; then
    [[ "${ALLOW_BLOCK_DEVICE:-}" == 1 ]] || die "${disk} is a block device; set ALLOW_BLOCK_DEVICE=1 to write to it"
    if [[ -n "$(lsblk -nro MOUNTPOINTS "${disk}" 2>/dev/null | tr -d '[:space:]')" ]]; then
        die "${disk} has mounted partitions"
    fi
elif [[ ! -f "${disk}" ]]; then
    die "${disk} is neither a file nor a block device"
fi

fw_size="$(stat -c %s "${fw}")"
fw_off=$((FW_SECTOR * SECTOR))
fw_end=$((fw_off + fw_size))

# bytes OFFSET LENGTH: that range of the disk on stdout.
bytes() { dd if="${disk}" bs=1M iflag=skip_bytes,count_bytes skip="$1" count="$2" status=none; }
zeros() { # OFFSET LENGTH: the range is all zeros
    (($2 == 0)) || bytes "$1" "$2" | cmp -s -n "$2" - /dev/zero
}

# The firmware must be a boot ROM image: `eGON.BT0` at offset 4.
magic="$(dd if="${fw}" bs=1 skip=4 count=8 status=none | tr -d '\0')"
[[ "${magic}" == eGON.BT0 ]] || die "${fw} does not start with the eGON.BT0 boot ROM header"

table() { sfdisk --json "${disk}"; }
json="$(table)" || die "sfdisk could not read ${disk}"
[[ "$(jq -r .partitiontable.label <<<"${json}")" == gpt ]] || die "${disk} has no GPT"
[[ "$(jq -r '.partitiontable.sectorsize // 512' <<<"${json}")" == "${SECTOR}" ]] || die "${disk} does not have ${SECTOR}-byte sectors"
nparts="$(jq '.partitiontable.partitions | length' <<<"${json}")"
((nparts > 0)) || die "${disk} has no partitions"
first="$(jq '[.partitiontable.partitions[].start] | min' <<<"${json}")"
first_size="$(jq --argjson s "${first}" '.partitiontable.partitions[] | select(.start == $s) | .size' <<<"${json}")"
first_off=$((first * SECTOR))

if ((fw_end > first_off)); then
    die "the firmware (${fw_size} bytes at 128 KiB, ending at ${fw_end}) does not fit before the first partition, which starts at ${first_off}"
fi
spare=$((first_off - fw_end))

# Nothing but the firmware may live between the GPT and the first partition.
zeros $((GPT_SECTORS * SECTOR)) $((fw_off - GPT_SECTORS * SECTOR)) || die "sectors ${GPT_SECTORS}-$((FW_SECTOR - 1)) are not empty"
zeros "${fw_end}" "${spare}" || die "the space between the firmware and the first partition is not empty"
present=0
if bytes "${fw_off}" "${fw_size}" | cmp -s - "${fw}"; then
    present=1
elif ! zeros "${fw_off}" "${fw_size}"; then
    die "something else is at 128 KiB"
fi

snapshot() { # prints the hashes that must not change
    echo "gpt $(bytes 0 $((GPT_SECTORS * SECTOR)) | sha256sum | cut -d' ' -f1)"
    echo "esp $(bytes "${first_off}" $((first_size * SECTOR)) | sha256sum | cut -d' ' -f1)"
    echo "table $(sfdisk --dump "${disk}" | sha256sum | cut -d' ' -f1)"
}
before="$(snapshot)"

if [[ "${mode}" == check ]]; then
    ((present)) || die "--check: the firmware is not at 128 KiB in ${disk}"
else
    if ((present)); then
        echo "The firmware is already at 128 KiB; leaving it"
    else
        dd if="${fw}" of="${disk}" bs="${SECTOR}" seek="${FW_SECTOR}" conv=notrunc,fsync status=none  # hw-lint: allow an image file, or a card the user named with ALLOW_BLOCK_DEVICE=1
    fi
fi

# After: the same checks on what is really on the disk.
bytes "${fw_off}" "${fw_size}" | cmp -s - "${fw}" || die "the firmware does not read back identical"
after="$(snapshot)"
[[ "${before}" == "${after}" ]] || { diff <(echo "${before}") <(echo "${after}") >&2 || true; die "the GPT or the ESP changed"; }
out="$(sfdisk --verify "${disk}" 2>&1)" || die "sfdisk --verify failed: ${out}"

echo "OK ${disk}"
echo "  firmware   ${fw_size} bytes at 128 KiB (sector ${FW_SECTOR}), ends at byte ${fw_end}"
echo "  first part ${first_off} bytes (sector ${first}), ${spare} bytes to spare"
echo "  unchanged  $(sed -n '1p;2p' <<<"${after}" | cut -d' ' -f1 | paste -sd, -) hashes and the sfdisk dump"
echo "  sha256     $(sha256sum "${fw}" | cut -d' ' -f1)"
