#!/usr/bin/env bash
# Packages every Pinniped OS image carries on top of fedora-bootc: the
# everyday shell tools and a developer toolset, on Monk, Harbor, Hooded and
# every overlay alike. Anything else comes from Homebrew, Flatpak or
# distrobox. The full shared layer is tracked in factory#10. libnotify's
# notify-send shows the "update ready" notification (docs/updates.md).
set -euo pipefail

# Refresh metadata when the shared stage runs, even with a warm DNF mount.
# While Fedora pushes an update, the mirrors a metalink names can hold older
# metadata than its checksums ("Usable URL not found") for a few minutes, so
# the refresh gets a few tries before the build fails.
for try in 1 2 3 4; do
    dnf --refresh makecache && break
    [[ ${try} -lt 4 ]] || { echo "dnf could not refresh its metadata in 4 tries" >&2; exit 1; }
    echo "dnf metadata refresh failed (try ${try}); waiting $((try * 60))s" >&2
    sleep $((try * 60))
done
dnf -y install \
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
