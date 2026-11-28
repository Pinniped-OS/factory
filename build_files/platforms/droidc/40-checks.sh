#!/usr/bin/env bash
# droidc overlay: fail the build if the image can't run under droidc.
set -euo pipefail

fail() { echo "droidc check failed: $*" >&2; exit 1; }

[[ ! -e /usr/bin/droidc ]] || fail "/usr/bin/droidc must stay free for Selkie's bind"
for tool in adb xdg-open; do
    command -v "${tool}" >/dev/null || fail "${tool} is missing"
done
[[ -x /usr/libexec/pinniped-os/droidc-browser ]] || fail "droidc-browser is missing"

if rpm -q phosh >/dev/null 2>&1; then
    grep -qs '^DesktopNames=.*Phosh' /usr/share/wayland-sessions/*.desktop \
        || fail "no Phosh session entry"
elif rpm -q gnome-shell >/dev/null 2>&1; then
    grep -qs '^X-Droidc-Renderer=screencast' /usr/share/wayland-sessions/gnome.desktop \
        || fail "GNOME session has no droidc keys"
    for tool in gst-launch-1.0 pw-link pipewire wireplumber; do
        command -v "${tool}" >/dev/null || fail "${tool} is missing (droidc's screencast bridge needs it)"
    done
    gst-inspect-1.0 pipewiresrc >/dev/null 2>&1 || fail "GStreamer has no pipewiresrc"
fi

# Images with Flatpak need the Flathub file the first login adds as a user remote.
if rpm -q flatpak >/dev/null 2>&1; then
    [[ -r /usr/share/flatpak/remotes.d/flathub.flatpakrepo ]] \
        || fail "flatpak is installed but there's no Flathub remote file"
    grep -q 'remote-add --user' /etc/profile.d/pinniped-droidc.sh \
        || fail "the droidc login script doesn't add Flathub"
fi

echo "droidc checks passed"
