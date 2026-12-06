#!/usr/bin/env bash
# Harbor: the GNOME desktop.
set -euo pipefail

# Bazaar is the software center (factory#194), but Fedora's gnome-desktop group
# lists gnome-software as a mandatory package, so leave it out here.
dnf -y group install \
    --exclude=gnome-software \
    gnome-desktop \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

dnf -y install \
    flatpak \
    ptyxis

systemctl enable gdm.service
systemctl set-default graphical.target
