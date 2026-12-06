#!/usr/bin/env bash
# Builds the Monk-equivalent armhf image on Debian. Runs inside the image
# build (spikes/arm32/Containerfile) with /ctx and /src mounted.
set -xeuo pipefail
export DEBIAN_FRONTEND=noninteractive

# Boot and bootc's own needs, then Monk's shared CLI tools as far as Debian
# armhf has them (build_files/shared/10-packages.sh). Left out on purpose:
# Homebrew (no 32-bit ARM support), Flatpak and Flathub (no armv7 apps),
# distrobox (needs podman; later) and fwupd.
apt-get update
# networkd ships in its own package on newer Debian.
networkd="$(apt-cache show systemd-networkd >/dev/null 2>&1 && echo systemd-networkd || true)"
apt-get install -y --no-install-recommends \
    ${networkd} systemd systemd-sysv systemd-resolved udev dbus kmod \
    systemd-boot systemd-boot-efi \
    linux-image-armmp dracut \
    libostree-1-1 ostree skopeo \
    e2fsprogs dosfstools fdisk util-linux \
    ca-certificates sudo

# Monk's shared CLI tools, as far as Debian builds them for armhf. Any that
# armhf lacks (gh, for one) are listed in the build log, not silently lost.
tools=(bash-completion htop tmux vim fd-find file gcc gh git jq less make
    nodejs npm openssh-client pkgconf procps python3 ripgrep unzip zstd)
have=() missing=()
for t in "${tools[@]}"; do
    if apt-cache show --no-all-versions "${t}" 2>/dev/null | grep -q '^Package:'; then
        have+=("${t}")
    else
        missing+=("${t}")
    fi
done
apt-get install -y --no-install-recommends "${have[@]}"
if ((${#missing[@]})); then
    echo "Not built for armhf, left out: ${missing[*]}"
fi

kver="$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)"
moddir="/usr/lib/modules/${kver}"
cp "/boot/vmlinuz-${kver}" "${moddir}/vmlinuz"

# What this kernel package can offer the TouchPad later (factory follow-up).
ls "/usr/lib/linux-image-${kver}/" | grep -i -E 'apq8060|msm8660|tenderloin' || \
    echo "No APQ8060/MSM8660 device trees in linux-image-${kver}"

test -f /usr/lib/systemd/boot/efi/systemd-bootarm.efi

# bootc, cross-built in the bootc-build stage.
make -C /src install install-ostree-hooks SKIP_BUILD=1 DISABLE_DOCS=1
bootc --version

# Initramfs with bootc's composefs root setup, as bootcrew does on Debian.
mkdir -p /usr/lib/dracut/dracut.conf.d
cat > /usr/lib/dracut/dracut.conf.d/30-pinniped-bootc-units.conf <<'CONF'
systemdsystemconfdir=/etc/systemd/system
systemdsystemunitdir=/usr/lib/systemd/system
CONF
cat > /usr/lib/dracut/dracut.conf.d/30-pinniped-bootc.conf <<'CONF'
reproducible=yes
hostonly=no
compress=zstd
add_dracutmodules+=" bootc "
# QEMU arm virt disks (virtio-mmio), for the CI gate.
add_drivers+=" virtio_mmio virtio_blk virtio_pci "
# Root, ESP and composefs file systems, whatever the build host has loaded.
filesystems+=" ext4 vfat erofs overlay "
CONF
dracut --force --kver "${kver}" "${moddir}/initramfs.img"

# Files: kernel arguments for the arm virt console.
cp -a /ctx/arm32/files/. /

# Monk boots to a console login, with DHCP on any wired port.
systemctl set-default multi-user.target
cat > /usr/lib/systemd/network/80-pinniped-wired.network <<'CONF'
[Match]
Type=ether
Kind=!*

[Network]
DHCP=yes
CONF
systemctl enable systemd-networkd systemd-resolved

# apt's daily update and upgrade timers do nothing useful on an image-based
# system: bootc owns the updates. Masked from /usr (a link to /dev/null where
# the unit ships), and the enablement links dpkg made in /etc are dropped.
for t in apt-daily apt-daily-upgrade; do
    ln -sf /dev/null "/usr/lib/systemd/system/${t}.timer"
    rm -f "/etc/systemd/system/timers.target.wants/${t}.timer"
    [[ "$(readlink "/usr/lib/systemd/system/${t}.timer")" == /dev/null ]]
done

# Signature policy for ghcr.io/pinniped-os, the same as every other image.
CTX=/ctx bash /ctx/signing.sh

# Identity. ID stays debian so apt-based tools keep working.
osr=/usr/lib/os-release
set_key() {
    if grep -q "^$1=" "${osr}"; then
        sed -i "s|^$1=.*|$1=\"$2\"|" "${osr}"
    else
        echo "$1=\"$2\"" >> "${osr}"
    fi
}
set_key NAME "Pinniped OS"
set_key PRETTY_NAME "Pinniped OS Monk forky"
set_key VARIANT "Monk"
set_key VARIANT_ID "monk"
set_key IMAGE_ID "monk"
set_key IMAGE_VERSION "${IMAGE_VERSION:-forky}"
set_key HOME_URL "https://github.com/Pinniped-OS"
set_key BUG_REPORT_URL "https://github.com/Pinniped-OS/factory/issues"
set_key DEFAULT_HOSTNAME "pinniped"

# The base and release, where the Fedora images record theirs (docs/tags.md).
mkdir -p /usr/share/pinniped-os
cat > /usr/share/pinniped-os/image-info.json <<JSON
{
  "image-name": "monk",
  "image-vendor": "pinniped-os",
  "image-ref": "ghcr.io/pinniped-os/monk",
  "image-tag": "forky",
  "image-platform": "",
  "image-version": "${IMAGE_VERSION:-forky}",
  "image-base": "debian",
  "base-release": "forky"
}
JSON

# bootc filesystem layout: state under /var, a read-only composefs /usr.
sed -i 's|^HOME=.*|HOME=/var/home|' /etc/default/useradd || echo 'HOME=/var/home' >> /etc/default/useradd
rm -rf /home /root /usr/local /srv /opt /mnt /var/cache/* /var/log/* /var/lib/apt/lists/*
mkdir -p /sysroot /usr/lib/ostree
ln -sT sysroot/ostree /ostree
ln -sT var/roothome /root
ln -sT var/srv /srv
ln -sT var/opt /opt
ln -sT var/mnt /mnt
ln -sT var/home /home
ln -sT ../var/usrlocal /usr/local
cat > /usr/lib/tmpfiles.d/pinniped-bootc-dirs.conf <<'CONF'
d /var/home 0755 root root -
d /var/srv 0755 root root -
d /var/opt 0755 root root -
d /var/mnt 0755 root root -
d /var/usrlocal 0755 root root -
d /var/roothome 0700 root root -
d /run/media 0755 root root -
CONF
# The build can't point /etc/resolv.conf at resolved (the build bind-mounts
# it), so the deployed system does it at boot.
printf 'L+ /etc/resolv.conf - - - - ../run/systemd/resolve/stub-resolv.conf\n' \
    > /usr/lib/tmpfiles.d/pinniped-resolv.conf
printf '[composefs]\nenabled = yes\n[sysroot]\nreadonly = true\n' > /usr/lib/ostree/prepare-root.conf
