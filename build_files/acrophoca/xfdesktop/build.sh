#!/usr/bin/env bash
# Fedora's xfdesktop, with Wayland support. It is built in when gtk-layer-shell
# is there, which Fedora 45's spec doesn't ask for, so Fedora's exits with
# "xfdesktop was not built with Wayland support": no wallpaper and no icons.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
exec "${here}/../../rebuild-fedora-rpm.sh" xfdesktop \
    --requires gtk-layer-shell-devel --links libgtk-layer-shell.so
