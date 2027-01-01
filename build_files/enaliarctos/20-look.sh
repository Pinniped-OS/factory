#!/usr/bin/env bash
# Enaliarctos's look: icons, pointers, wallpaper and themes, and the settings
# to go with them. build.sh copied system_files/enaliarctos before the
# packages were installed, and some of its files replace theirs, so copy it
# again.
set -euo pipefail

: "${CTX:?CTX must be set}"
cp -a "${CTX}/system_files/enaliarctos/." /
# The dock's pictures and the wallpaper are drawn from SVG by GdkPixbuf.
dnf -y install python3-gobject librsvg2
PYTHONDONTWRITEBYTECODE=1 python3 "${CTX}/build_files/enaliarctos/theme/make.py" /
gtk-update-icon-cache --force /usr/share/icons/Enaliarctos
glib-compile-schemas --strict /usr/share/glib-2.0/schemas
