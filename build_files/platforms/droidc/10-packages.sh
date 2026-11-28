#!/usr/bin/env bash
# droidc overlay: what only an image running in Selkie on Android needs.
# The dev tools are in the shared base (build_files/shared/10-packages.sh).
#
# - android-tools: adb, for `droidc adb` and Wireless debugging.
# - xdg-utils: xdg-open, so links reach droidc-browser and Android's browser.
#
# Under droidc /usr is read-only, so these have to be in the image.
set -euo pipefail

dnf -y install \
    android-tools \
    xdg-utils
