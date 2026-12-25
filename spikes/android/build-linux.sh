#!/usr/bin/env bash
# Builds the Linux side of the Android spike image into /out: Fedora's kernel
# and modules, a custom initramfs, bootc with the glibc it needs, and the
# directories bootc expects that an Android root doesn't have. Runs inside the
# image build (spikes/android/Containerfile, stage `linux`).
set -xeuo pipefail

ctx=/ctx
out=/out
kver="$(ls /usr/lib/modules)"

dnf -y install busybox systemd-boot-unsigned cpio attr secilc

# Android has neither glibc nor /usr. Everything from Fedora goes under /usr,
# with the three root symlinks a merged /usr needs, so Fedora binaries run
# unchanged next to bionic: /lib64 for the ELF interpreter, /lib for kmod's
# module path, /sbin for the kernel's /sbin/modprobe upcall. /bin stays
# Android's link to /system/bin.
mkdir -p "${out}/usr/bin" "${out}/usr/lib64" "${out}/usr/lib"
ln -s usr/lib64 "${out}/lib64"
ln -s usr/lib "${out}/lib"
ln -s usr/bin "${out}/sbin"

# Copies a binary and the shared libraries it links to into a root.
copy_bin() {
    local root="$1" bin lib
    shift
    for bin in "$@"; do
        bin="$(command -v "${bin}")"
        install -D -m 0755 "$(readlink -f "${bin}")" "${root}/usr/bin/${bin##*/}"
        ldd "${bin}" | awk '$3 ~ /^\// {print $3} $1 ~ /^\// {print $1}' | while read -r lib; do
            install -D -m 0755 "$(readlink -f "${lib}")" "${root}/usr/lib64/${lib##*/}"
        done
    done
}

# What the booted system gets: bootc, the tools it calls for status, upgrade
# and switch, and kmod so the kernel can load modules on demand.
copy_bin "${out}" bootc skopeo bootctl unshare nsenter findmnt lsblk blkid losetup fsfreeze \
    tune2fs chattr cp kmod mount umount getfattr
ln -s kmod "${out}/usr/bin/modprobe"
# Fedora's kernel calls /usr/sbin/modprobe to load a module on demand.
ln -s bin "${out}/usr/sbin"
install -m 0755 "${ctx}/pinniped-bootc" "${out}/usr/bin/pinniped-bootc"
install -m 0755 "${ctx}/systemctl" "${out}/usr/bin/systemctl"
install -D -m 0644 "${ctx}/pinniped-bootc.rc" "${out}/system/etc/init/pinniped-bootc.rc"
cp -a /usr/lib/bootc "${out}/usr/lib/bootc"
rm -f "${out}/usr/lib/bootc/storage" "${out}/usr/lib/bootc/fedora-bootc-destructive-cleanup"

# The kernel and all of its modules, where bootc looks for them. Fedora's own
# initramfs (dracut and systemd) is replaced below.
mkdir -p "${out}/usr/lib/modules"
cp -a "/usr/lib/modules/${kver}" "${out}/usr/lib/modules/${kver}"
rm -f "${out}/usr/lib/modules/${kver}/initramfs.img"

# systemd-boot's EFI binary: bootc copies it to the ESP at install.
mkdir -p "${out}/usr/lib/systemd/boot"
cp -a /usr/lib/systemd/boot/efi "${out}/usr/lib/systemd/boot/efi"

# bootc reads the image's name from here. Android has no os-release.
cat > "${out}/usr/lib/os-release" <<OSRELEASE
NAME="Pinniped OS"
ID=pinniped-android
ID_LIKE=android
VERSION_ID=14
VERSION="14 (AOSP, spike)"
PRETTY_NAME="Pinniped OS Android (AOSP 14 spike)"
IMAGE_VERSION=${IMAGE_VERSION}
OSRELEASE

# /etc on Android is a link to /system/etc, part of the read-only system
# image. Tell bootc's root setup to leave it in the root mount, not to bind a
# writable copy over it. /var keeps bootc's default: bound from the
# deployment's state, so it survives updates. Android's /data lives there.
install -D -m 0644 "${ctx}/setup-root-conf.toml" "${out}/usr/lib/composefs/setup-root-conf.toml"

# Kernel arguments, including the androidboot.* properties Android's init
# reads. The initramfs also hands them to init as arguments.
install -D -m 0644 "${ctx}/kargs.toml" "${out}/usr/lib/bootc/kargs.d/10-android.toml"

# SELinux. off: the kernel's SELinux is disabled, as on a host without it.
# permissive and enforcing: the kernel's is on, Android's init loads Android's
# policy, and bootc labels the image from Android's file contexts (fix-etc.sh
# lays those out where bootc looks). androidboot.selinux=permissive is
# honoured by userdebug builds only.
case "${SELINUX:-off}" in
    off) selinux_kargs='"selinux=0"' ;;
    permissive) selinux_kargs='"androidboot.selinux=permissive"' ;;
    enforcing) selinux_kargs='' ;;
    *) echo "SELINUX must be off, permissive or enforcing" >&2; exit 1 ;;
esac
echo "kargs = [${selinux_kargs}]" > "${out}/usr/lib/bootc/kargs.d/20-selinux.toml"
install -D -m 0644 "${ctx}/selinux/file_contexts" "${out}/usr/lib/pinniped/selinux/file_contexts"
if [ "${SELINUX:-off}" != off ]; then
    # Android's policy, recompiled from the CIL sources the build ships, the
    # way Android's own build makes precompiled_sepolicy, with the spike's
    # additions: pinniped.cil is what composefs and bootc need, redroid.cil
    # papers over this AOSP build's SELinux stubs.
    android=/android
    vers="$(cat "${android}/vendor/etc/selinux/plat_sepolicy_vers.txt")"
    secilc -m -M true -G -N -c 30 \
        "${android}/system/etc/selinux/plat_sepolicy.cil" \
        "${android}/system/etc/selinux/mapping/${vers}.cil" \
        "${android}/vendor/etc/selinux/plat_pub_versioned.cil" \
        "${android}/vendor/etc/selinux/vendor_sepolicy.cil" \
        "${ctx}/selinux/pinniped.cil" "${ctx}/selinux/redroid.cil" \
        -o "${out}/usr/lib/pinniped/selinux/policy.30" -f /dev/null
fi

# The containers policy skopeo insists on. /etc is /system/etc here. The spike
# accepts any image; a real seal would carry the factory's signature policy
# (build_files/signing.sh).
mkdir -p "${out}/system/etc/containers"
echo '{"default":[{"type":"insecureAcceptAnything"}]}' > "${out}/system/etc/containers/policy.json"

# Mount points bootc and its tools need that an Android root doesn't have.
# (Android already has /data, /cache, /metadata and /mnt.)
mkdir -p "${out}/var" "${out}/run" "${out}/tmp" "${out}/sysroot" "${out}/boot"

# --- the initramfs ------------------------------------------------------------
# BusyBox for the shell, kmod for Fedora's compressed modules, blkid to find
# the root partition, udev for the one pass described in initramfs/init, and
# bootc's own root setup program. No dracut, and systemd is never PID 1.
ird="$(mktemp -d)"
mkdir -p "${ird}"/{bin,dev,proc,sys,run,tmp,sysroot,etc,usr/bin,usr/lib64,usr/lib/bootc,usr/lib/composefs}
ln -s usr/lib64 "${ird}/lib64"
ln -s usr/lib "${ird}/lib"
install -m 0755 "$(command -v busybox)" "${ird}/bin/busybox"
for applet in sh seq mount umount mkdir cat echo sleep findfs switch_root ip ls ln grep sed dmesg basename dirname dd; do
    ln -s busybox "${ird}/bin/${applet}"
done
copy_bin "${ird}" kmod blkid udevadm
# udev, run once over the block devices (see initramfs/init).
mkdir -p "${ird}/usr/lib/systemd" "${ird}/usr/lib/udev/rules.d"
ln -s ../../bin/udevadm "${ird}/usr/lib/systemd/systemd-udevd"
cp /usr/lib/udev/rules.d/60-block.rules /usr/lib/udev/rules.d/60-persistent-storage.rules \
    "${ird}/usr/lib/udev/rules.d/"
ln -s ../usr/bin/kmod "${ird}/bin/modprobe"
install -m 0755 /usr/lib/bootc/initramfs-setup "${ird}/usr/lib/bootc/initramfs-setup"
ldd /usr/lib/bootc/initramfs-setup | awk '$3 ~ /^\// {print $3} $1 ~ /^\// {print $1}' | while read -r lib; do
    install -D -m 0755 "$(readlink -f "${lib}")" "${ird}/usr/lib64/${lib##*/}"
done
install -m 0644 "${ctx}/setup-root-conf.toml" "${ird}/usr/lib/composefs/setup-root-conf.toml"
install -m 0755 "${ctx}/initramfs/init" "${ird}/init"

# Modules the initramfs loads before Android starts: what composefs needs
# (erofs, overlay, loop), FAT so bootc can mount the ESP, the network card,
# and FUSE for Android's storage. ext4 is built in.
# Everything Android or bootc will ever need has to be loaded here: Android's
# init.rc empties /proc/sys/kernel/modprobe, which turns off the kernel's
# on-demand module loading, and its own init doesn't read /usr/lib/modules.
modules=(erofs overlay loop vfat nls_cp437 nls_ascii virtio_net fuse)
printf '%s\n' "${modules[@]}" > "${ird}/etc/modules"
for m in "${modules[@]}"; do
    # Built-in modules print "builtin", not a file.
    modprobe -S "${kver}" --show-depends "${m}" | awk '$1 == "insmod" {print $2}'
done | sort -u | while read -r ko; do
    install -D -m 0644 "${ko}" "${ird}${ko}"
done
for f in modules.order modules.builtin modules.builtin.modinfo; do
    cp "/usr/lib/modules/${kver}/${f}" "${ird}/usr/lib/modules/${kver}/"
done
depmod -b "${ird}" "${kver}"

(cd "${ird}" && find . -print0 | cpio --null -o -H newc --quiet | gzip -9) \
    > "${out}/usr/lib/modules/${kver}/initramfs.img"
ls -l "${out}/usr/lib/modules/${kver}/initramfs.img" "${out}/usr/lib/modules/${kver}/vmlinuz"
