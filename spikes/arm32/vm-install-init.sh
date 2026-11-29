#!/bin/bash
# pid 1 of the installer VM that vm-install.sh boots: brings up the bare
# minimum (pseudo file systems and udev), loads the image's OCI archive into
# container storage and runs `bootc install to-disk` on the disk with serial
# "target", then prints the result and powers off.
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin
# systemd hands over with stdio on /dev/null; talk on the serial console.
exec </dev/console >/dev/console 2>&1
echo "pinniped-install: started as pid $$"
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
    echo "PINNIPED-INSTALL-RESULT: $1"
    sync
    echo o > /proc/sysrq-trigger
    sleep 30
}

run() {
    echo "+ $*"
    "$@" || { rc=$?; echo "failed ($rc): $*"; finish "$rc"; }
}

/usr/lib/systemd/systemd-udevd --daemon
udevadm trigger --action=add
udevadm settle --timeout=120

target=""
for dev in /sys/block/vd*; do
    [ "$(cat "${dev}/serial" 2>/dev/null)" = target ] && target="/dev/${dev##*/}"
done
[ -n "${target}" ] || { echo "No disk with serial 'target'"; ls -l /sys/block; finish 2; }
echo "Target disk: ${target}"
uname -a

run skopeo copy "oci-archive:/oci/image.tar" "containers-storage:${IMAGE}"
rm -f /oci/image.tar
export RUST_LOG=info
run bootc install to-disk --composefs-backend --bootloader systemd \
    --source-imgref "containers-storage:${IMAGE}" \
    --target-imgref "${TARGET_IMGREF}" \
    --filesystem ext4 --wipe "${target}"
run sfdisk -l "${target}"
finish 0
