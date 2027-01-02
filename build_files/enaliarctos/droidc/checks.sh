#!/usr/bin/env bash
# What Enaliarctos needs to run in Selkie (install.sh beside this file).
set -euo pipefail
fail() { echo "droidc check failed: $*" >&2; exit 1; }

entry=/usr/share/wayland-sessions/enaliarctos.desktop
here=/usr/libexec/pinniped-os
for line in 'DesktopNames=Enaliarctos;wlroots' 'X-Droidc-Renderer=wayland' \
    "X-Droidc-Exec=${here}/droidc-nested-session {width} {height} {scale} ${here}/enaliarctos-session" \
    'X-Droidc-FormFactors=tablet;desktop'; do
    grep -Fxq "${line}" "${entry}" || fail "the Enaliarctos session has no ${line}"
done
for program in "${here}/enaliarctos-session" wlmaker wlr-randr dbus-update-activation-environment; do
    command -v "${program}" > /dev/null || fail "${program} is missing"
done
# When touch.patch no longer fits, the build goes on with Fedora's wlmaker
# (build_files/rebuild-fedora-rpm.sh). Here that is a desktop nobody can use.
grep -q wlr_cursor_warp_closest "$(command -v wlmaker)" || fail "wlmaker doesn't take touch (touch.patch)"
if grep -rE 'LockScreen|IdleSeconds|systemctl (suspend|reboot|poweroff)' /etc/xdg/wlmaker/{Config,RootMenu}.plist; then
    fail "wlmaker's settings still lock the screen or power off"
fi
