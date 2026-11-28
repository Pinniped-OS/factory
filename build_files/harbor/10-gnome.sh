#!/usr/bin/env bash
# Harbor: the GNOME desktop.
set -euo pipefail

dnf -y group install \
    gnome-desktop \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

dnf -y install \
    flatpak \
    gnome-software \
    ptyxis

systemctl enable gdm.service
systemctl set-default graphical.target
