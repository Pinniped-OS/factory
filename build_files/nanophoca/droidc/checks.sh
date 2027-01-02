#!/usr/bin/env bash
# What Nanophoca needs to run in Selkie (install.sh beside this file).
set -euo pipefail
fail() { echo "droidc check failed: $*" >&2; exit 1; }

entry=/usr/share/wayland-sessions/nugdesk.desktop
for line in 'DesktopNames=NugDesk;wlroots' 'X-Droidc-Renderer=wayland' \
    'X-Droidc-Exec=/usr/libexec/pinniped-os/droidc-nested-session {width} {height} {scale} /usr/libexec/nugdesk/nugdesk-session' \
    'X-Droidc-FormFactors=tablet;desktop'; do
    grep -Fxq "${line}" "${entry}" || fail "the NugDesk session has no ${line}"
done
for program in /usr/libexec/nugdesk/nugdesk-session /etc/xdg/nugdesk/autostart labwc mako wlr-randr \
    dbus-update-activation-environment; do
    command -v "${program}" > /dev/null || fail "${program} is missing"
done
! grep -qE 'swaylock|swayidle|polkit-mate' /etc/xdg/nugdesk/autostart \
    || fail "the session still locks the screen or asks for passwords"
# Before -3, NugDesk starts again and loses its windows when Android's
# keyboard comes up, and typing goes nowhere after a tap.
release=$(rpm -q --qf '%{RELEASE}' nugdesk)
((${release%%.*} >= 3)) || [[ "$(rpm -q --qf '%{VERSION}' nugdesk)" != '0.6^20261230git0f9b1b4' ]] \
    || fail "nugdesk is older than 0.6^20261230git0f9b1b4-3 (Pinniped-OS/packages#127)"
