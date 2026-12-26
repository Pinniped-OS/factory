#!/usr/bin/env bash
# Runs asteroid-launcher the way droidc would: as a Wayland client of
# another compositor (headless Weston here, Selkie's on a device), with a
# session D-Bus and no systemd. Leaves a screenshot and the logs in $OUT.
set -uo pipefail
export OUT="${OUT:-/out}"
size="${SIZE:-384}"            # the Pixel Watch 2's screen, in pixels
export SECONDS_TO_RUN="${SECONDS_TO_RUN:-25}"

if [[ "${1:-}" == "--session" ]]; then
    # Inside the session bus. The launcher gets a socket of its own for its
    # apps: without the argument it takes WAYLAND_DISPLAY, which is the host.
    # SKIP_FIRST_RUN=1 marks the first-run setup done, to see the watch face.
    if [[ "${SKIP_FIRST_RUN:-0}" == 1 ]]; then
        dconf write /org/asteroidos/launcher/firstRunDone true
    else
        dconf reset /org/asteroidos/launcher/firstRunDone
    fi
    asteroid-launcher --wayland-socket-name baikal-0 > "${OUT}/launcher.log" 2>&1 &
    pid=$!
    sleep "${SECONDS_TO_RUN}"
    if kill -0 "${pid}" 2>/dev/null; then
        echo alive > "${OUT}/state"
        ps -o rss= -p "${pid}" > "${OUT}/rss-kb"
        (cd "${OUT}" && rm -f wayland-screenshot-*.png && weston-screenshooter &&
            mv wayland-screenshot-*.png "${NAME:-screen}.png") > "${OUT}/screenshot.log" 2>&1
        kill "${pid}"
    else
        wait "${pid}"
        echo "exited $?" > "${OUT}/state"
    fi
    exit 0
fi

mkdir -p "${OUT}"
# A clean start: nothing left from an earlier run.
pkill -x weston 2>/dev/null
pkill -f mce-stand-in.py 2>/dev/null
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg-baikal}"
mkdir -p "${XDG_RUNTIME_DIR}" && chmod 700 "${XDG_RUNTIME_DIR}"
export HOME="${HOME:-/root}" LANG=C.UTF-8

# What asteroid-machine-config writes on a watch: a round screen.
mkdir -p /etc/asteroid
cat > /etc/asteroid/machine.conf <<'CONF'
[Display]
ROUND = true

[Capabilities]
HAS_WLAN = false
HAS_SPEAKER = false

[Identity]
MACHINE = baikal
CONF

# A system bus as well: the shell registers itself there and talks to mce,
# logind and BlueZ on it. droidc's supervisor provides one on a device.
mkdir -p /run/dbus
install -m 644 -D "$(dirname "$0")/files/dbus-system.conf" /etc/dbus-1/system.d/baikal.conf
[[ -S /run/dbus/system_bus_socket ]] || dbus-daemon --system --fork
if [[ "${MCE_STAND_IN:-1}" == 1 ]]; then
    "$(dirname "$0")/files/mce-stand-in.py" > "${OUT}/mce.log" 2>&1 &
    mce_pid=$!
fi

weston --backend=headless --renderer=gl --shell=kiosk --width="${size}" --height="${size}" \
    --socket=host-0 --idle-time=0 --debug > "${OUT}/weston.log" 2>&1 &
weston_pid=$!
for _ in $(seq 50); do [[ -S "${XDG_RUNTIME_DIR}/host-0" ]] && break; sleep 0.2; done

export WAYLAND_DISPLAY=host-0
export QT_QPA_PLATFORM=wayland
export QT_WAYLAND_DISABLE_WINDOWDECORATION=1
export QT_ENABLE_HIGHDPI_SCALING=0

dbus-run-session -- "$0" --session
kill "${weston_pid}" ${mce_pid:-} 2>/dev/null
cat "${OUT}/state"
