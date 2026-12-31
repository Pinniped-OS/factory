#!/usr/bin/env bash
# Weddell under droidc: Lomiri in a window of Selkie's compositor.
# debian/droidc.sh runs this on weddell:forky-droidc only.
set -euo pipefail

# Mir's Wayland platform draws in the host's compositor. Weddell's own qtmir
# (install.sh) follows that window's size, and its own build of that platform
# (mir/build.sh) survives two size changes close together.
apt-get install -y --no-install-recommends mir-platform-graphics-wayland /pkgs/mir/*.deb
dpkg-query -W -f='${Package} ${Version}\n' 'mir-platform-graphics-wayland*' | grep '+pinniped1$'

# What droidc runs: name the host's display to Mir, and size Lomiri's grid
# unit (8 pixels at scale 1) from Android's scale.
cat > /usr/libexec/pinniped-os/lomiri-droidc-session <<'SESSION'
#!/bin/sh
# Usage: lomiri-droidc-session SCALE
set -eu
export MIR_SERVER_PLATFORM_DISPLAY_LIBS=mir:wayland
export MIR_SERVER_WAYLAND_HOST="${WAYLAND_DISPLAY:-wayland-0}"
GRID_UNIT_PX=$(awk -v s="${1:-1}" 'BEGIN { g = int(8 * s + 0.5); print (g < 8 ? 8 : g) }')
export GRID_UNIT_PX
exec dm-lomiri-session
SESSION
chmod 0755 /usr/libexec/pinniped-os/lomiri-droidc-session

entry=/usr/share/wayland-sessions/lomiri.desktop
sed -i '/^X-Droidc-/d' "${entry}"
cat >> "${entry}" <<'KEYS'
X-Droidc-Renderer=wayland
X-Droidc-Exec=/usr/libexec/pinniped-os/lomiri-droidc-session {scale}
X-Droidc-FormFactors=phone;tablet;desktop
KEYS
cat "${entry}"

# Lomiri's own display must not take the name of the one it draws in.
grep -q 'WAYLAND_DISPLAY=wayland-0' /usr/bin/lomiri-session
sed -i 's/WAYLAND_DISPLAY=wayland-0/WAYLAND_DISPLAY=lomiri-0/' /usr/bin/lomiri-session

# Android turns the window, so the shell must never turn itself. Lomiri picks
# this from the device's name, and has none for "always as the window is".
python3 - <<'PY'
import re
import sys
path = "/usr/share/lomiri/DeviceConfiguration.qml"
text = open(path).read()
mark = "        states: [\n"
if text.count(mark) != 1:
    sys.exit(f"{path}: no single list of device states")
text = text.replace(mark, mark + '''            State {
                name: "selkie"
                PropertyChanges {
                    target: priv
                    primaryOrientation: root.useNativeOrientation
                    supportedOrientations: root.useNativeOrientation
                    category: "tablet"
                    name: "selkie"
                }
            },
''')
open(path, "w").write(text)

path = "/etc/deviceinfo/default.yaml"
text = open(path).read()
# The first entry is the default one, for a device the file doesn't know.
head, _, rest = text.partition("\n\n")
head, names = re.subn(r"(?m)^    Name: .*$", "    Name: selkie", head)
head, types = re.subn(r"(?m)^    DeviceType: .*$", "    DeviceType: tablet", head)
if "  default:" not in head or names != 1 or types != 1:
    sys.exit(f"{path}: the default device isn't where it was")
text = f"{head}\n\n{rest}"
open(path, "w").write(text)
PY

# droidc answers polkit itself. Lomiri's agent finds no login session here and
# restarts forever.
mkdir -p /etc/systemd/user
ln -sf /dev/null /etc/systemd/user/lomiri-polkit-agent.service
test -f /usr/lib/systemd/user/lomiri-polkit-agent.service

# droidc's system bus starts none of the image's system services: there is no
# root and no system manager for them. Lomiri keeps its per-user settings in
# AccountsService, and the first-run wizard saves the language and the lock
# choice through it, so the session starts the daemon itself, as the guest's
# one user. droidc's bus lets that user own any name, and droidc answers the
# daemon's polkit checks.
test -x /usr/libexec/accounts-daemon
command -v gdbus
test -f /usr/lib/systemd/user/lomiri.service
cat > /usr/lib/systemd/user/pinniped-accounts.service <<'UNIT'
[Unit]
Description=AccountsService for the Lomiri session under droidc

[Service]
ExecStart=/usr/libexec/accounts-daemon
ExecStartPost=/usr/bin/gdbus wait --system --timeout 30 org.freedesktop.Accounts
Restart=on-failure
RestartSec=2
UNIT
mkdir -p /etc/systemd/user/lomiri.service.d
cat > /etc/systemd/user/lomiri.service.d/10-pinniped-accounts.conf <<'CONF'
[Unit]
Wants=pinniped-accounts.service
After=pinniped-accounts.service
CONF
