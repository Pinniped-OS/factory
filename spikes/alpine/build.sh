#!/usr/bin/env bash
# Builds the Monk-equivalent image on Alpine edge with Nura's systemd. Runs
# inside the image build (spikes/alpine/Containerfile) with /ctx and /bootc
# (bootc's `make install` output) mounted.
set -xeuo pipefail

# Nura's (postmarketOS's) systemd repository first, then its main repository,
# then Alpine edge, in the order mkosi's `nura` distribution uses. Nura signs
# both of its repositories with one key, committed next to this script and
# pinned by hash (it matches pmbootstrap's and distribution-gpg-keys' copies).
key=build.postmarketos.org.rsa.pub
echo "b70e6ffc64a652d63aee0c28cb9ecb2ca3b49d759ca7a023bcb854d08780964b  /ctx/alpine/keys/${key}" | sha256sum -c -
install -D -m 0644 "/ctx/alpine/keys/${key}" "/etc/apk/keys/${key}"
cat > /etc/apk/repositories <<'REPOS'
https://mirror.nura.eco/postmarketos/extra-repos/systemd/main
https://mirror.nura.eco/postmarketos/main
https://dl-cdn.alpinelinux.org/alpine/edge/main
https://dl-cdn.alpinelinux.org/alpine/edge/community
https://dl-cdn.alpinelinux.org/alpine/edge/testing
REPOS
apk update
apk upgrade --available

# systemd and the boot chain. Nura's systemd is split into subpackages;
# postmarketos-base-systemd pulls in dbus-broker, logind, polkit and the
# default services. Left out on purpose: Homebrew (Linuxbrew needs glibc) and
# the Nura device and UI packages (a later lane, see the write-up).
apk add \
    postmarketos-base-systemd systemd systemd-udevd systemd-networkd \
    systemd-resolved systemd-logind systemd-boot \
    linux-lts linux-firmware-none dracut dracut-core dracut-modules \
    agetty util-linux-login shadow \
    ostree skopeo podman \
    blkid dosfstools e2fsprogs findmnt fstrim lsblk mount sfdisk umount \
    util-linux-misc wipefs erofs-utils kmod \
    ca-certificates sudo bash coreutils

# Monk's shared CLI tools, as far as Alpine packages them
# (build_files/shared/10-packages.sh). Any Alpine lacks are listed in the
# build log, not silently lost.
tools=(bash-completion htop tmux vim fd file gcc github-cli git jq less make
    nodejs npm openssh-client pkgconf procps ripgrep python3 unzip zstd
    distrobox flatpak)
have=() missing=()
for t in "${tools[@]}"; do
    if apk add --simulate "${t}" >/dev/null 2>&1; then
        have+=("${t}")
    else
        missing+=("${t}")
    fi
done
apk add "${have[@]}"
if ((${#missing[@]})); then
    echo "Not packaged for Alpine edge, left out: ${missing[*]}"
fi

# bootc, built on musl in the bootc-build stage.
cp -a /bootc/. /
bootc --version
command -v bootctl
ls /usr/lib/systemd/boot/efi/systemd-bootx64.efi

# Alpine is moving to a merged /usr; bootc images want one.
if [ ! -L /bin ] || [ ! -L /lib ]; then
    apk add merge-usr
    merge-usr
fi
if [ ! -L /bin ] || [ ! -L /lib ]; then echo "/usr is not merged" >&2; exit 1; fi
# Nura's systemd is built for a merged bin, like Fedora's: its units run
# /usr/bin/agetty and friends, while Alpine packages still put admin tools
# in /usr/sbin, so serial-getty failed to exec and never showed a login.
# Merge /usr/sbin into /usr/bin. A name in both is kept once, preferring
# the real program over a BusyBox applet link.
if [ ! -L /usr/sbin ]; then
    bb="$(readlink -f /usr/bin/busybox)"
    is_bb() { [ -L "$1" ] && [ "$(readlink -f "$1")" = "${bb}" ]; }
    conflicts=()
    for f in /usr/sbin/* /usr/sbin/.[!.]*; do
        [ -e "${f}" ] || [ -L "${f}" ] || continue
        n="${f##*/}"
        b="/usr/bin/${n}"
        if [ ! -e "${b}" ] && [ ! -L "${b}" ]; then
            mv "${f}" "${b}"
        elif is_bb "${f}" || [ "$(readlink -f "${f}")" = "$(readlink -f "${b}")" ] || cmp -s "${f}" "${b}"; then
            rm -f "${f}"
        elif is_bb "${b}"; then
            rm -f "${b}"
            mv "${f}" "${b}"
        else
            conflicts+=("${n}")
        fi
    done
    if [ "${#conflicts[@]}" -ne 0 ]; then
        echo "in both /usr/bin and /usr/sbin: ${conflicts[*]}" >&2
        exit 1
    fi
    rmdir /usr/sbin
    ln -s bin /usr/sbin
fi
test "$(readlink -f /sbin)" = /usr/bin
# Busybox owns /sbin/init on Alpine; systemd must be PID 1.
ln -sf ../lib/systemd/systemd /usr/sbin/init
test "$(readlink -f /sbin/init)" = /usr/lib/systemd/systemd

kver="$(ls /usr/lib/modules | sort -V | tail -n 1)"
moddir="/usr/lib/modules/${kver}"
# bootc reads the kernel from /usr/lib/modules/$kver/vmlinuz inside the
# image root, so it has to be a regular file there. Alpine links the
# kernel between /boot and the modules directory with an absolute path,
# which bootc refuses ("a path led outside of the filesystem"), so
# replace any link with the real file and leave /boot empty.
ls -la /boot "${moddir}"
if [ -L "${moddir}/vmlinuz" ] || [ ! -e "${moddir}/vmlinuz" ]; then
    real="$(readlink -f "${moddir}/vmlinuz" 2>/dev/null || true)"
    if [ ! -f "${real}" ]; then
        real="$(readlink -f /boot/vmlinuz-lts)"
    fi
    cp "${real}" "${moddir}/vmlinuz.new"
    mv -f "${moddir}/vmlinuz.new" "${moddir}/vmlinuz"
fi
test -f "${moddir}/vmlinuz" && test ! -L "${moddir}/vmlinuz" && test -s "${moddir}/vmlinuz"
find /boot -mindepth 1 -maxdepth 1 -exec rm -rf {} +
# BusyBox find has no -lname, so check each link's target here.
abs=0
while IFS= read -r l; do
    case "$(readlink "${l}")" in
        /*) echo "${l} -> $(readlink "${l}")"; abs=1 ;;
    esac
done < <(find /usr/lib/modules -type l)
if [ "${abs}" -ne 0 ]; then
    echo "absolute symlinks under /usr/lib/modules break bootc" >&2
    exit 1
fi

# Initramfs with bootc's composefs root setup, as on Fedora and Debian.
# Alpine's dracut package leaves out the systemd modules, so add them from
# the matching upstream release staged by the bootc-build stage, without
# replacing anything Alpine ships. Fail early, with the list, if the systemd
# or bootc module is still missing.
up=/usr/lib/dracut/upstream-modules.d
dver="$(apk info -v | sed -nE 's/^dracut-core-([0-9.]+)-r[0-9]+$/\1/p')"
test "${dver}" = "$(cat "${up}/VERSION")"
for d in "${up}"/[0-9][0-9]*/; do
    m="$(basename "${d}")"
    if [ ! -e "/usr/lib/dracut/modules.d/${m}" ]; then
        cp -a "${d%/}" /usr/lib/dracut/modules.d/
        echo "added dracut module ${m} from upstream ${dver}"
    fi
done
rm -rf "${up}"
for m in 10systemd 51bootc; do
    if [ ! -d "/usr/lib/dracut/modules.d/${m}" ]; then
        ls /usr/lib/dracut/modules.d
        echo "dracut module ${m} is missing" >&2
        exit 1
    fi
done
mkdir -p /usr/lib/dracut/dracut.conf.d
cat > /usr/lib/dracut/dracut.conf.d/30-pinniped-bootc-units.conf <<'CONF'
systemdutildir=/usr/lib/systemd
systemdsystemconfdir=/etc/systemd/system
systemdsystemunitdir=/usr/lib/systemd/system
CONF
cat > /usr/lib/dracut/dracut.conf.d/30-pinniped-bootc.conf <<'CONF'
reproducible=yes
hostonly=no
compress=zstd
add_dracutmodules+=" systemd bootc "
# QEMU q35 virtio disks, for the CI gate, plus real SATA and NVMe.
add_drivers+=" virtio_blk virtio_pci virtio_scsi ahci nvme "
# Root, ESP and composefs file systems, whatever the build host has loaded.
filesystems+=" ext4 vfat erofs overlay "
CONF
dracut --force --kver "${kver}" "${moddir}/initramfs.img"
lsinitrd "${moddir}/initramfs.img" | grep -E 'initramfs-setup|bootc-root-setup|erofs|overlay' || true

# Files: kernel arguments for the console.
cp -a /ctx/alpine/files/. /

# Monk boots to a console login, with DHCP on any wired port.
systemctl set-default multi-user.target
mkdir -p /usr/lib/systemd/network
cat > /usr/lib/systemd/network/80-pinniped-wired.network <<'CONF'
[Match]
Type=ether
Kind=!*

[Network]
DHCP=yes
CONF
systemctl enable systemd-networkd systemd-resolved
systemctl enable serial-getty@ttyS0.service
# The serial login has to work for the boot test. Show what systemd will
# run there and check that agetty starts and links on musl.
systemctl cat serial-getty@ttyS0.service | grep -E '^(ExecStart|Type|Restart)'
getty_bin="$(systemctl cat serial-getty@ttyS0.service | sed -n 's/^ExecStart=-\{0,1\}\([^ ]*\).*/\1/p' | tail -n 1)"
# systemd 263_rc2 writes a bare `agetty` in the unit (rc1 had /usr/bin/agetty);
# systemd looks a bare name up in its own search path, so do the same.
if [[ "${getty_bin}" != /* ]]; then
    getty_name="${getty_bin}"
    getty_bin="$(PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin command -v "${getty_name}")" || {
        echo "${getty_name} from the getty unit is not in systemd's search path" >&2
        exit 1
    }
fi
ls -la "${getty_bin}" "$(readlink -f "${getty_bin}")"
"${getty_bin}" --version
ldd "$(readlink -f "${getty_bin}")" || true

# Signature policy for ghcr.io/pinniped-os, the same as every other image.
CTX=/ctx bash /ctx/signing.sh

# Identity. ID stays alpine (and ID_LIKE carries postmarketos) so apk-based
# tools keep working.
osr=/usr/lib/os-release
if [ -L "${osr}" ] || [ ! -e "${osr}" ]; then
    cp --remove-destination "$(readlink -f /etc/os-release)" "${osr}.new"
    mv "${osr}.new" "${osr}"
    ln -sf ../usr/lib/os-release /etc/os-release
fi
set_key() {
    if grep -q "^$1=" "${osr}"; then
        sed -i "s|^$1=.*|$1=\"$2\"|" "${osr}"
    else
        echo "$1=\"$2\"" >> "${osr}"
    fi
}
set_key NAME "Pinniped OS"
set_key PRETTY_NAME "Pinniped OS Monk (Alpine spike)"
set_key VARIANT "Monk on Alpine"
set_key VARIANT_ID "monk-alpine"
set_key IMAGE_ID "monk"
set_key IMAGE_VERSION "${IMAGE_VERSION:-spike}"
set_key HOME_URL "https://github.com/Pinniped-OS"
set_key BUG_REPORT_URL "https://github.com/Pinniped-OS/factory/issues"
set_key DEFAULT_HOSTNAME "pinniped"
cat "${osr}"

# bootc filesystem layout: state under /var, a read-only composefs /usr.
mkdir -p /etc/default
if [ -f /etc/default/useradd ] && grep -q '^HOME=' /etc/default/useradd; then
    sed -i 's|^HOME=.*|HOME=/var/home|' /etc/default/useradd
else
    echo 'HOME=/var/home' >> /etc/default/useradd
fi
rm -rf /home /root /usr/local /srv /opt /mnt /var/cache/* /var/log/*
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

# bootc reads the image root through a sandbox that refuses absolute
# symlinks (its lints fail with "a path led outside of the filesystem").
# Alpine uses them, for BusyBox applets among others, so rewrite every
# absolute link under /usr and /etc as the same path made relative.
set +x
n=0
while IFS= read -r l; do
    t="$(readlink "${l}")"
    case "${t}" in
        /*)
            ln -sfn "$(realpath -s -m --relative-to="$(dirname "${l}")" "${t}")" "${l}"
            n=$((n + 1))
            ;;
    esac
done < <(find /usr /etc -xdev -type l)
echo "rewrote ${n} absolute symlinks as relative"
left="$(find /usr /etc -xdev -type l -exec sh -c 'case "$(readlink "$1")" in /*) echo "$1";; esac' _ {} \;)"
if [ -n "${left}" ]; then
    echo "${left}"
    echo "absolute symlinks remain" >&2
    exit 1
fi
set -x
