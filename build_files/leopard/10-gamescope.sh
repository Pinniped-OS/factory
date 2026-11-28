#!/usr/bin/env bash
# Leopard: a Steam game mode session on gamescope, for handhelds and TVs.
#
# Scaffold. Steam comes from Fedora's own third-party repository
# (rpmfusion-nonfree-steam, shipped disabled by fedora-workstation-repositories)
# and runs in Big Picture under gamescope. The full gamescope-session port,
# with return-to-desktop and Steam Deck tuning, is Pinniped-OS/packages#2.
# Steam is x86_64 only, so Leopard is too.
set -euo pipefail

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

dnf -y install \
    gamescope \
    gdm \
    flatpak \
    mesa-dri-drivers \
    mesa-vulkan-drivers \
    vulkan-loader \
    fedora-workstation-repositories

dnf -y --enablerepo=rpmfusion-nonfree-steam install steam

# Best-effort extras for handhelds.
optional=(mangohud steam-devices)
dnf -y --enablerepo=rpmfusion-nonfree-steam install --skip-unavailable "${optional[@]}"

# Leave the Steam repository off at runtime, as Fedora ships it; bootc
# images update by image, not by dnf.
dnf config-manager setopt rpmfusion-nonfree-steam.enabled=0 || true

[[ -x /usr/bin/gamescope ]] || { echo "gamescope is missing" >&2; exit 1; }
[[ -x /usr/bin/steam ]] || { echo "steam is missing" >&2; exit 1; }

systemctl enable gdm.service
systemctl set-default graphical.target
