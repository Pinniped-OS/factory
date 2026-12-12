#!/usr/bin/env bash
# Tests check-bls.sh on a synthetic disk laid out like bootc's (ESP, then an
# ext4 root with /boot on it and ostree's loader -> loader.1 symlink): a clean
# entry passes, a `devicetree` line, a missing ESP binary and a missing
# initrd line each fail. No image, no root. factory#250.
#
#   test-check-bls.sh
#
# Needs sfdisk, jq, mke2fs and debugfs (e2fsprogs), mtools, mkfs.fat.
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-bls.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
cd "${work}"

failures=0
# mkdisk NAME ENTRY-EXTRA-LINES WITH-ESP-BINARY INITRD-LINE
mkdisk() {
    local name="$1" extra="$2" binary="$3" initrd="$4"
    rm -rf root esp
    mkdir -p root/boot/loader.1/entries esp/EFI/BOOT
    ln -s loader.1 root/boot/loader
    {
        printf 'title Test\nversion 1\nlinux /ostree/a/vmlinuz\n'
        [[ "${initrd}" == no ]] || printf 'initrd /ostree/a/initramfs\n'
        printf 'options root=UUID=1\n'
        [[ -z "${extra}" ]] || printf '%s\n' "${extra}"
    } > root/boot/loader.1/entries/ostree-1.conf
    [[ "${binary}" == no ]] || echo x > esp/EFI/BOOT/BOOTAA64.EFI
    [[ "${binary}" != no ]] || echo x > esp/EFI/BOOT/other.efi
    mke2fs -q -t ext4 -d root root.img 100M
    truncate -s 300M esp.img
    mkfs.fat -F32 esp.img >/dev/null
    mcopy -s -i esp.img esp/EFI ::
    truncate -s 500M "${name}"
    printf 'label: gpt\nstart=2048, size=300M, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI-SYSTEM"\ntype=B921B045-1DF0-41C3-AF44-4C6F280D3FAE, name="root"\n' | sfdisk -q "${name}"
    dd if=esp.img of="${name}" bs=512 seek=2048 conv=notrunc status=none  # hw-lint: allow a scratch image file made by this test
    dd if=root.img of="${name}" bs=512 seek=$((2048 + 614400)) conv=notrunc status=none  # hw-lint: allow a scratch image file made by this test
}

check() { # name expect(ok|fail) disk
    local rc=0
    "${script}" "$3" >"${work}/out.log" 2>&1 || rc=$?
    if { [[ "$2" == ok ]] && ((rc == 0)); } || { [[ "$2" == fail ]] && ((rc != 0)); }; then
        echo "ok   $1"
    else
        echo "FAIL $1 (exit ${rc}, expected $2)" >&2
        sed 's/^/     /' "${work}/out.log" >&2
        failures=$((failures + 1))
    fi
}

mkdisk a.raw "" yes yes;                   check "a clean entry passes" ok a.raw
mkdisk b.raw "devicetree /x.dtb" yes yes;  check "a devicetree line fails" fail b.raw
mkdisk c.raw "fdtdir /dtb" yes yes;        check "an fdtdir line passes" ok c.raw
mkdisk d.raw "" no yes;                    check "no BOOTAA64.EFI fails" fail d.raw
mkdisk e.raw "" yes no;                    check "no initrd line fails" fail e.raw

((failures == 0)) || { echo "${failures} case(s) failed" >&2; exit 1; }
echo "all cases passed"
