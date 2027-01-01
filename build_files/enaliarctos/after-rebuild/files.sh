#!/usr/bin/env bash
# The rebuilt wlmaker replaces Fedora's, so it brings back the session that
# 10-wlmaker.sh deleted and can put its settings over ours.
set -euo pipefail

: "${CTX:?CTX must be set}"
rm -f /usr/share/wayland-sessions/wlmaker.desktop
cp -a "${CTX}/system_files/enaliarctos/etc/xdg/wlmaker/." /etc/xdg/wlmaker/
