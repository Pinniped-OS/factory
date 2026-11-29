#!/usr/bin/env bash
# SDM845 overlay: replace Fedora's kernel with the SDM845 kernel from
# Pocketblue's sdm845 Copr (system_files/platforms/sdm845/usr/share/dnf5/
# repos.d/pocketblue.repo). Fedora's own kernel can't drive these phones yet
# (packages#11); building the kernel ourselves is packages#3.
#
# The device trees ship with the kernel under /usr/lib/modules/<ver>/dtb, so
# each bootc deployment carries the DTBs that match its kernel (factory#78).
set -euo pipefail

dnf -y remove \
    kernel \
    kernel-core \
    kernel-modules \
    kernel-modules-core \
    kernel-modules-extra
rm -rf /usr/lib/modules/*

# The kernel's scripts may write DTBs to /boot; bootc owns /boot, so give them
# a place to write and clear it after.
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
rm -rf /boot/dtb

# Build the initramfs the way bootc expects: generic, with the ostree module.
mapfile -t kvers < <(ls /usr/lib/modules)
[[ ${#kvers[@]} -eq 1 ]] || { echo "expected one kernel, found: ${kvers[*]}" >&2; exit 1; }
kver="${kvers[0]}"
DRACUT_NO_XATTR=1 dracut --no-hostonly --kver "${kver}" --reproducible --zstd \
    --add ostree -f "/usr/lib/modules/${kver}/initramfs.img"
chmod 0600 "/usr/lib/modules/${kver}/initramfs.img"

rpm -q --qf '%{NAME} %{VERSION}-%{RELEASE}, %{VENDOR}\n' kernel-core
