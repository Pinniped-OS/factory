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
echo '/home/gate/core.%e.%p.%s' | sudo tee /proc/sys/kernel/core_pattern
ulimit -c unlimited

HOST=$(dirname "$D")/selkie-compositor
mkfifo "$WORK/comp.in"
"$HOST" "$RUN/wayland-host" "$SIZE" "$WORK/frame.ppm" <"$WORK/comp.in" >"$WORK/compositor.log" 2>&1 &
HPID=$!
exec 7>"$WORK/comp.in"
trap 'kill $HPID 2>/dev/null || true' EXIT
for _ in $(seq 50); do [[ -S "$RUN/wayland-host" ]] && break; sleep 0.2; done

cat >"$WORK/session.sh" <<GUEST
ulimit -c unlimited
cat >/home/gate/.hold <<'WAIT'
for i in \$(seq $HOLD); do
  sleep 1
  [ \$((i % 10)) = 0 ] && echo "hold \${i}s: \$(pgrep -l 'plasmashell|^lomiri\$|kwin_wayland|asteroid' | tr '\n' ' ')"
done
systemctl --user --failed --no-legend || true
WAIT
echo "session-start" >/home/gate/.started
WAYLAND_DISPLAY=wayland-host WLR_RENDERER=pixman LIBGL_ALWAYS_SOFTWARE=1 DROIDC_JOURNAL=stderr DROIDC_SYSTEMD_STDIO=inherit \
  timeout $((HOLD + 60)) droidc supervise --session --systemd auto -- /bin/bash /home/gate/.hold
echo; echo "supervise exited \$?"
GUEST
guest "$WORK/session.sh" >"$WORK/session.log" 2>&1 &
GPID=$!
if ((${#shift_args[@]})); then
  sleep 60
  for size in "${shift_args[@]}"; do
    echo "$(date -u +%T.%3N) size $size" | tee -a "$WORK/resizes.log"
    printf 'stats\nsize %s\n' "${size/x/ }" >&7
    sleep 6
    printf 'save\nstats\n' >&7
  done
fi
wait "$GPID" || true
printf 'save\nstats\n' >&7; sleep 1
section "compositor"; tail -n 12 "$WORK/compositor.log"
section "units and holds"
grep -nE 'hold [0-9]+s|supervise exited|(plasma-plasmashell|lomiri|lomiri-keyboard)\.service.*(Start|Stop|exited|Failed|Scheduled)|● |terminate called|what\(\)|Fatal signal|setGeometry|QtCompositor' "$WORK/session.log" | cut -c1-300 | tail -n 120 || true
mkdir -p "$WORK/cores"
sudo sh -c "mv $GH/core.* $WORK/cores/ 2>/dev/null; chmod -R a+rX $WORK/cores" || true
ls -la "$WORK/cores"
