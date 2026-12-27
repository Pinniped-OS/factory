#!/usr/bin/env bash
# Installs the Android spike image onto a disk image with `bootc install
# to-disk`, composefs backend and systemd-boot.
#
#   spikes/android/install.sh <installer-image> <source-imgref> out/disk.raw [out/install.log]
#
#   <installer-image>  the Containerfile's `linux` stage, in the local Docker
#                      daemon. bootc runs from it: the Android root has none
#                      of the partitioning and mkfs tools bootc calls.
#   <source-imgref>    the Android image, as the VM reaches it. The build
#                      host's localhost is 10.0.2.2 in the VM, for example
#                      docker://10.0.2.2:5000/pinniped-os/android:spike.
#
# bootc runs inside a QEMU VM on Fedora's kernel, not in a privileged
# container on the build host. The install then doesn't depend on what the
# host's kernel can do (fs-verity, FAT, partitions on loop devices), and the
# files are sealed by the same kernel that will boot them. Without KVM it is
# slow: allow 30 minutes.
set -euo pipefail

installer="${1:?installer image}"
source_imgref="${2:?source image reference}"
disk="${3:?disk image}"
log="${4:-install.log}"
INSTALL_TIMEOUT="${INSTALL_TIMEOUT:-3600}"
TARGET_IMGREF="${TARGET_IMGREF:-ghcr.io/pinniped-os/android:spike}"
DISK_SIZE="${DISK_SIZE:-12G}"

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
# TOOLS_IMAGE: an image for the build host's architecture with bash, e2fsprogs
# and zstd, to prepare the installer's disk with when the installer image is
# for another architecture and would run those under emulation.
tools="${TOOLS_IMAGE:-${installer}}"
trap 'docker run --rm -v "${work}:/work" "${tools}" rm -rf /work/installer.img /work/vmlinuz; rm -rf "${work}"' EXIT

# The installer's root filesystem as an ext4 disk, built inside a container
# from the image's own files, so nothing is unpacked or mounted on the host.
registry="${source_imgref#docker://}"
registry="${registry%%/*}"
install -m 0755 "${here}/vm-init.sh" "${work}/vm-init.sh"
echo "${source_imgref} ${TARGET_IMGREF}" > "${work}/install-args"
cat > "${work}/spike.conf" <<CONF
[[registry]]
location = "${registry}"
insecure = true
CONF
docker run --rm --mount "type=image,source=${installer},target=/src" \
    -v "${work}:/work" "${tools}" bash -ec '
        cp -a /src /stage
        install -m 0755 /work/vm-init.sh /stage/vm-init.sh
        cp /work/install-args /stage/install-args
        install -D -m 0644 /work/spike.conf /stage/etc/containers/registries.conf.d/spike.conf
        [ -f /stage/etc/containers/policy.json ] ||
            echo "{\"default\":[{\"type\":\"insecureAcceptAnything\"}]}" > /stage/etc/containers/policy.json
        cp /stage/usr/lib/modules/*/vmlinuz /work/vmlinuz
        # Fedora compresses its aarch64 kernel inside an EFI stub ("zboot").
        # QEMU loads the kernel itself here and may not know the compression,
        # so hand it what is inside: the header gives its offset and size.
        if [ "$(dd if=/work/vmlinuz bs=1 skip=4 count=4 2>/dev/null)" = zimg ]; then
            off="$(od -An -tu4 -j8 -N4 /work/vmlinuz | tr -d " ")"
            size="$(od -An -tu4 -j12 -N4 /work/vmlinuz | tr -d " ")"
            dd if=/work/vmlinuz iflag=skip_bytes,count_bytes skip="${off}" count="${size}" status=none |
                zstd -d -q -o /work/vmlinuz.raw
            mv /work/vmlinuz.raw /work/vmlinuz
        fi
        mke2fs -q -t ext4 -d /stage /work/installer.img 8G
    '
kernel="${work}/vmlinuz"

rm -f "${disk}"
truncate -s "${DISK_SIZE}" "${disk}"
: > "${log}"

# QEMU's default TCG CPU is a bare x86-64; bootc built from source uses
# instructions it lacks (it dies with SIGILL part way through the pull).
accel=(-accel tcg,thread=multi -cpu max)
if [ -w /dev/kvm ]; then
    accel=(-accel kvm -cpu host)
fi
# ARCH: the image's architecture, when it isn't the build host's. An aarch64
# install on another host is emulated in full and takes several times longer.
qemu=(qemu-system-x86_64 -machine q35)
console=ttyS0
if [ "${ARCH:-$(uname -m)}" = aarch64 ]; then
    qemu=(qemu-system-aarch64 -machine virt)
    console=ttyAMA0
    [ "$(uname -m)" = aarch64 ] || accel=(-accel tcg,thread=multi -cpu max)
fi
timeout "${INSTALL_TIMEOUT}" "${qemu[@]}" \
    "${accel[@]}" -smp "$(nproc)" -m 4096 \
    -kernel "${kernel}" \
    -append "root=/dev/vda rw console=${console} selinux=0 init=/vm-init.sh panic=-1" \
    -drive if=virtio,format=raw,file="${work}/installer.img" \
    -drive if=virtio,format=raw,file="${disk}" \
    -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
    -device virtio-rng-pci \
    -display none -serial "file:${log}" -monitor none -no-reboot || true

sed 's/\r//' "${log}" | sed -n '/bootc install to-disk/,$p' | cut -c1-300
grep -a -q 'PINNIPED-INSTALL rc=0' "${log}" || {
    echo "::error::bootc install did not finish"
    exit 1
}
