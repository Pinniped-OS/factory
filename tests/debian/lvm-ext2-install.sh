#!/usr/bin/env bash
# bootc's composefs backend on the TouchPad's layout: an ext2 boot partition
# and a root on an LVM logical volume (factory#258). Under QEMU's 32-bit ARM
# `virt` machine (TCG, so slow), with the Debian-lane image's own armhf kernel.
#
#   ROOTFS_TAR=monk-forky.tar DEBS_DIR=debs tests/debian/lvm-ext2-install.sh out/
#
# Needs qemu-system-arm, mke2fs, debugfs, tar and dpkg-deb (Fedora's
# qemu-system-arm-core, e2fsprogs, tar and dpkg), and run as root in a
# throwaway container so that tar and mke2fs -d keep numeric owners.
#
#   ROOTFS_TAR  `podman export` of the image: the installer VM's root
#   DEBS_DIR    armhf .deb files for lvm2 and what it needs (the image has none)
#
# Two phases:
#
#   install  boots the image's kernel with the image as its root. The guest
#            (lvm-ext2-install-init.sh) builds an lvm-capable initramfs, lays
#            out the disk, and runs `bootc install to-filesystem` three ways.
#   boot     boots the installed disk with -kernel and -initrd, with the
#            options line bootc wrote, once with the lvm initramfs and once
#            with the image's stock one. This stands in for lk2nd, which runs
#            only on Qualcomm hardware: lk2nd would load the same files.
#
# Output: OUT/install.log, OUT/boot-lvm.log, OUT/boot-stock.log.
set -euo pipefail

OUT="${1:?output directory}"
ROOTFS_TAR="${ROOTFS_TAR:?ROOTFS_TAR is the podman export of the image}"
DEBS_DIR="${DEBS_DIR:?DEBS_DIR holds the armhf lvm2 deb files}"
INSTALL_TIMEOUT="${INSTALL_TIMEOUT:-5400}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-900}"
QEMU="${QEMU:-qemu-system-arm}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VG=pinniped LV=root

mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd)"
work="$(mktemp -d "${OUT}/work.XXXXXX")"
trap 'rm -rf "${work}"' EXIT
# shellcheck disable=SC2054 # commas are QEMU option syntax
machine=(-machine virt,highmem=off -cpu cortex-a15 -smp 4 -m 2048)

keep="${OUT}/disk"
if [[ -z "${BOOT_ONLY:-}" ]]; then
    echo "Unpacking the image as the installer root"
    mkdir "${work}/root"
    tar -C "${work}/root" --numeric-owner -xpf "${ROOTFS_TAR}" --exclude='./dev/*'
    for deb in "${DEBS_DIR}"/*.deb; do dpkg-deb -x "${deb}" "${work}/root"; done
    kver="$(find "${work}/root/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)"
    cp "${work}/root/usr/lib/modules/${kver}/vmlinuz" "${work}/vmlinuz"
    cp "${work}/root/usr/lib/modules/${kver}/initramfs.img" "${work}/initramfs.img"
    install -m 0755 "${here}/lvm-ext2-install-init.sh" "${work}/root/pinniped-install"
    printf 'KVER=%q\nVG=%q\nLV=%q\n' "${kver}" "${VG}" "${LV}" > "${work}/root/pinniped-install.env"

    size_mb=$(( $(du -sm "${work}/root" | cut -f1) * 2 + 1024 ))
    mke2fs -q -t ext4 -L installer -E root_owner=0:0 -d "${work}/root" "${work}/installer.img" "${size_mb}M"
    rm -rf "${work:?}/root"
    truncate -s 1G "${work}/target.img"
    mke2fs -q -t ext4 -L out "${work}/out.img" 256M

    log="${OUT}/install.log"
    : > "${log}"
    echo "Booting the installer (armhf, kernel ${kver})"
    "${QEMU}" "${machine[@]}" \
        -kernel "${work}/vmlinuz" -initrd "${work}/initramfs.img" \
        -append "root=LABEL=installer rw init=/pinniped-install console=ttyAMA0 panic=-1 rd.timeout=600 loglevel=6" \
        -drive if=none,id=inst,format=raw,file="${work}/installer.img" \
        -device virtio-blk-device,drive=inst,serial=installer \
        -drive if=none,id=tgt,format=raw,file="${work}/target.img" \
        -device virtio-blk-device,drive=tgt,serial=target \
        -drive if=none,id=out,format=raw,file="${work}/out.img" \
        -device virtio-blk-device,drive=out,serial=out \
        -device virtio-rng-device -nic none \
        -display none -serial "file:${log}" -monitor none -no-reboot &
    qemu=$!
    deadline=$((SECONDS + INSTALL_TIMEOUT))
    while kill -0 "${qemu}" 2>/dev/null; do
        if grep -q -E 'Entering emergency mode|Kernel panic' "${log}" || ((SECONDS > deadline)); then
            sleep 5
            echo "Stopping the installer VM"
            kill "${qemu}" 2>/dev/null || true
            break
        fi
        sleep 10
    done
    wait "${qemu}" || echo "QEMU ended with $?"
    sed 's/\r//' "${log}" | grep -a -E '^(\+ |=== |RESULTS|PINNIPED|exit status|Error|failed|---|stock initramfs|lvm initramfs)' || true
    grep -q 'PINNIPED-LVM-RESULT: 0' "${log}" || { echo "::error::the installer VM didn't finish"; exit 1; }

    # Read what the guest left on the out disk.
    for f in entry.conf bootc-vmlinuz bootc-initrd initramfs-lvm.img initramfs-stock.img; do
        debugfs -R "dump /${f} ${work}/${f}" "${work}/out.img" >/dev/null 2>&1 || true
    done
    [[ -s "${work}/entry.conf" ]] || {
        echo "The install into the ESP layout wrote no boot entry: nothing to boot."
        exit 0
    }

    # Keep what the boot step needs, so BOOT_ONLY=1 can rerun it alone.
    mkdir -p "${keep}"
    for f in entry.conf bootc-vmlinuz bootc-initrd initramfs-lvm.img initramfs-stock.img; do
        [[ ! -s "${work}/${f}" ]] || cp "${work}/${f}" "${keep}/${f}"
    done
    cp --sparse=always "${work}/target.img" "${keep}/target.img"
fi
[[ -s "${keep}/entry.conf" ]] || {
    echo "The install into the ESP layout wrote no boot entry: nothing to boot."
    exit 0
}
options="$(sed -n 's/^options[[:space:]]*//p' "${keep}/entry.conf")"
echo "options line from bootc: ${options}"

boot() {
    local name=$1 initrd=$2 pass=$3 blog="${OUT}/boot-${1}.log"
    : > "${blog}"
    "${QEMU}" "${machine[@]}" \
        -kernel "${keep}/bootc-vmlinuz" -initrd "${initrd}" \
        -append "${options} console=ttyAMA0 loglevel=6" \
        -drive if=none,id=hd0,format=raw,snapshot=on,file="${keep}/target.img" \
        -device virtio-blk-device,drive=hd0 -device virtio-rng-device -nic none \
        -display none -serial "file:${blog}" -monitor none -no-reboot &
    local q=$! end=$((SECONDS + BOOT_TIMEOUT)) result=timeout
    while ((SECONDS < end)) && kill -0 "${q}" 2>/dev/null; do
        if grep -a -q -E "${pass}" "${blog}"; then result=reached; break; fi
        if grep -a -q -E 'Timed out waiting for device|Entering emergency mode|You are in emergency mode|Kernel panic|dracut-emergency' "${blog}"; then
            result=failed
            break
        fi
        sleep 5
    done
    sleep 3
    kill "${q}" 2>/dev/null || true
    wait "${q}" 2>/dev/null || true
    echo "boot ${name}: ${result} after ${SECONDS}s total"
    sed 's/\r//' "${blog}" | grep -a -E 'Linux version|Kernel command line|bootc|lvm|device-mapper|Timed out|emergency|Dependency failed|root-setup|Reached target|switch' | cut -c1-300 | head -40
}
boot lvm "${keep}/bootc-initrd" 'Finished .*bootc-root-setup'
boot stock "${keep}/initramfs-stock.img" 'Finished .*bootc-root-setup'
