#!/usr/bin/env bash
# Enaliarctos: a late-80s workstation style desktop. wlmaker, a Wayland take
# on Window Maker, draws the windows, the dock and the menus. It is a window
# manager and no more, so the rest is chosen here: Xfce's small GTK programs,
# which take the theme well, and a row of status tiles from waybar.
set -euo pipefail

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

dnf -y install \
    wlmaker \
    waybar \
    swaybg \
    gtklock \
    xorg-x11-server-Xwayland \
    Thunar \
    thunar-volman \
    thunar-archive-plugin \
    tumbler \
    xfce4-appfinder \
    xfce4-terminal \
    xfce4-notifyd \
    xfce4-screenshooter \
    xfce4-taskmanager \
    mousepad \
    ristretto \
    gvfs \
    gvfs-mtp \
    gvfs-smb \
    network-manager-applet \
    nm-connection-editor \
    pavucontrol \
    brightnessctl \
    gnome-keyring \
    gnome-keyring-pam \
    liberation-sans-fonts \
    liberation-mono-fonts \
    adwaita-icon-theme \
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
    wdisplays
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

# wlmaker's own session has none of the setup in enaliarctos-session.
find /usr/share/wayland-sessions /usr/share/xsessions -name '*.desktop' \
    ! -name 'enaliarctos.desktop' -print -delete 2> /dev/null || true
