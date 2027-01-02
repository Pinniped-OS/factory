#!/usr/bin/env bash
# What Acrophoca needs to run in Selkie (install.sh beside this file).
set -euo pipefail
fail() { echo "droidc check failed: $*" >&2; exit 1; }

entry=/usr/share/wayland-sessions/xfce-wayland.desktop
session=/usr/libexec/pinniped-os/acrophoca-droidc-session
for line in 'DesktopNames=XFCE' 'X-Droidc-Renderer=wayland' \
    "X-Droidc-Exec=${session} {width} {height} {scale}" 'X-Droidc-FormFactors=tablet;desktop'; do
    grep -Fxq "${line}" "${entry}" || fail "the Xfce session has no ${line}"
done
for program in "${session}" "${session%-session}-start" startxfce4 xfce4-session labwc wlr-randr \
    dbus-update-activation-environment; do
    command -v "${program}" > /dev/null || fail "${program} is missing"
done
labwc --help 2>&1 | grep -q -- --session || fail "labwc has no --session, which the session starts Xfce with"
for name in xfce4-power-manager blueman xfce-polkit; do
    file=/etc/xdg/autostart/${name}.desktop
    [[ ! -f "${file}" ]] || grep -qx 'Hidden=true' "${file}" || fail "${name} starts with the session"
done
channels=/etc/xdg/xfce4/xfconf/xfce-perchannel-xml
for channel in xfce4-desktop:single-click thunar:misc-single-click; do
    grep -q "name=\"${channel#*:}\" type=\"bool\" value=\"true\"" "${channels}/${channel%:*}.xml" \
        || fail "a tap doesn't open an icon (${channel})"
done
