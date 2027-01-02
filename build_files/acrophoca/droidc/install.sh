#!/usr/bin/env bash
# Acrophoca for droidc: Xfce on labwc, nested in Selkie's compositor.
set -euo pipefail
: "${CTX:?CTX must be set}"
here=$(cd "$(dirname "$0")" && pwd)

dnf -y install wlr-randr
install -m 0755 "${here}/acrophoca-droidc-session" "${here}/acrophoca-droidc-start" /usr/libexec/pinniped-os/

entry=/usr/share/wayland-sessions/xfce-wayland.desktop
sed -i '/^X-Droidc-/d' "${entry}"
cat >> "${entry}" <<'KEYS'
X-Droidc-Renderer=wayland
X-Droidc-Exec=/usr/libexec/pinniped-os/acrophoca-droidc-session {width} {height} {scale}
X-Droidc-FormFactors=tablet;desktop
KEYS
grep -E '^(Exec|DesktopNames|X-Droidc-)' "${entry}"

# Android owns the screen, the battery and Bluetooth, and droidc answers polkit
# itself. Each of these would blank Selkie's window or say that it can't start.
for name in xfce4-power-manager blueman xfce-polkit; do
    file=/etc/xdg/autostart/${name}.desktop
    [[ -f "${file}" ]] || continue
    sed -i '/^Hidden=/d; /^\[Desktop Entry\]$/a Hidden=true' "${file}"
done

xfconf() { python3 "${CTX}/build_files/xfconf-default.py" "$@"; }
# The guest has no password to unlock with, and can't suspend.
xfconf xfce4-session \
    /general/LockCommand string /usr/bin/true \
    /shutdown/LockScreen bool false \
    /shutdown/ShowSuspend bool false \
    /shutdown/ShowHibernate bool false \
    /shutdown/ShowHybridSleep bool false
# One tap opens an icon.
xfconf xfce4-desktop /desktop-icons/single-click bool true
xfconf thunar /misc-single-click bool true
