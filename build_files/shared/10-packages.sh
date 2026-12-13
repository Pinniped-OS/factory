#!/usr/bin/env bash
# Packages every Pinniped OS image carries on top of fedora-bootc: the
# everyday shell tools and a developer toolset, on Monk, Harbor, Hooded and
# every overlay alike. Anything else comes from Homebrew, Flatpak or
# distrobox. The full shared layer is tracked in factory#10. libnotify's
# notify-send shows the "update ready" notification (docs/updates.md).
set -euo pipefail

# Refresh metadata when the shared stage runs, even with a warm DNF mount.
dnf --refresh -y install \
    bash-completion \
    distrobox \
    fastfetch \
    flatpak \
    fwupd \
    htop \
    libnotify \
    tmux \
    vim-enhanced \
    \
    fd-find \
    file \
    gcc \
    gh \
    git \
    jq \
    less \
    make \
    nodejs \
    nodejs-npm \
    openssh-clients \
    pkgconf \
    procps-ng \
    python3 \
    ripgrep \
    unzip \
    which \
    zstd
