#!/usr/bin/env bash
# droidc overlay: fail the build if the image can't run under droidc.
set -euo pipefail

fail() { echo "droidc check failed: $*" >&2; exit 1; }

[[ ! -e /usr/bin/droidc ]] || fail "/usr/bin/droidc must stay free for Selkie's bind"
for tool in adb skopeo xdg-open dbus-daemon; do
    command -v "${tool}" >/dev/null || fail "${tool} is missing"
done
[[ -x /usr/libexec/pinniped-os/droidc-browser ]] || fail "droidc-browser is missing"
grep -q 'create user namespaces' /etc/profile.d/pinniped-droidc.sh \
    || fail "the login script doesn't explain why containers fail"

if rpm -q phosh >/dev/null 2>&1; then
    grep -qs '^DesktopNames=.*Phosh' /usr/share/wayland-sessions/*.desktop \
        || fail "no Phosh session entry"
    grep -qs '^X-Droidc-Exec=.*WLR_BACKENDS=wayland' /usr/share/wayland-sessions/*.desktop \
        || fail "Phosh session doesn't nest phoc in Selkie's compositor"
    [[ -f /etc/phosh/phoc.ini ]] || fail "the nested phoc configuration is missing"
    awk '
        /^[[:space:]]*\[/ {
            wl1 = ($0 ~ /^[[:space:]]*\[output:WL-1\][[:space:]]*$/)
        }
        wl1 && /^[[:space:]]*mode[[:space:]]*=/ { exit 1 }
    ' /etc/phosh/phoc.ini || fail "the nested phoc configuration fixes the WL-1 mode"
elif rpm -q gnome-shell >/dev/null 2>&1; then
    grep -qs '^X-Droidc-Renderer=screencast' /usr/share/wayland-sessions/gnome.desktop \
        || fail "GNOME session has no droidc keys"
    grep -qs '^X-Droidc-Services=.*pipewire-pulse' /usr/share/wayland-sessions/gnome.desktop \
        || fail "GNOME session doesn't start pipewire-pulse"
    for tool in gst-launch-1.0 pw-link pipewire pipewire-pulse wireplumber; do
        command -v "${tool}" >/dev/null || fail "${tool} is missing (droidc's screencast bridge needs it)"
    done
    gst-inspect-1.0 pipewiresrc >/dev/null 2>&1 || fail "GStreamer has no pipewiresrc"
    ext=/usr/share/gnome-shell/extensions/pinniped-droidc-no-osk@pinniped-os
    [[ -f "${ext}/extension.js" && -f "${ext}/metadata.json" ]] || fail "the no-touch-keyboard extension is missing"
    grep -qx 'system-db:pinniped-droidc' /etc/dconf/profile/user || fail "the dconf profile doesn't read the droidc defaults"
    [[ -f /etc/dconf/db/pinniped-droidc ]] || fail "the droidc dconf database isn't compiled"
fi

# Read the effective defaults without a user database or a session bus.
grep -qx 'system-db:pinniped-droidc' /etc/dconf/profile/user || fail "the dconf profile doesn't read the droidc defaults"
[[ -f /etc/dconf/db/pinniped-droidc ]] || fail "the droidc dconf database isn't compiled"
config=$(mktemp -d)
trap 'rm -rf "${config}"' EXIT
[[ "$(env GSETTINGS_BACKEND=dconf DCONF_PROFILE=user XDG_CONFIG_HOME="${config}" \
    gsettings get org.gnome.desktop.screensaver lock-enabled)" == false ]] \
    || fail "lock-enabled must default to false (the guest has no unlock password)"
[[ "$(env GSETTINGS_BACKEND=dconf DCONF_PROFILE=user XDG_CONFIG_HOME="${config}" \
    gsettings get org.gnome.desktop.session idle-delay)" == 'uint32 0' ]] \
    || fail "idle-delay must default to zero (Android owns screen-off)"

# Software rendering (#49): Harbor's desktop renders on llvmpipe, so animations default to off.
if rpm -q gnome-shell >/dev/null 2>&1; then
    [[ "$(env GSETTINGS_BACKEND=dconf DCONF_PROFILE=user XDG_CONFIG_HOME="${config}" \
        gsettings get org.gnome.desktop.interface enable-animations)" == false ]] \
        || fail "enable-animations must default to false (the desktop renders on llvmpipe)"
fi

if rpm -q phosh >/dev/null 2>&1; then
    favorites=$(env GSETTINGS_BACKEND=dconf DCONF_PROFILE=user XDG_CONFIG_HOME="${config}" \
        gsettings get sm.puri.phosh favorites) || fail "cannot read Phosh favorites"
    python3 - "${favorites}" <<'PY' || fail "Phosh favorites must resolve to installed desktop files"
import ast
import pathlib
import sys

favorites = ast.literal_eval(sys.argv[1])
if not isinstance(favorites, list) or not favorites:
    sys.exit("Phosh favorites must be a non-empty list")
for favorite in favorites:
    if not isinstance(favorite, str) or "/" in favorite or not favorite.endswith(".desktop"):
        sys.exit(f"Invalid Phosh favorite: {favorite!r}")
    if not (pathlib.Path("/usr/share/applications") / favorite).is_file():
        sys.exit(f"Missing Phosh favorite: {favorite}")
PY
fi

# No systemd here, so the first login adds Flathub as a user remote.
grep -q 'remote-add --user' /etc/profile.d/pinniped-droidc.sh \
    || fail "the droidc login script doesn't add Flathub"

if [[ "${IMAGE_NAME}" == hooded ]]; then
    [[ "${DROIDC_SESSION_COMPAT:-none}" == phosh ]] \
        || fail "Hooded needs the Phosh session label compatibility shim"
    dropin=/etc/systemd/user/mobi.phosh.Shell.service.d/10-droidc-unlocked.conf
    [[ -f /usr/lib/systemd/user/mobi.phosh.Shell.service ]] \
        || fail "the Phosh shell service is missing"
    [[ -f "${dropin}" ]] || fail "the Phosh unlocked-start drop-in is missing"
    for line in '[Service]' 'ExecStart=' 'ExecStart=/usr/libexec/phosh --unlocked'; do
        grep -Fxq "${line}" "${dropin}" \
            || fail "the Phosh shell service must start unlocked (the guest has no unlock password)"
    done
    /usr/libexec/phosh --help | grep -q -- '--unlocked' \
        || fail "Phosh no longer supports --unlocked"
fi

echo "droidc checks passed"
