#!/usr/bin/env bash
# Debian packages the build needs.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
    build-essential git ca-certificates pkg-config cmake ninja-build \
    autoconf automake libtool libtool-bin bison flex check doxygen \
    extra-cmake-modules dpkg-dev \
    qt6-base-dev qt6-base-private-dev qt6-base-dev-tools \
    qt6-declarative-dev qt6-declarative-private-dev \
    qt6-wayland-dev qt6-wayland-private-dev qt6-wayland-dev-tools \
    qt6-sensors-dev qt6-svg-dev qt6-shadertools-dev qt6-5compat-dev \
    qt6-tools-dev qt6-tools-dev-tools qt6-l10n-tools qt6-virtualkeyboard-dev \
    libwayland-dev wayland-protocols libegl-dev libgles-dev libdrm-dev libffi-dev libxkbcommon-dev \
    libglib2.0-dev libdbus-1-dev libdbus-glib-1-dev libdconf-dev \
    libcrypt-dev libpcre2-dev libsqlite3-dev libxml2-dev \
    libkf6calendarcore-dev libical-dev libaccounts-qt6-dev uuid-dev libsystemd-dev libudev-dev libkmod-dev libcap-dev tzdata
