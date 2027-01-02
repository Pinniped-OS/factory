#!/usr/bin/env bash
# Flathub on every image. Apps come from Flatpak, not dnf, on a bootc
# system. /usr/share/flatpak/remotes.d is the image-owned location;
# /etc/flatpak/remotes.d stays free for the admin.
# pinniped-flathub-setup.service adds it as a system remote on first boot.
# Under droidc there's no systemd, so the droidc overlay adds it as a user
# remote on the first login instead.
set -euo pipefail

mkdir -p /usr/share/flatpak/remotes.d
curl --fail --silent --show-error --location \
    --retry 5 --retry-all-errors \
    --output /usr/share/flatpak/remotes.d/flathub.flatpakrepo \
    https://dl.flathub.org/repo/flathub.flatpakrepo
grep -q '^\[Flatpak Repo\]' /usr/share/flatpak/remotes.d/flathub.flatpakrepo

systemctl enable pinniped-flathub-setup.service
