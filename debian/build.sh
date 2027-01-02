#!/usr/bin/env bash
# Builds a Pinniped OS image on Debian, for amd64, arm64 or armhf (whichever
# arch the build runs as): what every image shares, which is Monk, then the
# image's own build_files/<image>/install.sh, if it has one. Runs inside the image build (debian/Containerfile) with
# /ctx and /src mounted.
set -xeuo pipefail
export DEBIAN_FRONTEND=noninteractive
release="${RELEASE:?}"
image="${IMAGE_NAME:?}"
pretty="${IMAGE_PRETTY_NAME:?}"
# droidc, for an image that runs in Selkie on Android, or empty for one that
# boots on hardware.
platform="${IMAGE_PLATFORM:-}"
if [[ -n "${platform}" && "${platform}" != droidc ]]; then
    echo "No ${platform} overlay on Debian" >&2
    exit 1
fi

# Everything but Monk adds to the shared parts, so a name with nothing to add
# is a mistake.
if [[ "${image}" != monk && ! -x "/ctx/images/${image}/install.sh" ]]; then
    echo "No build_files/${image}/install.sh for ${image}" >&2
    exit 1
fi

# Per arch: the kernel flavour, systemd-boot's EFI stub, and the drivers
# the QEMU boot gate's disks need in the initramfs (hostonly=no already
# brings the common storage drivers for real hardware).
arch="$(dpkg --print-architecture)"
case "${arch}" in
    amd64) kernel=linux-image-amd64 efi=x64 drivers="virtio_pci virtio_blk" ;;
    arm64) kernel=linux-image-arm64 efi=aa64 drivers="virtio_pci virtio_blk virtio_mmio" ;;
    armhf) kernel=linux-image-armmp efi=arm drivers="virtio_mmio virtio_blk virtio_pci" ;;
    *) echo "No Debian build for ${arch}" >&2; exit 1 ;;
esac

# From a snapshot.debian.org date instead of the live suite, if one is set.
/ctx/debian/apt-source.sh

# Boot and bootc's own needs, then Monk's shared CLI tools as far as Debian
# has them for this arch (build_files/shared/10-packages.sh). Left out on
# purpose, for now on every arch: Homebrew (no 32-bit ARM support; the droidc
# overlay adds it), distrobox (needs podman; later) and fwupd. Flatpak and
# Flathub, below, are left out on armhf only.
#
# podman is left out too. bootc (v1.17.6 and later, debian/Containerfile)
# runs it only for logically bound images and unified storage, and this
# image uses neither, so `bootc upgrade` and `bootc switch` work without it
# (factory#329). It would add about 95 MiB on armhf. Add it here before
# adding a bound image, distrobox or unified storage.
apt-get update
# networkd ships in its own package on newer Debian.
networkd=()
apt-cache show systemd-networkd >/dev/null 2>&1 && networkd=(systemd-networkd)
# droidc has no use for a kernel or bootc: it drops both when it unpacks an
# image, and on a phone they are only download size.
boot=(
    systemd-boot systemd-boot-efi
    "${kernel}" dracut
    libostree-1-1 ostree skopeo
    e2fsprogs dosfstools fdisk
)
[[ -z "${platform}" ]] || boot=()
apt-get install -y --no-install-recommends \
    "${networkd[@]}" systemd systemd-sysv systemd-resolved udev dbus kmod \
    "${boot[@]}" \
    util-linux ca-certificates sudo

# Monk's shared CLI tools, as far as Debian builds them for this arch. Any
# it lacks (gh on armhf, for one) are listed in the build log, not silently
# lost.
tools=(bash-completion htop tmux vim fd-find file gcc gh git jq less make
    nodejs npm openssh-client pkgconf procps python3 ripgrep unzip zstd)
have=() missing=()
for t in "${tools[@]}"; do
    if grep -q '^Package:' <<< "$(apt-cache show --no-all-versions "${t}" 2>/dev/null || true)"; then
        have+=("${t}")
    else
        missing+=("${t}")
    fi
done
apt-get install -y --no-install-recommends "${have[@]}"
if ((${#missing[@]})); then
    echo "Not built for ${arch}, left out: ${missing[*]}"
fi

# Flatpak and Flathub, by the script and first-boot service the Fedora images
# use. Not on armhf: Flathub has no apps for 32-bit ARM, so there they would
# only be download size. By name, since recommendations are off: gpg, which
# checks the remote's signatures, and on an image that boots, polkit, without
# which only root can install an app (droidc answers polkit itself).
if [[ "${arch}" != armhf ]]; then
    flatpak=(flatpak gpg curl)
    [[ -n "${platform}" ]] || flatpak+=(polkitd)
    apt-get install -y --no-install-recommends "${flatpak[@]}"
    install -D -m 0755 -t /usr/libexec/pinniped-os \
        /ctx/system_files/shared/usr/libexec/pinniped-os/flathub-setup
    install -D -m 0644 -t /usr/lib/systemd/system \
        /ctx/system_files/shared/usr/lib/systemd/system/pinniped-flathub-setup.service
    bash /ctx/build_files/shared/40-flathub.sh
    if [[ -z "${platform}" ]]; then
        # Say on the console how it went, on the first boot only. systemd stops
        # printing there a few seconds after the login prompt is due, so a slow
        # machine's boot would never show it (tests/debian/boot-test.sh).
        install -d /usr/lib/systemd/system/pinniped-flathub-setup.service.d
        printf '[Service]\nStandardOutput=journal+console\n' \
            > /usr/lib/systemd/system/pinniped-flathub-setup.service.d/10-console.conf
    fi
fi

if [[ -z "${platform}" ]]; then
kver="$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)"
moddir="/usr/lib/modules/${kver}"
cp "/boot/vmlinuz-${kver}" "${moddir}/vmlinuz"

# What this kernel package can offer the TouchPad later (factory follow-up).
if [[ "${arch}" == armhf ]]; then
    dtbs="$(find "/usr/lib/linux-image-${kver}/" -iregex '.*\(apq8060\|msm8660\|tenderloin\).*' 2>/dev/null || true)"
    echo "${dtbs:-No APQ8060/MSM8660 device trees in linux-image-${kver}}"
fi

test -f "/usr/lib/systemd/boot/efi/systemd-boot${efi}.efi"

# bootc, built in the bootc-build stage.
make -C /src install install-ostree-hooks SKIP_BUILD=1 DISABLE_DOCS=1
bootc --version

# Initramfs with bootc's composefs root setup, as bootcrew does on Debian.
mkdir -p /usr/lib/dracut/dracut.conf.d
cat > /usr/lib/dracut/dracut.conf.d/30-pinniped-bootc-units.conf <<'CONF'
systemdsystemconfdir=/etc/systemd/system
systemdsystemunitdir=/usr/lib/systemd/system
CONF
cat > /usr/lib/dracut/dracut.conf.d/30-pinniped-bootc.conf <<CONF
reproducible=yes
hostonly=no
compress=zstd
add_dracutmodules+=" bootc "
# The QEMU boot gate's disks (virtio), for the CI gate.
add_drivers+=" ${drivers} "
# Root, ESP and composefs file systems, whatever the build host has loaded.
filesystems+=" ext4 vfat erofs overlay "
CONF
dracut --force --kver "${kver}" "${moddir}/initramfs.img"

# Kernel arguments: the serial console the CI boot test reads, per arch.
install -D -m 0644 "/ctx/debian/kargs/${arch}.toml" /usr/lib/bootc/kargs.d/10-console.toml
fi # not droidc

# Boot to a console login, with DHCP on any wired port.
systemctl set-default multi-user.target
cat > /usr/lib/systemd/network/80-pinniped-wired.network <<'CONF'
[Match]
Type=ether
Kind=!*

[Network]
DHCP=yes
CONF
systemctl enable systemd-networkd systemd-resolved

# What this image adds: its packages, login screen and default target.
if [[ "${image}" != monk ]]; then
    "/ctx/images/${image}/install.sh"
fi
if [[ "${platform}" == droidc ]]; then
    /ctx/debian/droidc.sh
fi

# apt's daily update and upgrade timers do nothing useful on an image-based
# system: bootc owns the updates. Masked from /usr (a link to /dev/null where
# the unit ships), and the enablement links dpkg made in /etc are dropped.
for t in apt-daily apt-daily-upgrade; do
    ln -sf /dev/null "/usr/lib/systemd/system/${t}.timer"
    rm -f "/etc/systemd/system/timers.target.wants/${t}.timer"
    [[ "$(readlink "/usr/lib/systemd/system/${t}.timer")" == /dev/null ]]
done

# Signature policy for ghcr.io/pinniped-os, the same as every other image.
CTX=/ctx bash /ctx/build_files/signing.sh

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
set_key PRETTY_NAME "Pinniped OS ${pretty} ${release}${platform:+ (${platform})}"
set_key VARIANT "${pretty}${platform:+ for ${platform}}"
set_key VARIANT_ID "${image}${platform:+-${platform}}"
set_key IMAGE_ID "${image}"
set_key IMAGE_VERSION "${IMAGE_VERSION:-${release}${platform:+-${platform}}}"
set_key HOME_URL "https://github.com/Pinniped-OS"
set_key BUG_REPORT_URL "https://github.com/Pinniped-OS/factory/issues"
set_key DEFAULT_HOSTNAME "pinniped"

# The base and release, where the Fedora images record theirs (docs/tags.md).
mkdir -p /usr/share/pinniped-os
cat > /usr/share/pinniped-os/image-info.json <<JSON
{
  "image-name": "${image}",
  "image-vendor": "pinniped-os",
  "image-ref": "ghcr.io/pinniped-os/${image}",
  "image-tag": "${release}${platform:+-${platform}}",
  "image-platform": "${platform}",
  "image-version": "${IMAGE_VERSION:-${release}${platform:+-${platform}}}",
  "image-base": "debian",
  "base-release": "${release}"
}
JSON

# bootc filesystem layout: state under /var, a read-only composefs /usr.
sed -i 's|^HOME=.*|HOME=/var/home|' /etc/default/useradd || echo 'HOME=/var/home' >> /etc/default/useradd
# shellcheck disable=SC2114 # on purpose: they become links into /var below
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

# What package scripts made for this one machine, the build's, as
# build_files/cleanup.sh does on Fedora: every install would have the same,
# and every update would change it. An empty machine-id is how an image leaves
# it to the first boot, or to droidc, and D-Bus's is a link to it.
: > /etc/machine-id
rm -f /var/lib/systemd/random-seed /var/lib/dbus/machine-id
if [[ -d /var/lib/dbus ]]; then
    ln -s /etc/machine-id /var/lib/dbus/machine-id
fi
# With no machine-id, systemd's first boot also enables every unit that a
# preset doesn't rule out, and Debian's rules out none. What this build
# enabled is what should run.
mkdir -p /usr/lib/systemd/system-preset
echo 'disable *' > /usr/lib/systemd/system-preset/00-pinniped.preset
# The day an account's password was last changed is the day of the build.
# 2026-01-01, as SOURCE_DATE_EPOCH in build_files/build.sh.
for f in /etc/shadow /etc/shadow-; do
    [[ ! -f "${f}" ]] || sed -E -i 's/^([^:]*:[^:]*:)[0-9]+:/\120454:/' "${f}"
done
