#!/usr/bin/env bash
# Caspian under droidc: the card shell in a window of Selkie's compositor.
# build_files/platforms/droidc/20-session.sh runs this on caspian:45-droidc.
# It sits beside its files, not in build_files/caspian/, where build.sh
# would run it on caspian:45 too.
#
# On the generic image the webOS services are system units and the
# compositor owns the display. droidc has no systemd as PID 1, only the
# user's manager, and the display is Android's. So here:
#
# - The services run as user units, made from the packaged system units
#   (droidc/user-units.py), under caspian-session.target.
# - The compositor draws through Qt's Wayland platform in Selkie's
#   compositor, at the size of its window (droidc/product.env).
# - Nothing manages hardware Android owns: no ConnMan, oFono, telephony,
#   battery or sleep service. The network is Android's.
set -euo pipefail

src="${CTX}/build_files/caspian/droidc"
libexec=/usr/libexec/pinniped-os
user_units=/usr/lib/systemd/user

install -D -m 0755 -t "${libexec}" "${src}/caspian-env" "${src}/caspian-nest" \
    "${src}/caspian-droidc-session"

python3 "${src}/user-units.py" /usr/lib/systemd/system "${user_units}"
install -m 0644 "${src}/surface-manager-daemon.service" "${user_units}/surface-manager-daemon.service"

# surface-manager.sh must still read product.env, or the compositor would
# look for a display of its own.
grep -q '/etc/surface-manager.d/product.env' /usr/bin/surface-manager.sh
install -m 0644 "${src}/product.env" /etc/surface-manager.d/product.env

mkdir -p /usr/share/wayland-sessions
cat > /usr/share/wayland-sessions/caspian.desktop <<'ENTRY'
[Desktop Entry]
Name=Caspian
Comment=The LuneOS card shell
Exec=/usr/libexec/pinniped-os/caspian-droidc-session
Type=Application
DesktopNames=LuneOS
X-Droidc-Renderer=wayland
X-Droidc-Exec=/usr/libexec/pinniped-os/caspian-droidc-session {width} {height} {scale}
X-Droidc-FormFactors=phone;tablet
ENTRY
cat /usr/share/wayland-sessions/caspian.desktop
