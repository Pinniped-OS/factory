#!/usr/bin/env bash
# Enaliarctos for droidc: wlmaker, nested in Selkie's compositor.
set -euo pipefail
: "${CTX:?CTX must be set}"
here=$(cd "$(dirname "$0")" && pwd)

dnf -y install wlr-randr

entry=/usr/share/wayland-sessions/enaliarctos.desktop
sed -i '/^X-Droidc-/d' "${entry}"
cat >> "${entry}" <<'KEYS'
X-Droidc-Renderer=wayland
X-Droidc-Exec=/usr/libexec/pinniped-os/droidc-nested-session {width} {height} {scale} /usr/libexec/pinniped-os/enaliarctos-session
X-Droidc-FormFactors=tablet;desktop
KEYS
grep -E '^(Exec|DesktopNames|X-Droidc-)' "${entry}"

python3 "${here}/settings.py" /etc/xdg/wlmaker
# One tap opens a file or folder.
python3 "${CTX}/build_files/xfconf-default.py" thunar /misc-single-click bool true
# Android owns Bluetooth, and droidc answers polkit itself: a helper for either
# would only say that it can't start.
sed -i '/^start blueman-applet$/d; /^for agent in .*polkit/,/^done$/d' /usr/libexec/pinniped-os/enaliarctos-start
bash -n /usr/libexec/pinniped-os/enaliarctos-start
