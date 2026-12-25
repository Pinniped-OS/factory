#!/usr/bin/env bash
# droidc overlay: Plasma settings for Harp, Ringed and Elephant.
#
# - Locking: Android owns locking and screen-off, and the guest has no password
#   with which to unlock Plasma. Don't lock, dim, blank or suspend.
# - Software rendering: KWin and Plasma render on llvmpipe, so turn animations
#   off, as on Harbor (#49).
# - polkit: droidc answers polkit itself and never asks an agent, and Plasma's
#   agent can't find its login session there, so it would only fail and restart.
# - Elephant: no welcome window. It covers the home screen on the first start and
#   is laid out for a mouse, not a remote. (kded6 still reads kded5rc.)
#
# These are defaults in /etc/xdg: what someone picks in System Settings wins.
set -euo pipefail

if ! rpm -q kwin >/dev/null 2>&1; then
    echo "No Plasma session: no Plasma defaults to set"
    exit 0
fi

set_key() { kwriteconfig6 --file "/etc/xdg/$1" "${@:2}"; }

set_key kscreenlockerrc --group Daemon --key Autolock --type bool false
set_key kscreenlockerrc --group Daemon --key LockOnResume --type bool false
set_key kscreenlockerrc --group Daemon --key RequirePassword --type bool false

for profile in AC Battery LowBattery; do
    set_key powerdevilrc --group "${profile}" --group Display --key DimDisplayWhenIdle --type bool false
    set_key powerdevilrc --group "${profile}" --group Display --key TurnOffDisplayWhenIdle --type bool false
    set_key powerdevilrc --group "${profile}" --group SuspendAndShutdown --key AutoSuspendAction 0
done

set_key kdeglobals --group KDE --key AnimationDurationFactor 0

mkdir -p /etc/systemd/user
ln -sfn /dev/null /etc/systemd/user/plasma-polkit-agent.service

if [[ "${IMAGE_NAME}" == elephant ]]; then
    set_key kded5rc --group Module-kded_plasma_welcome --key autoload --type bool false
    chmod 0644 /etc/xdg/kded5rc
fi

chmod 0644 /etc/xdg/kscreenlockerrc /etc/xdg/powerdevilrc /etc/xdg/kdeglobals
echo "Plasma defaults for droidc:"
tail -n +1 /etc/xdg/kscreenlockerrc /etc/xdg/powerdevilrc /etc/xdg/kdeglobals
