#!/usr/bin/env bash
# Ship Flathub as a system remote. Apps come from Flatpak, not dnf, on a
# bootc system. /usr/share/flatpak/remotes.d is the image-owned location
# flatpak reads; /etc/flatpak/remotes.d stays free for the admin.
set -euo pipefail

mkdir -p /usr/share/flatpak/remotes.d
curl --fail --silent --show-error --location --retry 3 \
    --output /usr/share/flatpak/remotes.d/flathub.flatpakrepo \
    https://dl.flathub.org/repo/flathub.flatpakrepo
