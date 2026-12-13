#!/bin/bash
# pid 1 of the installer VM that lvm-ext2-install.sh boots (factory#258). The
# VM's root is the Debian-lane image plus lvm2 (the image has none). It:
#
#   1. regenerates the initramfs with dracut's lvm module, as the image's
#      kernel would need to find an LVM root;
#   2. wraps the kernel and that initramfs in a small bootc source image, so
#      each install takes minutes under TCG, not an hour;
#   3. lays out the target disk the way the TouchPad does (an ext2 boot
#      partition, a root on a logical volume), with and without an ESP, and
#      runs `bootc install to-filesystem --composefs-backend` into each;
#   4. copies what the boot step needs to the "out" disk.
#
# Every step prints "+ command" and its result, so the serial log is the
# record. Nothing here touches a real disk: the disks are QEMU's, found by
# serial number.
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin
# systemd hands over with stdio on /dev/null; talk on the serial console.
exec </dev/console >/dev/console 2>&1
echo "pinniped-lvm: started as pid $$"
# shellcheck disable=SC1091
. /pinniped-install.env

mnt() { mountpoint -q "$3" || { mkdir -p "$3"; mount -t "$1" "$2" "$3"; }; }
mnt proc proc /proc
mnt sysfs sys /sys
mnt devtmpfs dev /dev
mnt devpts devpts /dev/pts
mnt tmpfs shm /dev/shm
mnt tmpfs run /run
mnt tmpfs tmp /tmp
mnt cgroup2 cgroup2 /sys/fs/cgroup
echo 1 > /proc/sys/kernel/sysrq

finish() {
    echo "PINNIPED-LVM-RESULT: $1"
    sync
    echo o > /proc/sysrq-trigger
    sleep 30
}

# Run a command that must work.
run() {
    echo "+ $*"
    "$@" || { rc=$?; echo "failed ($rc): $*"; finish "$rc"; }
}

# Run a command whose failure is an answer, and print its exit status.
try() {
    echo "+ $*"
    "$@"
    rc=$?
    echo "exit status: ${rc}"
    return "${rc}"
}

/usr/lib/systemd/systemd-udevd --daemon
udevadm trigger --action=add
udevadm settle --timeout=120

disk_by_serial() {
    local dev
    for dev in /sys/block/vd*; do
        [ "$(cat "${dev}/serial" 2>/dev/null)" = "$1" ] && echo "/dev/${dev##*/}"
    done
}
target=$(disk_by_serial target)
outdisk=$(disk_by_serial out)
[ -n "${target}" ] && [ -n "${outdisk}" ] || { echo "Missing disks"; ls -l /sys/block; finish 2; }
echo "Target disk: ${target}, out disk: ${outdisk}"
uname -a
run mkdir -p /out
run mount "${outdisk}" /out

# lvm without udev's help: this VM runs udevd, but not the dm rules' cookies.
mkdir -p /etc/lvm /run/lock/lvm
cat > /etc/lvm/lvmlocal.conf <<'EOF'
activation {
    udev_sync = 0
    udev_rules = 0
}
devices {
    obtain_device_list_from_udev = 0
}
EOF
run modprobe dm-mod
lvm version

echo "=== 1. stock initramfs: LVM and device-mapper parts"
stock=/usr/lib/modules/${KVER}/initramfs.img
lsinitrd "${stock}" > /tmp/stock.lst 2>&1
echo "stock initramfs: $(wc -l < /tmp/stock.lst) entries," \
    "$(grep -c -i -E 'lvm|dmsetup|dm-mod' /tmp/stock.lst) mention lvm, dmsetup or dm-mod"

echo "=== 2. initramfs with dracut's lvm module"
# /root is a symlink to /var/roothome, which an image does not ship (bootc
# creates it at install); dracut's base module installs /root.
mkdir -p /var/roothome
run timeout 1500 dracut --force --kver "${KVER}" --add lvm --add-drivers dm-mod /tmp/initramfs-lvm.img
lsinitrd /tmp/initramfs-lvm.img > /tmp/lvm.lst 2>&1
echo "lvm initramfs: $(wc -l < /tmp/lvm.lst) entries"
grep -E 'bin/lvm|dm-mod|dm_mod|lvm_scan|64-lvm|bootc-root-setup' /tmp/lvm.lst | awk '{print $NF}' | head -20
run cp "${stock}" /out/initramfs-stock.img
run cp /tmp/initramfs-lvm.img /out/initramfs-lvm.img
run cp "/usr/lib/modules/${KVER}/vmlinuz" /out/vmlinuz

echo "=== 3. a small bootc source image with the lvm initramfs"
mini=/tmp/mini
run mkdir -p "${mini}/rootfs"/{boot,sysroot,etc,var,home,opt,srv,tmp,proc,sys,dev,run,media,mnt} "${mini}/rootfs/usr/lib/modules/${KVER}" "${mini}/rootfs/usr/lib/ostree" \
    "${mini}/rootfs/usr/lib/systemd/boot/efi" "${mini}/dir"
run cp "/usr/lib/modules/${KVER}/vmlinuz" "${mini}/rootfs/usr/lib/modules/${KVER}/vmlinuz"
run cp /tmp/initramfs-lvm.img "${mini}/rootfs/usr/lib/modules/${KVER}/initramfs.img"
run cp /usr/lib/os-release "${mini}/rootfs/usr/lib/os-release"
run cp /usr/lib/ostree/prepare-root.conf "${mini}/rootfs/usr/lib/ostree/prepare-root.conf"
run cp /usr/lib/systemd/boot/efi/systemd-bootarm.efi "${mini}/rootfs/usr/lib/systemd/boot/efi/"
run tar --numeric-owner --owner=0 --group=0 -C "${mini}/rootfs" -cf "${mini}/layer.tar" .
layer=$(sha256sum "${mini}/layer.tar" | cut -d' ' -f1)
layer_size=$(stat -c %s "${mini}/layer.tar")
printf '{"architecture":"arm","variant":"v7","os":"linux","config":{},"rootfs":{"type":"layers","diff_ids":["sha256:%s"]}}' \
    "${layer}" > "${mini}/config.json"
cfg=$(sha256sum "${mini}/config.json" | cut -d' ' -f1)
cfg_size=$(stat -c %s "${mini}/config.json")
mv "${mini}/layer.tar" "${mini}/dir/${layer}"
mv "${mini}/config.json" "${mini}/dir/${cfg}"
printf '{"schemaVersion":2,"mediaType":"application/vnd.oci.image.manifest.v1+json","config":{"mediaType":"application/vnd.oci.image.config.v1+json","digest":"sha256:%s","size":%s},"layers":[{"mediaType":"application/vnd.oci.image.layer.v1.tar","digest":"sha256:%s","size":%s}]}' \
    "${cfg}" "${cfg_size}" "${layer}" "${layer_size}" > "${mini}/dir/manifest.json"
printf 'Directory Transport Version: 1.1\n' > "${mini}/dir/version"
run skopeo copy "dir:${mini}/dir" containers-storage:localhost/lvm-mini:test
rm -rf "${mini}"

# Lay the target disk out. $1 is "esp" or "noesp". The partitions are
# <esp, 100 MiB>, <ext2 boot, 128 MiB> and <LVM PV, the rest>.
GPT_ESP=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
GPT_LINUX=0FC63DAF-8483-4772-8E79-3D69D8477DE4
GPT_LVM=E6D6D379-F507-44C2-A23C-238F2A3DF928
teardown() {
    umount -R /target/root 2>/dev/null
    vgchange -an "${VG}" >/dev/null 2>&1
    vgremove -ff "${VG}" >/dev/null 2>&1
    dmsetup remove_all 2>/dev/null
}
layout() {
    teardown
    local parts="size=128MiB, type=${GPT_LINUX}, name=boot
type=${GPT_LVM}, name=lvm"
    espdev="" bootdev="${target}1" pvdev="${target}2"
    if [ "$1" = esp ]; then
        parts="size=100MiB, type=${GPT_ESP}, name=esp
${parts}"
        espdev="${target}1" bootdev="${target}2" pvdev="${target}3"
    fi
    printf 'label: gpt\n%s\n' "${parts}" | run sfdisk --quiet --wipe always --wipe-partitions always "${target}"
    udevadm settle --timeout=60
    run pvcreate -q -ff -y "${pvdev}"
    run vgcreate -q "${VG}" "${pvdev}"
    run lvcreate -q -y -W y -n "${LV}" -l 100%FREE "${VG}"
    run vgscan --mknodes
    [ -e "/dev/${VG}/${LV}" ] || { echo "no /dev/${VG}/${LV}"; ls -l /dev/mapper; finish 3; }
    [ -z "${espdev}" ] || run mkfs.vfat -F 32 -n ESP "${espdev}"
    run mkfs.ext2 -q -F -L boot "${bootdev}"
    # verity: the composefs backend wants it on the root, and needs 4 KiB blocks.
    run mkfs.ext4 -q -F -b 4096 -O verity -L root "/dev/${VG}/${LV}"
    run mkdir -p /target/root
    run mount "/dev/${VG}/${LV}" /target/root
    run mkdir -p /target/root/boot
    run mount -t ext2 "${bootdev}" /target/root/boot
    echo "--- layout:"
    lsblk -o NAME,TYPE,FSTYPE,PARTTYPE,SIZE,MOUNTPOINTS "${target}"
}

install() {
    export RUST_LOG=info
    try bootc install to-filesystem --composefs-backend "$@" \
        --source-imgref containers-storage:localhost/lvm-mini:test \
        --target-imgref localhost/lvm-mini:test /target/root
}

echo "=== 4a. ext2 boot, LVM root, no ESP, --bootloader systemd"
layout noesp
install --bootloader systemd
rc_a=$?

echo "=== 4b. ext2 boot, LVM root, no ESP, --bootloader none"
layout noesp
install --bootloader none
rc_b=$?

echo "=== 4c. ESP, ext2 boot, LVM root, --bootloader systemd"
layout esp
install --bootloader systemd
rc_c=$?
echo "RESULTS: noesp-systemd=${rc_a} noesp-none=${rc_b} esp-systemd=${rc_c}"

if [ "${rc_c}" = 0 ]; then
    echo "--- what is on the ext2 /boot and the root's /boot after the install:"
    find /target/root/boot -maxdepth 3 | head -40
    echo "--- the ESP:"
    run mkdir -p /target/esp
    run mount -t vfat -o ro "${espdev}" /target/esp
    find /target/esp -maxdepth 4 | head -60
    for f in /target/esp/loader/entries/*.conf; do
        echo "--- ${f}:"
        cat "${f}"
    done
    cp /target/esp/loader/entries/*.conf /out/entry.conf
    # The kernel and initramfs as bootc copied them, for the boot step.
    d=$(find /target/esp -maxdepth 3 -name 'bootc_composefs-*' | head -1)
    [ -z "${d}" ] || { cp "${d}/vmlinuz" /out/bootc-vmlinuz; cp "${d}/initrd" /out/bootc-initrd; }
    umount /target/esp
fi
sync
umount -R /target/root
vgchange -an "${VG}"
umount /out
finish 0
