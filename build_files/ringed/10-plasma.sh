#!/usr/bin/env bash
# Ringed: the KDE Plasma desktop.
set -euo pipefail

dnf -y group install \
    kde-desktop \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

dnf -y install \
    sddm \
    flatpak \
    plasma-discover \
    plasma-discover-flatpak \
    konsole

# The Plasma session is what SDDM starts, so it has to be there.
[[ -f /usr/share/wayland-sessions/plasma.desktop ]] || {
    echo "No Plasma Wayland session in /usr/share/wayland-sessions" >&2
    ls /usr/share/wayland-sessions/ >&2 || true
    exit 1
}

systemctl enable sddm.service
systemctl set-default graphical.target
