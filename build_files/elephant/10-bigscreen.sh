#!/usr/bin/env bash
# Elephant: Plasma Bigscreen, a 10-foot interface for TVs and set-top boxes,
# driven by a remote, a game controller or HDMI-CEC.
set -euo pipefail

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

dnf -y install \
    plasma-bigscreen \
    sddm \
    flatpak \
    plasma-discover \
    plasma-discover-flatpak

# Remote control and media extras, best effort.
optional=(
    plasma-remotecontrollers
    aura-browser
    plank-player
    kdeconnectd
    xdg-desktop-portal-kde
    libcec
)
dnf -y install --skip-unavailable "${optional[@]}"

missing=()
for pkg in "${optional[@]}"; do
    rpm -q "${pkg}" >/dev/null 2>&1 || missing+=("${pkg}")
done
if ((${#missing[@]})); then
    echo "Not available in this Fedora release, skipped: ${missing[*]}"
fi

echo "Wayland sessions:"
ls /usr/share/wayland-sessions/
compgen -G '/usr/share/wayland-sessions/plasma-bigscreen*.desktop' >/dev/null || {
    echo "No Plasma Bigscreen session in /usr/share/wayland-sessions" >&2
    exit 1
}

# plasma-workspace also ships the desktop session, plasma.desktop. Take it
# out so the plasma-bigscreen session is the only one and SDDM always starts it.
rm -f /usr/share/wayland-sessions/plasma.desktop
echo "Sessions left:"
ls /usr/share/wayland-sessions/

systemctl enable sddm.service
systemctl set-default graphical.target
