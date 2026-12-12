#!/usr/bin/env bash
# Runs inside gate.Containerfile (factory#256): replaces Debian's armmp
# kernel in a monk:forky image with the linux-image .deb under /debs, laid
# out the way debian/build.sh lays out Debian's: vmlinuz and a dracut
# initramfs in /usr/lib/modules/<kver>/, built with the image's own dracut
# settings, and the DTBs reachable at /usr/lib/modules/<kver>/dtb, where
# Debian's 7.3 packages and lk2nd-sync look for them.
set -xeuo pipefail
export DEBIAN_FRONTEND=noninteractive

shopt -s nullglob
debs=(/debs/linux-image-*.deb)
shopt -u nullglob
((${#debs[@]} == 1)) || { echo "Want one linux-image .deb in /debs, found ${#debs[@]}" >&2; exit 1; }
pkg="$(dpkg-deb -f "${debs[0]}" Package)"
kver="${pkg#linux-image-}"

# Debian's kernel: the metapackages and the versioned packages under them.
mapfile -t old < <(dpkg-query -W -f '${Package}\n' | grep -E '^linux-(image|modules|base|binary)-.*armmp' || true)
dpkg -i "${debs[0]}"
if ((${#old[@]})); then
    dpkg --purge "${old[@]}"
fi

# Only this kernel may remain: the boot test and vm-install.sh take the
# newest directory under /usr/lib/modules.
for dir in /usr/lib/modules/*; do
    [[ "${dir##*/}" == "${kver}" ]] || rm -rf "${dir}"
done
moddir="/usr/lib/modules/${kver}"
[[ -d "${moddir}" ]]

cp "/boot/vmlinuz-${kver}" "${moddir}/vmlinuz"
# The upstream package puts DTBs in /usr/lib/linux-image-<kver>/<vendor>/;
# Debian's own 7.3 packages use /usr/lib/modules/<kver>/dtb. A link gives
# both, and lk2nd-sync finds qcom/<name> under it.
ln -sfn "../../linux-image-${kver}" "${moddir}/dtb"
test -f "${moddir}/dtb/qcom/qcom-apq8064-asus-nexus7-flo.dtb"

dracut --force --kver "${kver}" "${moddir}/initramfs.img"
ls -l "${moddir}/vmlinuz" "${moddir}/initramfs.img"
