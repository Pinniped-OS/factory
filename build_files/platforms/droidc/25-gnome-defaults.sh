#!/usr/bin/env bash
# droidc overlay: desktop defaults, plus GNOME settings for Harbor and Ribbon.
#
# - Locking (#72): Android owns locking and screen-off. The guest has no
#   password with which to unlock Phosh, so disable locking and idling.
# - Touch keyboard (#48): under droidc, Android shows its own keyboard, but
#   GNOME also raises its touch keyboard for every focused text field. At
#   scale 2 in split screen it's cut off and its space bar row is out of
#   reach. The pinniped-droidc-no-osk extension stops GNOME from showing it
#   on touch, and screen-keyboard-enabled stays off. Drop both once Selkie
#   gives the guest real text input (droidc-dev/Selkie#151).
# - Software rendering (#49): the desktop renders on llvmpipe, so turn
#   animations off.
#
# droidc runs no systemd, but dconf clients read the compiled system
# database directly, so `dconf update` here is enough.
set -euo pipefail

db=pinniped-droidc
mkdir -p "/etc/dconf/db/${db}.d"
cat >"/etc/dconf/db/${db}.d/00-droidc" <<'KEYS'
[org/gnome/desktop/screensaver]
lock-enabled=false

[org/gnome/desktop/session]
idle-delay=uint32 0
KEYS

profile=/etc/dconf/profile/user
mkdir -p "$(dirname "${profile}")"
if [[ ! -f "${profile}" ]]; then
    printf 'user-db:user\n' >"${profile}"
fi
grep -qx "system-db:${db}" "${profile}" || printf 'system-db:%s\n' "${db}" >>"${profile}"
dconf update
echo "Desktop defaults for droidc (profile ${profile}):"
cat "${profile}"

if rpm -q phosh >/dev/null 2>&1; then
    install -m 0644 "${CTX}/build_files/platforms/droidc/90-pinniped-phosh.gschema.override" \
        /usr/share/glib-2.0/schemas/
    glib-compile-schemas --strict /usr/share/glib-2.0/schemas
    exit 0
fi

if ! rpm -q gnome-shell >/dev/null 2>&1; then
    echo "No GNOME Shell session: no Shell-specific defaults to set"
    exit 0
fi

uuid=pinniped-droidc-no-osk@pinniped-os
ext="/usr/share/gnome-shell/extensions/${uuid}"
shell_major=$(rpm -q --qf '%{VERSION}' gnome-shell | cut -d. -f1)
mkdir -p "${ext}"
cat >"${ext}/metadata.json" <<META
{
  "uuid": "${uuid}",
  "name": "No touch keyboard under droidc",
  "description": "Keeps GNOME's touch keyboard hidden, since Android shows its own.",
  "shell-version": ["${shell_major}"]
}
META
cat >"${ext}/extension.js" <<'JS'
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

// GNOME shows its keyboard when the seat is in touch mode and the last
// input came from a touchscreen. Report that it never did.
export default class NoTouchKeyboard extends Extension {
    enable() {
        this._orig = Object.getOwnPropertyDescriptor(Main.keyboard, '_lastDeviceIsTouchscreen');
        Main.keyboard._lastDeviceIsTouchscreen = () => false;
        Main.keyboard._syncEnabled();
    }

    disable() {
        if (this._orig)
            Object.defineProperty(Main.keyboard, '_lastDeviceIsTouchscreen', this._orig);
        else
            delete Main.keyboard._lastDeviceIsTouchscreen;
        this._orig = null;
        Main.keyboard._syncEnabled();
    }
}
JS

cat >>"/etc/dconf/db/${db}.d/00-droidc" <<KEYS

[org/gnome/shell]
enabled-extensions=['${uuid}']

[org/gnome/desktop/a11y/applications]
screen-keyboard-enabled=false

[org/gnome/desktop/interface]
enable-animations=false
KEYS

dconf update
echo "GNOME defaults for droidc (profile ${profile}):"
cat "${profile}"
