#!/usr/bin/env bash
# droidc overlay: tools a tester needs inside Selkie's terminal. Under droidc the guest runs as the Android app's
# uid under proot with /usr read-only, so nothing can be added with dnf
# later: what a tester needs has to be in the image (or come from
# Homebrew, which lives under /home).
set -euo pipefail

dnf -y install \
    android-tools \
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
    xdg-utils \
    zstd
