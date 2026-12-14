#!/usr/bin/env bash
# Surface overlay: the userspace the linux-surface kernel needs (factory#86).
#
# - iptsd turns the IPTS and ITHC touch and pen data into input events. It
#   needs no enabling: its udev rule starts iptsd@<hidraw>.service for each
#   touch controller iptsd-check-device accepts.
# - libwacom from the same Copr carries linux-surface's tablet data, so
#   libinput knows the Surface pens and touch screens. It is older than
#   Fedora's (the ABI is the same soname and symbol versions), so this is a
#   downgrade too.
# - libcamera and its PipeWire plugin from Fedora, for the cameras the Pro 4
#   to 6, Book 1 and 2 and Go 1 and 2 have (docs/hardware.md).
set -euo pipefail

# shellcheck source=build_files/platforms/surface/lib/surface.sh
source "${CTX:-/ctx}/build_files/platforms/surface/lib/surface.sh"

surface_arch_supported

dnf -y install --from-repo="${SURFACE_REPO}" iptsd

# Every libwacom package the image has must move together: libwacom-utils
# and libwacom require libwacom-data and libwacom of their exact version.
wacom=(libwacom libwacom-data)
if rpm -q libwacom-utils >/dev/null 2>&1; then
    wacom+=(libwacom-utils)
fi
if rpm -q libwacom >/dev/null 2>&1; then
    dnf -y distro-sync --repo="${SURFACE_REPO}" --repo=fedora --repo=updates "${wacom[@]}"
else
    dnf -y install --from-repo="${SURFACE_REPO}" "${wacom[@]}"
fi

dnf -y install libcamera libcamera-ipa pipewire-plugin-libcamera
