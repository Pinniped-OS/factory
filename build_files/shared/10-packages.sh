#!/usr/bin/env bash
# Packages every Pinniped OS image carries on top of fedora-bootc.
# Kept small on purpose; the full shared layer is tracked in factory#10.
set -euo pipefail

dnf -y install \
    bash-completion \
    distrobox \
    fwupd \
    git-core \
    htop \
    tmux \
    vim-enhanced
