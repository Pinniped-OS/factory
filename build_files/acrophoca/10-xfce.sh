#!/usr/bin/env bash
# Acrophoca: a mid-90s style desktop. Xfce's Wayland session on labwc.
set -euo pipefail

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

# The desktop, package by package: Fedora's xfce-desktop group brings LightDM,
# xfwm4 and X11 helpers that the Wayland session doesn't use.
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
    mousepad \
    ristretto \
    gvfs \
    gvfs-mtp \
    gvfs-smb \
    network-manager-applet \
    gnome-keyring \
    gnome-keyring-pam \
    flatpak \
    xdg-desktop-portal-gtk \
    xdg-desktop-portal-wlr \
    greetd \
    gtkgreet

# Best effort; the build log lists any that Fedora doesn't have.
optional=(
    atril
    blueman
    engrampa
    firefox
    galculator
    xfce-polkit
    xfce4-screensaver
    gtklock
    squeekboard
    wvkbd
    wlr-randr
    grim
    tango-icon-theme
    elementary-xfce-icon-theme
    cage
    regreet
    tuigreet
)
dnf -y install --skip-unavailable "${optional[@]}"
missing=()
for pkg in "${optional[@]}"; do
    rpm -q "${pkg}" >/dev/null 2>&1 || missing+=("${pkg}")
done
if ((${#missing[@]})); then
    echo "Not available in this Fedora release, skipped: ${missing[*]}"
fi

ls /usr/share/wayland-sessions/ /usr/share/xsessions/ 2>/dev/null || true
cat /usr/share/wayland-sessions/*.desktop
rpm -ql greetd gtkgreet labwc | grep -vE '/(doc|man|locale|licenses)/'
cat /etc/greetd/*.toml /usr/lib/systemd/system/greetd.service
ls -R /etc/xdg/xfce4 /usr/share/xfce4/labwc 2>/dev/null || true
ls /usr/share/xdg-desktop-portal /usr/share/xdg-desktop-portal/portals
rpm -q --whatrequires lightdm xfwm4 xorg-x11-server-Xorg || true
systemctl enable greetd.service
systemctl set-default graphical.target
