#!/usr/bin/env bash
# Acrophoca: a mid-90s style desktop. Xfce's Wayland session on labwc.
#
# Named package by package rather than through Fedora's xfce-desktop group,
# which brings LightDM, xfwm4 and other X11 parts that the Wayland session
# doesn't use.
set -euo pipefail

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

dnf -y install \
    labwc \
    xorg-x11-server-Xwayland \
    xfce4-session \
    xfce4-session-wayland-session \
    xfce4-panel \
    xfce4-settings \
    xfconf \
    xfdesktop \
    Thunar \
    thunar-volman \
    thunar-archive-plugin \
    tumbler \
    xfce4-appfinder \
    xfce4-terminal \
    xfce4-notifyd \
    xfce4-pulseaudio-plugin \
    xfce4-power-manager \
    xfce4-screenshooter \
    xfce4-taskmanager \
    gtklock \
    mousepad \
    ristretto \
    gvfs \
    gvfs-mtp \
    gvfs-smb \
    network-manager-applet \
    gnome-keyring \
    gnome-keyring-pam \
    liberation-sans-fonts \
    liberation-mono-fonts \
    /usr/bin/dbus-update-activation-environment \
    flatpak \
    xdg-desktop-portal-gtk \
    xdg-desktop-portal-wlr

# Smaller things that Fedora may drop; the build log lists any it lacks.
optional=(
    atril
    blueman
    engrampa
    firefox
    galculator
    tango-icon-theme
    elementary-xfce-icon-theme
    xfce-polkit
)
dnf -y install --skip-unavailable "${optional[@]}"
missing=()
for pkg in "${optional[@]}"; do
    rpm -q "${pkg}" > /dev/null 2>&1 || missing+=("${pkg}")
done
if ((${#missing[@]})); then
    echo "Not available in this Fedora release, skipped: ${missing[*]}"
fi

# labwc's own session has no panel and no desktop, and Xfce's X11 one has no X
# server here: the Wayland session is the only one the login window offers.
find /usr/share/wayland-sessions /usr/share/xsessions -name '*.desktop' \
    ! -name 'xfce-wayland.desktop' -print -delete 2> /dev/null || true
[[ -f /usr/share/wayland-sessions/xfce-wayland.desktop ]] || {
    echo "No Xfce Wayland session" >&2
    ls /usr/share/wayland-sessions/ >&2 || true
    exit 1
}
