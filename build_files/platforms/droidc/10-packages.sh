#!/usr/bin/env bash
# droidc overlay: what only an image running in Selkie on Android needs.
# The dev tools are in the shared base (build_files/shared/10-packages.sh).
#
# - android-tools: adb, for `droidc adb` and Wireless debugging.
# - xdg-utils: xdg-open, so links reach droidc-browser and Android's browser.
# - dbus-daemon: droidc's system bus (and its login1 stand-in on it) and the
#   user bus under systemd --user run on dbus-daemon. Fedora bootc ships only
#   dbus-broker, whose system scope needs systemd as PID 1 and root
#   (droidc docs/systemd-on-proot.md). Without it GNOME aborts at start.
# - skopeo: copies and inspects images without running them, which works
#   under droidc where podman and distrobox can't (see pinniped-droidc.sh).
# - dconf and gsettings-desktop-schemas: lock and idle defaults on every
#   droidc image, including those without GNOME Shell.
#
# Under droidc /usr is read-only, so these have to be in the image.
set -euo pipefail

dnf -y install \
    android-tools \
    dbus-daemon \
    dconf \
    gsettings-desktop-schemas \
    skopeo \
    xdg-utils
