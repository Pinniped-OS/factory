#!/usr/bin/env bash
# Debian packages the shell needs to run, plus what the nested test uses
# (Weston as the host compositor, Mesa's software renderer, Pillow).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
    dbus dbus-daemon dconf-cli dconf-service fonts-noto-core \
    libgl1-mesa-dri libegl-mesa0 libgles2 \
    qt6-wayland qt6-svg-plugins qt6-image-formats-plugins qt6-virtualkeyboard-plugin \
    qml6-module-qtquick qml6-module-qtquick-window qml6-module-qtquick-layouts \
    qml6-module-qtquick-controls qml6-module-qtquick-shapes qml6-module-qtquick-effects \
    qml6-module-qtqml-workerscript qml6-module-qtqml-models \
    qml6-module-qtwayland-compositor qml6-module-qt5compat-graphicaleffects \
    qml6-module-qtsensors qml6-module-qtquick-virtualkeyboard \
    libkf6calendarcore6 libical3t64 libaccounts-qt6-1 libdbus-glib-1-2 libqt6sql6-sqlite \
    python3-dbus python3-gi python3-pil procps weston
rm -rf /var/lib/apt/lists/*
