#!/usr/bin/env bash
# Debugging only, not for main: start a -droidc image's session as the droidc
# gate does, hold it (resizing Selkie's compositor when asked), and leave any
# core dump in $WORK/cores for gdb.
#   session-cores.sh DROIDC REF SIZE HOLD [RESIZE...]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
SIZE=$3 HOLD=$4
shift_args=("${@:5}")
# The gate's own set-up, up to its first check.
setup=$(mktemp)
sed '/^section "terminal: brew/,$d' "$here/../droidc-gate.sh" >"$setup"
set -- "$1" "$2" wayland
# shellcheck disable=SC1090
source "$setup"

chmod 0777 "$GH"
sudo install -m 0755 "$here/core-pipe.sh" /usr/local/bin/core-pipe
echo '|/usr/local/bin/core-pipe %P %e' | sudo tee /proc/sys/kernel/core_pattern
ulimit -c unlimited

LINK=${LINK:-none}
cat >"$WORK/session.sh" <<GUEST
ulimit -c unlimited
cat >/home/gate/.hold <<'WAIT'
# What Selkie tells the guest about Android, through droidc host-link: the
# stand-ins for NetworkManager, UPower, the sensors and, with "phone",
# ModemManager exist only with it.
if [ "$LINK" != none ]; then
  mkdir -p /run/android/wifi /run/android/telephony
  printf 'Home Wi-Fi\\n' >/run/android/wifi/ssid
  for f in operator signal call_state; do echo unknown >/run/android/telephony/\$f; done
  if [ "$LINK" = phone ]; then
    echo 'Example Mobile' >/run/android/telephony/operator
    echo 3 >/run/android/telephony/signal
    echo idle >/run/android/telephony/call_state
  fi
  { printf '%s\\n' \
      '{"kind":"screen-lock","by_android":true}' \
      '{"kind":"lock-state","locked":false,"screen_on":true}' \
      '{"kind":"battery","present":true,"percent":80,"status":"discharging","plugged":false}' \
      '{"kind":"power-save","on":false}' \
      '{"kind":"network","connected":true,"validated":true,"portal":false,"metered":false,"transport":"wifi","interface":"wlan0"}' \
      '{"kind":"sensors","has_accelerometer":true,"orientation":"normal","has_light":true,"light":120.0,"has_proximity":false}' \
      '{"kind":"appearance","dark":true,"accent":"#6750A4","text_scale":1.0}'
    sleep 600; } | droidc host-link >/home/gate/link.log 2>&1 &
  sleep 5
  busctl --system list --no-legend 2>/dev/null | grep -E 'NetworkManager|ModemManager|UPower|SensorProxy|bluez' || true
  echo "link up; restarting the shell with it there"
  systemctl --user restart plasma-plasmashell.service || true
fi
for i in \$(seq $HOLD); do
  sleep 1
  [ ! -e /home/gate/.stop ] || break
  [ \$((i % 10)) = 0 ] && echo "hold \${i}s: \$(pgrep -l 'plasmashell|^lomiri\$|kwin_wayland|asteroid' | tr '\n' ' ')"
done
systemctl --user --failed --no-legend || true
WAIT
echo "session-start" >/home/gate/.started
${WLDEBUG:+WAYLAND_DEBUG=$WLDEBUG }WAYLAND_DISPLAY=wayland-host WLR_RENDERER=pixman LIBGL_ALWAYS_SOFTWARE=1 DROIDC_JOURNAL=stderr DROIDC_SYSTEMD_STDIO=inherit \
  timeout $((HOLD + 60)) droidc supervise --session --systemd auto -- /bin/bash /home/gate/.hold
echo; echo "supervise exited \$?"
GUEST

HOST=$(dirname "$D")/selkie-compositor
stats() { echo stats >&7 || true; sleep 0.3; tail -n 1 "$WORK/compositor.log"; }
one() {
  echo "::group::attempt $1"
  rm -f "$WORK/comp.in" "$RUN/wayland-host"; mkfifo "$WORK/comp.in"
  "$HOST" "$RUN/wayland-host" "$SIZE" "$WORK/frame.ppm" <"$WORK/comp.in" >"$WORK/compositor.log" 2>&1 &
  HPID=$!
  exec 7>"$WORK/comp.in"
  for _ in $(seq 50); do [[ -S "$RUN/wayland-host" ]] && break; sleep 0.2; done
  guest "$WORK/session.sh" >"$WORK/session.$1.log" 2>&1 &
  GPID=$!
  if ((${#shift_args[@]})); then
    for _ in $(seq 90); do stats | grep -qE '"sampled_colors":([5-9][0-9]|[0-9]{3})' && break; sleep 1; done
    sleep 8
    echo "drawn: $(stats)"
    for size in "${shift_args[@]}"; do echo "size ${size/x/ }" >&7; sleep 2; done
    echo "after resizes one at a time: $(stats)"
    for gap in 0.001 0.003 0.006 0.01 0.02 0.03 0.05 0.08; do
      for n in 1 2 3 4; do
        for size in "${shift_args[@]}"; do echo "size ${size/x/ }" >&7; sleep "$gap"; done
        sleep 0.7
        s=$(stats)
        if grep -q '"clients":0' <<<"$s"; then echo "$(date -u +%T.%3N) GONE after burst $gap #$n: $s"; break 2; fi
      done
      echo "$(date -u +%T.%3N) alive after bursts of $gap: $s"
    done
    touch "$GH/.stop"
  fi
  wait "$GPID" || true
  echo "end: $(stats)"
  exec 7>&-; kill "$HPID" 2>/dev/null || true; wait "$HPID" 2>/dev/null || true
  rm -f "$GH/.stop"
  echo "::endgroup::"
}
trap 'kill $HPID 2>/dev/null || true' EXIT
for n in $(seq "${ATTEMPTS:-1}"); do one "$n"; done
section "host-link"; tail -n 20 "$GH/link.log" 2>/dev/null || true
section "units and holds"
grep -nE 'hold [0-9]+s|supervise exited|Main process exited|terminate called|what\(\)|std::exception::what|fatal|Fatal|wl_display.*error' "$WORK"/session.*.log | sed "s|$WORK/||" | cut -c1-300 | tail -n 150 || true
mkdir -p "$WORK/cores"
sleep 3
sudo sh -c "mv /var/tmp/cores/core.* $WORK/cores/ 2>/dev/null; chmod -R a+rX $WORK/cores" || true
ls -la "$WORK/cores"
