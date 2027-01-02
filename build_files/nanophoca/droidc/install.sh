#!/usr/bin/env bash
# Nanophoca for droidc: NugDesk and its labwc, nested in Selkie's compositor.
# NugDesk picks its own pixels' size from the window's, so the scale is for the
# other programs.
set -euo pipefail
: "${CTX:?CTX must be set}"
here=$(cd "$(dirname "$0")" && pwd)

entry=/usr/share/wayland-sessions/nugdesk.desktop
sed -i '/^X-Droidc-/d' "${entry}"
cat >> "${entry}" <<'KEYS'
X-Droidc-Renderer=wayland
X-Droidc-Exec=/usr/libexec/pinniped-os/droidc-nested-session {width} {height} {scale} /usr/libexec/nugdesk/nugdesk-session
X-Droidc-FormFactors=tablet;desktop
KEYS
grep -E '^(Exec|DesktopNames|X-Droidc-)' "${entry}"

install -m 0755 "${here}/autostart" /etc/xdg/nugdesk/autostart
