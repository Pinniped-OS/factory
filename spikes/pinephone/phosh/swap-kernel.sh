#!/usr/bin/env bash
# Replaces Fedora's kernel in the Phosh test card with the PinePhone kernel
# from Pinniped-OS/packages#80 (linux-sun50i-a64: Linux v7.3 plus the reset-core
# fix the PinePhone's Wi-Fi radio needs), then rebuilds the initramfs the way
# bootc expects. factory#251.
#
# Runs at image build time, with the RPM in /kernel-rpms (bind-mounted by
# Containerfile.wifi-kernel). The swap follows build_files/platforms/sdm845/
# 10-kernel.sh. This package has no install scripts, so kernel-install's hooks
# need no stubbing; it ships the device trees in `dtbs/`, where ostree looks in
# `dtb/`, so they are copied there.
set -euo pipefail

shopt -s nullglob
rpms=(/kernel-rpms/linux-sun50i-a64-*.aarch64.rpm)
((${#rpms[@]} == 1)) || { echo "expected one linux-sun50i-a64 RPM in /kernel-rpms, found: ${rpms[*]:-none}" >&2; exit 1; }

dnf -y remove \
    kernel \
    kernel-core \
    kernel-modules \
    kernel-modules-core \
    kernel-modules-extra
rm -rf /usr/lib/modules/*
dnf -y install "${rpms[0]}"

mapfile -t kvers < <(ls /usr/lib/modules)
((${#kvers[@]} == 1)) || { echo "expected one kernel, found: ${kvers[*]}" >&2; exit 1; }
kver="${kvers[0]}"
dir="/usr/lib/modules/${kver}"
[[ "${kver}" == *+sun50i-a64 ]] || { echo "unexpected kernel ${kver}" >&2; exit 1; }
[[ -s "${dir}/vmlinuz" ]] || { echo "${dir}/vmlinuz is missing" >&2; exit 1; }

depmod -a "${kver}"

if [[ ! -d "${dir}/dtb" ]]; then
    [[ -d "${dir}/dtbs" ]] || { echo "no device trees under ${dir}" >&2; exit 1; }
    cp -a "${dir}/dtbs" "${dir}/dtb"
fi
for rev in 1.0 1.1 1.2; do
    [[ -s "${dir}/dtb/allwinner/sun50i-a64-pinephone-${rev}.dtb" ]] \
        || { echo "no device tree for PinePhone ${rev}" >&2; exit 1; }
done

# The drivers the base image already checks for, in this kernel; reset-gpio and
# pwrseq_simple are the ones the Wi-Fi fix concerns.
missing=""
for module in sun4i-drm sun8i-mixer sun6i_mipi_dsi panel-sitronix-st7703 pwm-sun4i pwm_bl lima goodix_ts rtw88_8723cs reset-gpio pwrseq_simple musb_hdrc libcomposite usb_f_ecm usb_f_acm u_ether; do
    modinfo -k "${kver}" "${module}" > /dev/null || missing="${missing} ${module}"
done
[[ -z "${missing}" ]] || { echo "this kernel has no module for:${missing}" >&2; exit 1; }

DRACUT_NO_XATTR=1 dracut --no-hostonly --kver "${kver}" --reproducible --zstd \
    --add ostree -f "${dir}/initramfs.img"
chmod 0600 "${dir}/initramfs.img"

mkdir -p /usr/share/pinniped-os
printf 'kernel=%s\nrpm=%s\n' "${kver}" "$(basename "${rpms[0]}")" > /usr/share/pinniped-os/pinephone-kernel
rpm -q --qf '%{NAME} %{VERSION}-%{RELEASE}\n' linux-sun50i-a64
