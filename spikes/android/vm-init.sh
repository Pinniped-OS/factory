#!/usr/bin/bash
# PID 1 of the installer VM (install.sh). Runs `bootc install to-disk` from
# the Fedora side of the build onto the second disk, then powers off.
# The serial log ends with "PINNIPED-INSTALL rc=<n>".
export PATH=/usr/bin:/usr/sbin HOME=/root

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mountpoint -q /dev || mount -t devtmpfs devtmpfs /dev
mkdir -p /dev/pts /dev/shm
mount -t devpts devpts /dev/pts
mount -t tmpfs tmpfs /dev/shm
mount -t tmpfs tmpfs /run
mount -t tmpfs tmpfs /tmp
mount -t tmpfs tmpfs /var/tmp

for m in virtio_net vfat loop erofs overlay; do modprobe "${m}"; done
/usr/lib/systemd/systemd-udevd --daemon
udevadm trigger
udevadm settle

# QEMU's user network: the build host's registry is at 10.0.2.2.
ip link set lo up
ip link set eth0 up || ip link set enp0s2 up
dev="$(ip -o link show | awk -F': ' '$2 != "lo" {print $2; exit}')"
ip addr add 10.0.2.15/24 dev "${dev}"
ip route add default via 10.0.2.2

read -r source_imgref target_imgref < /install-args
set -x
bootc install to-disk --composefs-backend --bootloader systemd \
    --source-imgref "${source_imgref}" \
    --target-imgref "${target_imgref}" \
    --filesystem ext4 --generic-image --wipe /dev/vdb
rc=$?
set +x

# What landed on the disk, for the log.
udevadm settle
lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTTYPENAME /dev/vdb
root="$(lsblk -nrpo NAME,FSTYPE /dev/vdb | awk '$2 == "ext4" {print $1; exit}')"
esp="$(lsblk -nrpo NAME,FSTYPE /dev/vdb | awk '$2 == "vfat" {print $1; exit}')"
mkdir -p /run/inspect/root /run/inspect/esp
if mount -o ro "${root}" /run/inspect/root; then
    find /run/inspect/root -maxdepth 4 -not -path '/run/inspect/root/composefs/objects/*' | sort | head -n 60
    cat /run/inspect/root/composefs/meta.json
    echo
fi
if mount -o ro "${esp}" /run/inspect/esp; then
    find /run/inspect/esp | sort
    for f in /run/inspect/esp/loader/entries/*.conf /run/inspect/esp/loader/loader.conf; do
        echo "--- ${f}"
        cat "${f}"
    done
fi
umount /run/inspect/root /run/inspect/esp 2>/dev/null
sync
echo "PINNIPED-INSTALL rc=${rc}"
echo o > /proc/sysrq-trigger
sleep 60
