#!/usr/bin/env bash
# SDM845 overlay: pick the kernel (factory#196).
#
#   SDM845_KERNEL=copr    (default) Pocketblue's SDM845 kernel from its sdm845
#                         Copr (system_files/platforms/sdm845/usr/share/dnf5/
#                         repos.d/pocketblue.repo), an ARK-built
#                         sdm845-mainline. What the published images ship.
#   SDM845_KERNEL=fedora  Fedora's own kernel, to test mainlining
#                         (packages#11, packages#35). The Copr kernel is kept
#                         out of this and every later dnf call.
#
#   SDM845_DEVICETREE=<board>, for example sdm845-oneplus-enchilada: also make
#   that board's DTB the deployment's `devicetree`. U-Boot otherwise hands the
#   kernel the DTB on the ESP, whichever kernel boots, so a Fedora-kernel test
#   would run on the Copr kernel's device tree. ostree writes the file into
#   the BLS entry as `devicetree`, and GRUB loads it. This ties the image to
#   one board, so published images leave it empty (factory#78).
#
# Either way the device trees ship with the kernel under
# /usr/lib/modules/<ver>/dtb, and the initramfs is rebuilt the way bootc
# expects.
set -euo pipefail

kernel="${SDM845_KERNEL:-copr}"
devicetree="${SDM845_DEVICETREE:-}"
case "${kernel}" in
    copr | fedora) ;;
    *) echo "SDM845_KERNEL must be copr or fedora, not '${kernel}'" >&2; exit 1 ;;
esac

repo=/usr/share/dnf5/repos.d/pocketblue.repo
if [[ "${kernel}" == fedora ]]; then
    # The Pocketblue repos outrank Fedora's (priority 98 and 50), so without
    # this any dnf call would bring the Copr kernel back. Their userspace
    # still installs from them.
    sed -i '/^\[copr:copr\.fedorainfracloud\.org:pocketblue:[^]]*\]$/a excludepkgs=kernel*' "${repo}"
    grep -c '^excludepkgs=kernel\*$' "${repo}" | grep -qx 3 \
        || { echo "couldn't keep the Copr kernel out of ${repo}" >&2; exit 1; }
fi

# Reinstall in both cases, so the Fedora path gets the newest kernel from
# updates and kernel-modules-extra, as the Copr path does.
dnf -y remove \
    kernel \
    kernel-core \
    kernel-modules \
    kernel-modules-core \
    kernel-modules-extra
rm -rf /usr/lib/modules/*

# The kernel's scripts may write DTBs to /boot/dtb; give them a place to
# write. All of /boot is cleared after the install.
mkdir -p /boot/dtb

# kernel-core's %posttrans runs kernel-install, whose rpm-ostree hook builds
# the initramfs and moves it into place with a rename, which fails across the
# build's overlay mounts (EXDEV). Stub the hooks out for the install and build
# the initramfs ourselves below.
hooks=/usr/lib/kernel/install.d
stubbed=()
for hook in 05-rpmostree.install 50-dracut.install; do
    if [[ -e "${hooks}/${hook}" ]]; then
        mv "${hooks}/${hook}" "${hooks}/${hook}.pinniped"
        printf '#!/bin/sh\nexit 0\n' > "${hooks}/${hook}"
        chmod 0755 "${hooks}/${hook}"
        stubbed+=("${hook}")
    fi
done
dnf -y install kernel kernel-modules-extra
for hook in "${stubbed[@]}"; do
    mv -f "${hooks}/${hook}.pinniped" "${hooks}/${hook}"
done

# The other kernel-install plugins still ran and wrote the kernel, a BLS entry
# with a QEMU command line and "$tuned_initrd", every DTB, System.map, config
# and the .hmac into /boot: 95 MB that bootc's composefs code can't parse.
# bootc owns /boot and writes it at install and upgrade from
# /usr/lib/modules; the base image ships it empty, and so must we.
# cleanup.sh empties it again for every image, and checks.sh fails if not.
find /boot -mindepth 1 -delete

mapfile -t kvers < <(ls /usr/lib/modules)
[[ ${#kvers[@]} -eq 1 ]] || { echo "expected one kernel, found: ${kvers[*]}" >&2; exit 1; }
kver="${kvers[0]}"

# Build the initramfs the way bootc expects: generic, with the ostree module.
# usr/lib/dracut/dracut.conf.d/90-pinniped-sdm845.conf (system_files) scopes it
# to the phones: no firmware, and no drivers or dracut modules for hardware
# they don't have. Its firmware directory is empty on purpose; create it here,
# since git keeps no empty directories, so a rebuild on the phone finds it too.
mkdir -p /usr/lib/pinniped-os/no-initramfs-firmware
build_initramfs() {
    DRACUT_NO_XATTR=1 dracut --no-hostonly --kver "$1" --reproducible --zstd \
        --add ostree -f "/usr/lib/modules/$1/initramfs.img"
    chmod 0600 "/usr/lib/modules/$1/initramfs.img"
}
build_initramfs "${kver}"

if [[ -n "${devicetree}" ]]; then
    dtb="/usr/lib/modules/${kver}/dtb/qcom/${devicetree}.dtb"
    [[ -s "${dtb}" ]] || { echo "SDM845_DEVICETREE: no ${dtb}" >&2; exit 1; }
    cp "${dtb}" "/usr/lib/modules/${kver}/devicetree"
fi

# Say on the running phone which kernel the image was built with.
mkdir -p /usr/share/pinniped-os
printf 'SDM845_KERNEL=%s\nSDM845_DEVICETREE=%s\n' "${kernel}" "${devicetree}" \
    > /usr/share/pinniped-os/sdm845-kernel

rpm -q --qf '%{NAME} %{VERSION}-%{RELEASE}, %{VENDOR}\n' kernel-core
