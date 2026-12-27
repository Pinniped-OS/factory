#!/usr/bin/env bash
# Baikal under droidc: AsteroidOS's shell in a window of Selkie's compositor.
# debian/droidc.sh runs this on baikal:forky-droidc only.
set -euo pipefail

# The shell, from the baikal-shell build stage.
tar -xf /pkgs/baikal-shell/shell.tar -C /
ldconfig
test -x /usr/bin/asteroid-launcher
if ldd /usr/bin/asteroid-launcher | grep 'not found'; then
    echo "asteroid-launcher is missing libraries" >&2
    exit 1
fi

# What asteroid-machine-config writes on a watch. Every Wear OS watch so far
# is round, and the shell reads that here, not from the display.
install -d /etc/asteroid
cat > /etc/asteroid/machine.conf <<'CONF'
[Display]
ROUND = true

[Capabilities]
HAS_WLAN = false
HAS_SPEAKER = false

[Identity]
MACHINE = baikal
CONF

# What droidc runs. The shell is a compositor for its own apps, so it gets
# a socket name of its own: by default it takes WAYLAND_DISPLAY, the host's.
# It shows its window only once mce says the display is on, so the stand-in
# starts first; droidc's system bus doesn't start services on demand.
cat > /usr/libexec/pinniped-os/baikal-session <<'SESSION'
#!/bin/sh
set -eu
/usr/libexec/pinniped-os/baikal-mce &
export QT_QPA_PLATFORM=wayland
export QT_WAYLAND_DISABLE_WINDOWDECORATION=1
export QT_ENABLE_HIGHDPI_SCALING=0
exec asteroid-launcher --wayland-socket-name baikal-0
SESSION
chmod 0755 /usr/libexec/pinniped-os/baikal-session

install -d /usr/share/wayland-sessions
cat > /usr/share/wayland-sessions/asteroid.desktop <<'ENTRY'
[Desktop Entry]
Name=Asteroid
Comment=AsteroidOS's watch shell
Exec=/usr/libexec/pinniped-os/baikal-session
Type=Application
DesktopNames=Asteroid
X-Droidc-Renderer=wayland
X-Droidc-Exec=/usr/libexec/pinniped-os/baikal-session
X-Droidc-FormFactors=watch
ENTRY

# Android has already asked for the language and the time, and it owns
# pairing, so the shell's first-run setup is marked done.
cat > /etc/dconf/db/pinniped-droidc.d/10-baikal <<'KEYS'
[org/asteroidos/launcher]
firstRunDone=true
KEYS
dconf update
