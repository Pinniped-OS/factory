#!/usr/bin/env bash
# Builds the Linux side of the Android spike image into /out: Fedora's kernel
# and modules, a custom initramfs, bootc with the glibc it needs, and the
# directories bootc expects that an Android root doesn't have. Runs inside the
# image build (spikes/android/Containerfile, stage `linux`).
set -xeuo pipefail

ctx=/ctx
out=/out

dnf -y install busybox systemd-boot-unsigned cpio attr secilc e2fsprogs erofs-utils

payload="${PAYLOAD:-redroid}"
android=/android
# stock: an unmodified AOSP userspace with its SELinux intact, which is what
# Cuttlefish's build and Steller's own both are.
case "${payload}" in
    redroid) stock="" ;;
    cuttlefish | steller) stock=1 ;;
    *) echo "PAYLOAD must be redroid, cuttlefish or steller" >&2; exit 1 ;;
esac
# HARDWARE=yes makes an image for real machines: the initramfs loads a
# driver for every device it finds, and the image carries Fedora's firmware.
hardware="${HARDWARE:-}"
[ -n "${hardware}" ] || { [ "${payload}" = steller ] && hardware=yes || hardware=no; }

# The kernel. By default the base image's. KERNEL_RELEASE names a Fedora
# release to take the kernel of instead (the one it shipped with): Android's
# networking module only loads its eBPF programs on kernel versions it knows,
# and a current Fedora kernel can be newer than that.
if [ -n "${KERNEL_RELEASE:-}" ]; then
    mkdir /kernel
    (
        cd /kernel
        dnf -y download --repo=k \
            --repofrompath="k,https://dl.fedoraproject.org/pub/fedora/linux/releases/${KERNEL_RELEASE}/Everything/$(uname -m)/os/" \
            kernel-core kernel-modules-core kernel-modules kernel-devel
        rpmkeys --import "/usr/share/pki/rpm-gpg/RPM-GPG-KEY-fedora-${KERNEL_RELEASE}-primary"
        rpmkeys --checksig ./*.rpm
        for rpm in ./*.rpm; do
            rpm2cpio "${rpm}" | cpio -idm --quiet
        done
    )
    rm -rf /usr/lib/modules/*
    mv /kernel/lib/modules/* /usr/lib/modules/
    depmod "$(ls /usr/lib/modules)"
fi
kver="$(ls /usr/lib/modules)"

# Android reads the kernel's configuration from /proc/config.gz and its
# framework stops without it. Fedora's kernel isn't built to have that file
# and ships the configuration beside the modules, so a module of our own
# serves it from there (ikconfig/).
if [ -n "${stock}" ]; then
    headers="/kernel/usr/src/kernels/${kver}"
    if [ -z "${KERNEL_RELEASE:-}" ]; then
        dnf -y install "kernel-devel-uname-r = ${kver}"
        headers="/usr/src/kernels/${kver}"
    fi
    dnf -y install gcc make elfutils-libelf-devel
    cp -r "${ctx}/ikconfig" /tmp/ikconfig
    gzip -9 -n -c "/usr/lib/modules/${kver}/config" > /tmp/ikconfig/config.gz
    make -C "${headers}" M=/tmp/ikconfig modules
    install -D -m 0644 /tmp/ikconfig/pinniped_ikconfig.ko "/usr/lib/modules/${kver}/extra/pinniped_ikconfig.ko"
    depmod "${kver}"
fi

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
    # aarch64 binaries name their loader in /lib, not /lib64.
    if [ -e "${root}/usr/lib64/ld-linux-aarch64.so.1" ]; then
        mkdir -p "${root}/usr/lib"
        ln -sf ../lib64/ld-linux-aarch64.so.1 "${root}/usr/lib/ld-linux-aarch64.so.1"
    fi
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
android_version="$(sed -n 's/^ro.build.version.release=//p' "${android}/system/build.prop")"
cat > "${out}/usr/lib/os-release" <<OSRELEASE
NAME="Pinniped OS"
ID=pinniped-android
ID_LIKE=android
VERSION_ID=${android_version}
VERSION="${android_version} (AOSP ${payload}, spike)"
PRETTY_NAME="Pinniped OS Android (AOSP ${android_version} ${payload} spike)"
IMAGE_VERSION=${IMAGE_VERSION}
OSRELEASE

# /etc on Android is a link to /system/etc, part of the read-only system
# image. Tell bootc's root setup to leave it in the root mount, not to bind a
# writable copy over it. /var keeps bootc's default: bound from the
# deployment's state, so it survives updates. Android's /data lives there.
install -D -m 0644 "${ctx}/setup-root-conf.toml" "${out}/usr/lib/composefs/setup-root-conf.toml"

# Kernel arguments, including the androidboot.* properties Android's init
# reads. The initramfs also hands them to init as arguments.
install -D -m 0644 "${ctx}/kargs-${payload}.toml" "${out}/usr/lib/bootc/kargs.d/10-android.toml"
# The serial console's name is the one thing in there that differs by
# architecture: QEMU's aarch64 machine has a PL011.
if [ "$(uname -m)" = aarch64 ]; then
    sed -i 's/console=ttyS0,115200n8/console=ttyAMA0/' "${out}/usr/lib/bootc/kargs.d/10-android.toml"
fi

# More kernel arguments for this build, separated by spaces: what a test
# wants (adb over the network, longer timeouts under emulation) or what a
# platform needs (its Vulkan driver).
if [ -n "${EXTRA_KARGS:-}" ]; then
    extra=""
    for a in ${EXTRA_KARGS}; do
        extra="${extra}${extra:+, }\"${a}\""
    done
    echo "kargs = [${extra}]" > "${out}/usr/lib/bootc/kargs.d/30-extra.toml"
fi

# What the initramfs does differently for each payload (initramfs/init).
mkdir -p "${out}/usr/lib/pinniped"
case "${payload}" in
    redroid)
        # redroid's init never loads a policy, so the initramfs does; /data is
        # a directory on the root filesystem; its init reads its boot
        # properties from its arguments.
        printf 'LOAD_POLICY=yes\nDATA=bind\nFIRST_STAGE=android\nETC=android\n' > "${out}/usr/lib/pinniped/android.conf"
        ;;
    cuttlefish)
        # Stock init loads the policy itself, and has no first stage on the
        # system image: the initramfs stands in for it. /data is an ext4
        # image with the features Android's storage code asks of it.
        # /etc has to be the symlink to /system/etc that Android ships:
        # the initramfs puts it back (initramfs/init), and leaves the image
        # as bootc made it at image-root, for bootc.
        printf 'LOAD_POLICY=no\nDATA=image\nMISC=yes\nFIRST_STAGE=initramfs\nETC=symlink\n' > "${out}/usr/lib/pinniped/android.conf"
        mkdir -p "${out}/usr/lib/pinniped/image-root"
        # The fstab Android's init reads (androidboot.fstab_suffix).
        install -D -m 0644 "${ctx}/fstab.pinniped" "${out}/vendor/etc/fstab.pinniped"
        # Android mounts the cpuset controller as cgroup v1 and stops if it
        # can't. Fedora's kernel has no v1 cpuset (CONFIG_CPUSETS_V1), so the
        # device's own cgroup description makes it optional.
        install -D -m 0644 "${ctx}/cgroups.json" "${out}/vendor/etc/cgroups.json"
        # Cuttlefish's HALs for what its host process emulates (lights,
        # sensors, radio, Bluetooth, UWB, Thread, OEM lock, confirmation UI)
        # talk to that process over channels this machine doesn't have. They
        # crash in a loop without it, and the framework waits for every HAL
        # the device declares. A device without them is a valid device, so
        # they go, declarations included (an APEX carries its own).
        # The Android tree is the image's base, not part of ${out}, so the
        # last stage does the removing (fix-etc.sh).
        mkdir -p "${out}/usr/lib/pinniped"
        for apex in com.google.cf.light com.google.cf.oemlock com.google.cf.confirmationui \
            com.google.cf.bt com.google.cf.rild com.android.hardware.uwb com.android.hardware.threadnetwork; do
            [ -f "${android}/vendor/apex/${apex}.apex" ]
            echo "/vendor/apex/${apex}.apex"
        done > "${out}/usr/lib/pinniped/remove.list"
        for f in vintf/manifest/android.hardware.sensors-multihal.xml \
            init/android.hardware.sensors-service-multihal.rc init/seriallogging.rc; do
            [ -f "${android}/vendor/etc/${f}" ]
            echo "/vendor/etc/${f}"
        done >> "${out}/usr/lib/pinniped/remove.list"
        # Cuttlefish has a partition for factory reset protection data, and
        # the framework stops if the one it is told about isn't there.
        # Without the property that names it, it runs without one.
        cp -a "${android}/vendor/build.prop" "${out}/vendor/build.prop"
        grep -q '^ro.frp.pst=' "${out}/vendor/build.prop"
        sed -i '/^ro.frp.pst=/d' "${out}/vendor/build.prop"
        # Cuttlefish hides its network card under another name, as the
        # lower half of a simulated Wi-Fi its host process sets up. Left
        # alone, the card is an Ethernet port Android brings up itself.
        echo 'ro.vendor.disable_rename_eth0=1' >> "${out}/vendor/build.prop"
        # Cuttlefish's buffer allocator makes dumb buffers on the first DRM
        # node it can open, and tries render nodes first. Mainline refuses
        # dumb buffers on a render node, so it is kept from opening that one
        # and falls back to the card. That in turn makes it the card's DRM
        # master, which the composer then can't be: see the composer's mode
        # in kargs-cuttlefish.toml. The last matching rule wins.
        cp "${android}/vendor/etc/ueventd.rc" "${out}/vendor/etc/ueventd.rc"
        printf '%s\n' '/dev/dri/renderD128 0000 root root' >> "${out}/vendor/etc/ueventd.rc"
        # Labels for the device nodes this "device" has, where a device's
        # own file contexts go. (The build's own odm_file_contexts is empty.)
        install -D -m 0644 "${ctx}/selinux/odm_file_contexts" "${out}/odm/etc/selinux/odm_file_contexts"
        ;;
    steller)
        # Pinniped-OS/aosp's own product, built for this: stock init, the
        # same root and /data arrangement as Cuttlefish, and nothing to
        # take out or patch. Its fstab, cgroup description and device
        # labels are part of the build. It has no boot control HAL, so no
        # misc.
        printf 'LOAD_POLICY=no\nDATA=image\nMISC=no\nFIRST_STAGE=initramfs\nETC=symlink\n' > "${out}/usr/lib/pinniped/android.conf"
        mkdir -p "${out}/usr/lib/pinniped/image-root"
        [ -f "${android}/vendor/etc/fstab.steller" ]
        ;;
esac

# Firmware, for the drivers of real hardware. The kernel reads it from
# /lib/firmware, which is /usr/lib/firmware here.
if [ "${hardware}" = yes ]; then
    cp -a /usr/lib/firmware "${out}/usr/lib/firmware"
fi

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
    # way Android's own build makes precompiled_sepolicy and with the files
    # and flags its init would use, plus the spike's additions: pinniped.cil
    # is what composefs and bootc need, <payload>.cil is for this AOSP build.
    sel="${android}/system/etc/selinux"
    vers="$(cat "${android}/vendor/etc/selinux/plat_sepolicy_vers.txt")"
    cil=("${sel}/plat_sepolicy.cil" "${sel}/mapping/${vers}.cil")
    optional=("${sel}/mapping/${vers}.compat.cil")
    for part in system_ext product; do
        optional+=("${android}/${part}/etc/selinux/${part}_sepolicy.cil"
            "${android}/${part}/etc/selinux/mapping/${vers}.cil"
            "${android}/${part}/etc/selinux/mapping/${vers}.compat.cil")
    done
    optional+=("${android}/vendor/etc/selinux/plat_pub_versioned.cil"
        "${android}/vendor/etc/selinux/vendor_sepolicy.cil"
        "${android}/odm/etc/selinux/odm_sepolicy.cil")
    if [ -f "${android}/vendor/etc/selinux/genfs_labels_version.txt" ]; then
        optional+=("${sel}/plat_sepolicy_genfs_$(cat "${android}/vendor/etc/selinux/genfs_labels_version.txt").cil")
    fi
    for f in "${optional[@]}"; do
        [ -f "${f}" ] && cil+=("${f}")
    done
    secilc -m -M true -G -N -c 30 "${cil[@]}" \
        "${ctx}/selinux/pinniped.cil" "${ctx}/selinux/${payload}.cil" \
        -o "${out}/usr/lib/pinniped/selinux/policy.30" -f /dev/null
    if [ -n "${stock}" ]; then
        # Android's init loads a precompiled policy from /odm, or else from
        # /vendor, when the hashes beside it match the system's, and they
        # still do, since no system file changed. Ours replaces the build's
        # where the build put it.
        pre=vendor
        [ -f "${android}/odm/etc/selinux/precompiled_sepolicy" ] && pre=odm
        [ "${payload}" = cuttlefish ] && pre=odm
        [ "${pre}" = odm ] || [ -f "${android}/vendor/etc/selinux/precompiled_sepolicy" ]
        install -D -m 0644 "${out}/usr/lib/pinniped/selinux/policy.30" \
            "${out}/${pre}/etc/selinux/precompiled_sepolicy"
    fi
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
for applet in sh seq mount umount mkdir cat echo sleep findfs switch_root ip ls ln grep sed dmesg basename dirname dd truncate mv mknod chmod chroot tail losetup uname sort xargs wc printf; do
    ln -s busybox "${ird}/bin/${applet}"
done
copy_bin "${ird}" kmod blkid udevadm mke2fs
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
if [ -n "${stock}" ]; then
    # What stock Android needs of a mainline kernel: dm-verity for APEXes,
    # and the virtio devices Cuttlefish's HALs drive.
    modules+=(dm_verity virtio_gpu zram tun veth uhid vmw_vsock_virtio_transport)
    # Android's network daemon drives iptables and expects every table and
    # match to be there already: its kernels have them built in, and nothing
    # in Android may load a module for it.
    modules+=(ip_tables iptable_filter iptable_mangle iptable_nat iptable_raw)
    modules+=(ip6_tables ip6table_filter ip6table_mangle ip6table_nat ip6table_raw)
    modules+=(xt_owner xt_bpf xt_IDLETIMER xt_TPROXY xt_socket xt_connmark xt_NFLOG xt_mark)
    modules+=(xt_MASQUERADE xt_conntrack xt_u32 xt_hashlimit xt_CLASSIFY xt_TCPMSS xt_CT)
    modules+=(xt_comment xt_addrtype xt_state xt_quota xt_limit xt_multiport xt_iprange)
    modules+=(xt_policy xt_length xt_mac xt_pkttype xt_statistic xt_string xt_time xt_helper)
    modules+=(xt_nat xt_REDIRECT xt_DSCP xt_NFQUEUE xt_esp xt_ecn xt_hl xt_l2tp xt_LOG xt_HL xt_tcpmss)
    modules+=(ipt_REJECT ip6t_REJECT ipt_rpfilter ip6t_rpfilter dummy)
    # The same goes for the rest of what its network stack opens sockets
    # and queues of, and for the kernel configuration (above).
    modules+=(af_key xfrm_user xfrm_interface esp4 esp6 sch_htb sch_ingress cls_bpf cls_u32)
    modules+=(act_police nfnetlink_log nf_conntrack_netlink pinniped_ikconfig)
fi
if [ -n "${stock}" ]; then
    # The layer that goes over the composefs root to make /etc a symlink
    # again: a filesystem holding that one link, labeled as Android labels
    # its root directory and the links in it.
    top="$(mktemp -d)"
    chmod 0755 "${top}"
    ln -s /system/etc "${top}/etc"
    printf '%s\n' '/ u:object_r:rootfs:s0' '/etc u:object_r:rootfs:s0' > /tmp/etc-top.contexts
    mkdir -p "${ird}/usr/lib/pinniped"
    mkfs.erofs --quiet --all-root -T 0 --file-contexts=/tmp/etc-top.contexts \
        "${ird}/usr/lib/pinniped/etc-top.erofs" "${top}"
fi
printf '%s\n' "${modules[@]}" > "${ird}/etc/modules"
# For real hardware the initramfs also carries every driver that could stand
# between it and the root filesystem (storage, the buses it hangs off, and
# on Arm the clocks, pins and regulators those need), and loads the ones
# whose devices are there. The rest of the machine's drivers it loads from
# the image, once the root is mounted (initramfs/init).
early=()
if [ "${hardware}" = yes ]; then
    for d in nvme ata scsi mmc ufs usb/host usb/storage usb/dwc2 usb/dwc3 usb/typec block virtio hid \
        input/keyboard phy pci i2c/busses pinctrl clk regulator reset soc mfd spi gpio; do
        [ -d "/usr/lib/modules/${kver}/kernel/drivers/${d}" ] || continue
        while read -r ko; do
            ko="${ko##*/}"
            early+=("${ko%%.ko*}")
        done < <(find "/usr/lib/modules/${kver}/kernel/drivers/${d}" -name '*.ko*')
    done
    # Loaded whether or not a device is there yet: nothing can load a driver
    # for what is plugged in later (see above).
    printf '%s\n' usbhid hid_generic hid_multitouch usb_storage uas snd_usb_audio btusb \
        r8152 cdc_ether cdc_ncm ax88179_178a joydev xpad uinput > "${ird}/etc/modules-hotplug"
    touch "${ird}/etc/coldplug"
fi
for m in "${modules[@]}" "${early[@]}"; do
    # Built-in modules print "builtin", not a file.
    modprobe -S "${kver}" --show-depends "${m}" 2> /dev/null | awk '$1 == "insmod" {print $2}'
done | sort -u | while read -r ko; do
    install -D -m 0644 "${ko}" "${ird}${ko}"
done
# Fails here, not at boot, if one of the modules Android needs is missing.
for m in "${modules[@]}"; do
    modprobe -S "${kver}" --show-depends "${m}" > /dev/null
done
for f in modules.order modules.builtin modules.builtin.modinfo; do
    cp "/usr/lib/modules/${kver}/${f}" "${ird}/usr/lib/modules/${kver}/"
done
depmod -b "${ird}" "${kver}"

(cd "${ird}" && find . -print0 | cpio --null -o -H newc --quiet | gzip -9) \
    > "${out}/usr/lib/modules/${kver}/initramfs.img"
ls -l "${out}/usr/lib/modules/${kver}/initramfs.img" "${out}/usr/lib/modules/${kver}/vmlinuz"
