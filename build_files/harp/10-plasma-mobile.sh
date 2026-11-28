#!/usr/bin/env bash
# Harp: Plasma Mobile for phones and tablets.
#
# Plasma Mobile replaces the Plasma desktop shell; the apps are KDE's
# Kirigami ones, which adapt to small screens. SDDM is the login screen,
# so the image works on any device and does not assume a fixed user.
set -euo pipefail

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

# The shell, the login screen and the phone stack.
dnf -y install \
    plasma-mobile \
    sddm \
    feedbackd \
    ModemManager \
    NetworkManager-wwan \
    iio-sensor-proxy \
    flatpak \
    plasma-discover \
    plasma-discover-flatpak

# Mobile apps and extras. Fedora's package set moves between releases, so
# these are best effort; the build log lists any that were not available.
optional=(
    plasma-mobile-settings
    plasma-nm-mobile
    plasma-keyboard
    maliit-keyboard
    plasma-dialer
    spacebar
    angelfish
    qmlkonsole
    kclock
    kweather
    kalk
    koko
    plasma-settings
    xdg-desktop-portal-kde
    geoclue2
)
dnf -y install --skip-unavailable "${optional[@]}"

missing=()
for pkg in "${optional[@]}"; do
    rpm -q "${pkg}" >/dev/null 2>&1 || missing+=("${pkg}")
done
if ((${#missing[@]})); then
    echo "Not available in this Fedora release, skipped: ${missing[*]}"
fi

# A phone needs an on-screen keyboard.
if ! rpm -q plasma-keyboard >/dev/null 2>&1 && ! rpm -q maliit-keyboard >/dev/null 2>&1; then
    echo "No on-screen keyboard: neither plasma-keyboard nor maliit-keyboard is installed" >&2
    exit 1
fi

echo "Wayland sessions:"
ls /usr/share/wayland-sessions/
compgen -G '/usr/share/wayland-sessions/plasma-mobile*.desktop' >/dev/null || {
    echo "No Plasma Mobile session in /usr/share/wayland-sessions" >&2
    exit 1
}

# plasma-workspace also ships the desktop session, plasma.desktop. Take it
# out so the plasma-mobile session is the only one and SDDM always starts it.
rm -f /usr/share/wayland-sessions/plasma.desktop
echo "Sessions left:"
ls /usr/share/wayland-sessions/

systemctl enable sddm.service
systemctl enable ModemManager.service || true
systemctl set-default graphical.target
