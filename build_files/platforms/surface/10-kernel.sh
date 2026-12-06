#!/usr/bin/env bash
# Surface overlay: replace Fedora's kernel with the linux-surface kernel from
# the Fedora Mobility SIG's Surface Copr (factory#86). It carries the Surface
# Aggregator (keyboard, battery, tablet mode on newer models), IPTS and ITHC
# touch and pen, and the other linux-surface patches Fedora doesn't have.
#
# The Copr's kernel follows linux-surface out of tree and is usually older
# than Fedora's, so this is a downgrade by design. The repository's priority
# and --from-repo pick it anyway; 90-checks.sh fails the build if Fedora's
# kernel is what ended up installed.
#
# The kernel swap is the same as build_files/platforms/sdm845/10-kernel.sh.
set -euo pipefail

# shellcheck source=build_files/platforms/surface/lib/surface.sh
source "${CTX:-/ctx}/build_files/platforms/surface/lib/surface.sh"

surface_arch_supported

# The vendored key must be the one pinned in lib/surface.sh, and only that,
# before dnf imports it from the repository file.
gnupg="$(mktemp -d)"
keys="$(GNUPGHOME="${gnupg}" gpg --batch --quiet --show-keys --with-colons "${SURFACE_KEY}" 2>/dev/null)"
rm -rf "${gnupg}"
pubs="$(grep -c '^pub:' <<< "${keys}" || true)"
fpr="$(awk -F: '/^pub:/ { want = 1; next } want && /^fpr:/ { print $10; want = 0 }' <<< "${keys}")"
if [[ "${pubs}" != 1 || "${fpr}" != "${SURFACE_FINGERPRINT}" ]]; then
    echo "${SURFACE_KEY}: expected one key, ${SURFACE_FINGERPRINT}; found ${pubs:-0}: ${fpr:-none}" >&2
    exit 1
fi

dnf -y remove \
    kernel \
    kernel-core \
    kernel-modules \
    kernel-modules-core \
    kernel-modules-extra
rm -rf /usr/lib/modules/*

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
dnf -y install --from-repo="${SURFACE_REPO}" "${SURFACE_KERNEL_PACKAGES[@]}"
for hook in "${stubbed[@]}"; do
    mv -f "${hooks}/${hook}.pinniped" "${hooks}/${hook}"
done

# The other kernel-install plugins still ran and copied the kernel and a BLS
# entry into /boot. bootc owns /boot and writes it at install and upgrade
# from /usr/lib/modules; the base image ships it empty, and so must we.
find /boot -mindepth 1 -delete

# Build the initramfs the way bootc expects: generic, with the ostree module.
mapfile -t kvers < <(ls /usr/lib/modules)
[[ ${#kvers[@]} -eq 1 ]] || { echo "expected one kernel, found: ${kvers[*]}" >&2; exit 1; }
kver="${kvers[0]}"
DRACUT_NO_XATTR=1 dracut --no-hostonly --kver "${kver}" --reproducible --zstd \
    --add ostree -f "/usr/lib/modules/${kver}/initramfs.img"
chmod 0600 "/usr/lib/modules/${kver}/initramfs.img"

rpm -q --qf '%{NAME} %{VERSION}-%{RELEASE}, %{VENDOR}\n' kernel-core
