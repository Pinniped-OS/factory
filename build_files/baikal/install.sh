#!/usr/bin/env bash
# Baikal, the watch image: what AsteroidOS's shell needs from Debian to run
# (factory#398). debian/build.sh runs this after the parts every Debian
# image shares; droidc.sh adds the shell itself.
set -euo pipefail

# Qt and the QML modules the shell and its watch faces import, Mesa for
# drawing without a GPU, and the libraries the Nemo plugins link to.
apt-get install -y --no-install-recommends \
    dbus-user-session dconf-cli dconf-service fonts-noto-core \
    libgl1-mesa-dri libegl-mesa0 libgles2 \
    qt6-wayland qt6-svg-plugins qt6-image-formats-plugins qt6-virtualkeyboard-plugin \
    qml6-module-qtquick qml6-module-qtquick-window qml6-module-qtquick-layouts \
    qml6-module-qtquick-controls qml6-module-qtquick-shapes qml6-module-qtquick-effects \
    qml6-module-qtqml-workerscript qml6-module-qtqml-models \
    qml6-module-qtwayland-compositor qml6-module-qt5compat-graphicaleffects \
    qml6-module-qtsensors qml6-module-qtquick-virtualkeyboard \
    libkf6calendarcore6 libical3t64 libaccounts-qt6-1 libdbus-glib-1-2 libqt6sql6-sqlite

# Debian's base image has no locale set, and Qt wants UTF-8.
echo 'LANG=C.UTF-8' > /etc/default/locale
