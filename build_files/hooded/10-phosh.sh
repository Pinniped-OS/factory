#!/usr/bin/env bash
# Hooded: the Phosh mobile shell for phones and small touch screens.
#
# Phosh replaces GNOME Shell; the apps are the adaptive GNOME ones.
# GDM's GNOME Shell greeter brings a desktop session and a second login.
# phrog uses Phosh's lock-screen UI with greetd and supports multiple users.
set -euo pipefail

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

# The shell, its compositor, the login screen and the phone stack.
dnf -y install \
    phosh \
    phoc \
    greetd \
    phrog \
    gnome-backgrounds \
    feedbackd \
    ModemManager \
    NetworkManager-wwan \
    iio-sensor-proxy \
    flatpak \
    xdg-desktop-portal-wlr \
    gnome-software

# Mobile extras. Fedora's package set moves between releases, so these are
# best effort; the build log lists any that were not available.
optional=(
    stevia
    squeekboard
    phosh-osk-stub
    phosh-mobile-settings
    gnome-control-center
    calls
    chatty
    gnome-contacts
    gnome-clocks
    gnome-weather
    gnome-console
    gnome-text-editor
    nautilus
    xdg-desktop-portal-gnome
    xdg-desktop-portal-gtk
    geoclue2
)
dnf -y install --skip-unavailable "${optional[@]}"

glib-compile-schemas --strict /usr/share/glib-2.0/schemas

missing=()
for pkg in "${optional[@]}"; do
    rpm -q "${pkg}" >/dev/null 2>&1 || missing+=("${pkg}")
done
if ((${#missing[@]})); then
    echo "Not available in this Fedora release, skipped: ${missing[*]}"
fi

# A phone needs an on-screen keyboard. Stevia is the current name of
# phosh-osk-stub; squeekboard is the older keyboard.
osks=(stevia phosh-osk-stub squeekboard)
osk=""
for pkg in "${osks[@]}"; do
    if rpm -q "${pkg}" >/dev/null 2>&1; then osk="${pkg}"; break; fi
done
if [[ -z "${osk}" ]]; then
    echo "No on-screen keyboard: none of ${osks[*]} is installed" >&2
    dnf -q repoquery --whatprovides '*osk*' 2>/dev/null || true
    dnf -q search keyboard 2>/dev/null | grep -iE 'osk|screen|phosh' || true
    exit 1
fi
echo "On-screen keyboard: ${osk}"

# GDM's own login screen needs GNOME Shell, which brings gnome.desktop (and
# on some releases gnome-classic and the Xorg sessions) with it. On a phone
# GDM would then start GNOME whenever a user's AccountsService record names
# it, as one carried over from another image does. Phosh must be the only
# session.
# xsessions may not exist; find over a missing directory fails, and set -e
# would end the build, so only list the directories that are there.
session_dirs=()
for d in /usr/share/wayland-sessions /usr/share/xsessions; do
    [[ -d "${d}" ]] && session_dirs+=("${d}")
done
find "${session_dirs[@]}" -name '*.desktop' ! -name 'phosh.desktop' -print -delete
echo "Wayland sessions:"
ls /usr/share/wayland-sessions/
sessions=$(find "${session_dirs[@]}" -name '*.desktop')
if [[ "${sessions}" != "/usr/share/wayland-sessions/phosh.desktop" ]]; then
    echo "Phosh must be the only session, found: ${sessions:-none}" >&2
    exit 1
fi

systemctl enable phrog.service
systemctl enable ModemManager.service || true
systemctl set-default graphical.target
