#!/usr/bin/env bash
# Ringed: the KDE Plasma desktop.
set -euo pipefail

dnf -y group install \
    kde-desktop \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

# Fedora 45's kde-desktop group brings Plasma Login Manager, the login
# screen Fedora KDE ships, so Ringed uses that rather than SDDM.
dnf -y install \
    plasma-login-manager \
    flatpak \
    plasma-discover \
    plasma-discover-flatpak \
    konsole

# The Plasma session is what the login screen starts, so it has to be there.
[[ -f /usr/share/wayland-sessions/plasma.desktop ]] || {
    echo "No Plasma Wayland session in /usr/share/wayland-sessions" >&2
    ls /usr/share/wayland-sessions/ >&2 || true
    exit 1
}

systemctl enable plasmalogin.service
systemctl set-default graphical.target
