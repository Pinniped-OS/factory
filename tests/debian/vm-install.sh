#!/usr/bin/env bash
# Installs a Debian-lane image (debian/Containerfile) to a disk with
# `bootc install to-disk`, run inside a QEMU machine of the image's own arch
# rather than on the runner. For armhf that's TCG on x86_64, since QEMU user
# emulation lacks syscalls bootc needs (setns in a multithreaded process,
# the new mount API, the fs-verity ioctl). amd64 and arm64 use KVM when the
# runner has it and TCG otherwise; installing from a VM there too keeps the
# runner's own disks and kernel out of the install.
#
#   sudo ARCH=armhf tests/debian/vm-install.sh localhost/monk:forky out/disk.raw
#
# ARCH is the image's Debian arch: amd64, arm64 or armhf.
#
# The installer VM boots the image's own kernel and initramfs, with the
# image's file system as its root (an ext4 disk labelled "installer") and an
# OCI archive of the image inside it. vm-install-init.sh runs as pid 1 there
# and installs to the second, blank disk.
set -euo pipefail

IMAGE="${1:?image in root container storage}"
DISK="${2:?target disk image}"
ARCH="${ARCH:?ARCH must be amd64, arm64 or armhf}"
TARGET_IMGREF="${TARGET_IMGREF:-ghcr.io/pinniped-os/monk:forky}"
INSTALL_TIMEOUT="${INSTALL_TIMEOUT:-5400}"
DISK_SIZE="${DISK_SIZE:-8G}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "${ARCH}" in
    amd64)
        platform=linux/amd64 qemu=qemu-system-x86_64 console=ttyS0
        machine=(-machine q35 -smp 4 -m 4096)
        disk_device=virtio-blk-pci rng_device=virtio-rng-pci
        ;;
    arm64)
        platform=linux/arm64 qemu=qemu-system-aarch64 console=ttyAMA0
        machine=(-machine virt -smp 4 -m 4096)
        disk_device=virtio-blk-pci rng_device=virtio-rng-pci
        ;;
    armhf)
        platform=linux/arm/v7 qemu=qemu-system-arm console=ttyAMA0
        # shellcheck disable=SC2054 # commas are QEMU's option syntax
        machine=(-machine virt,highmem=off -cpu cortex-a15 -smp 4 -m 2048)
        disk_device=virtio-blk-device rng_device=virtio-rng-device
        ;;
    *)
        echo "ARCH must be amd64, arm64 or armhf, not '${ARCH}'" >&2
        exit 1
        ;;
esac
if [[ "${ARCH}" != armhf ]]; then
    if [[ -r /dev/kvm && -w /dev/kvm ]]; then
        machine+=(-accel kvm -cpu host)
    else
        machine+=(-accel "tcg,thread=multi" -cpu max)
    fi
fi

out="$(dirname "${DISK}")"
work="$(mktemp -d -p "${out}" vm-install.XXXXXX)"
trap 'rm -rf "${work}"' EXIT
log="${out}/install.log"
: > "${log}"

echo "Unpacking ${IMAGE} as the installer's root"
ctr="$(podman create --platform "${platform}" "${IMAGE}" /bin/true)"
mkdir "${work}/root"
podman export "${ctr}" | tar -C "${work}/root" --numeric-owner -xpf -
podman rm "${ctr}" >/dev/null

kver="$(find "${work}/root/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)"
cp "${work}/root/usr/lib/modules/${kver}/vmlinuz" "${work}/vmlinuz"
cp "${work}/root/usr/lib/modules/${kver}/initramfs.img" "${work}/initramfs.img"

mkdir -p "${work}/root/oci"
skopeo copy "containers-storage:${IMAGE}" "oci-archive:${work}/root/oci/image.tar:${IMAGE##*/}"
install -m 0755 "${here}/vm-install-init.sh" "${work}/root/pinniped-install"
printf 'IMAGE=%q\nTARGET_IMGREF=%q\n' "${IMAGE}" "${TARGET_IMGREF}" > "${work}/root/pinniped-install.env"

size_mb=$(( $(du -sm "${work}/root" | cut -f1) * 2 + 4096 ))
mkfs.ext4 -q -L installer -E root_owner=0:0 -d "${work}/root" "${work}/installer.img" "${size_mb}M"
rm -rf "${work:?}/root"

rm -f "${DISK}"
truncate -s "${DISK_SIZE}" "${DISK}"

echo "Booting the installer (${ARCH}, kernel ${kver})"
"${qemu}" \
    "${machine[@]}" \
    -kernel "${work}/vmlinuz" -initrd "${work}/initramfs.img" \
    -append "root=LABEL=installer rw init=/pinniped-install console=${console} panic=-1 rd.timeout=600 loglevel=6 systemd.journald.forward_to_console=1" \
    -drive if=none,id=inst,format=raw,file="${work}/installer.img" \
    -device "${disk_device},drive=inst,serial=installer" \
    -drive if=none,id=tgt,format=raw,file="${DISK}" \
    -device "${disk_device},drive=tgt,serial=target" \
    -device "${rng_device}" -nic none \
    -display none -serial "file:${log}" -monitor none \
    -no-reboot &
qemu=$!

# Stop early on an initrd emergency (it waits at a locked console forever)
# or the overall timeout.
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

sed 's/\r//' "${log}" | grep -v -E '^\s*$' | tail -n 300 || true
grep -q 'PINNIPED-INSTALL-RESULT: 0' "${log}" || {
    echo "::error::bootc install in the installer VM didn't succeed"
    exit 1
}
echo "Installed ${TARGET_IMGREF} to ${DISK}"
