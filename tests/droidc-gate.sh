#!/usr/bin/env bash
# The droidc gate: start a -droidc image under droidc the way Selkie does, and
# check what a tester would, before CI publishes the tag (factory#45,
# droidc-dev/droidc#63). docs/droidc-gate.md says what it checks and why.
#
# Usage: tests/droidc-gate.sh DROIDC REF SESSION IMAGE
#   DROIDC   a droidc binary for this machine (droidc's static musl build), with
#            cgshim.so and ifshim.so (droidc's glibc shims) beside it
#   REF      the image, e.g. localhost:5000/harbor:45-droidc
#   SESSION  the default session the image must offer and start:
#            none        no graphical session (Monk)
#            screencast  headless compositor shown through droidc's bridge (Harbor)
#            wayland     nested in Selkie's compositor (Hooded)
#   IMAGE    the image's id in images.toml (harbor-droidc), for its catalog entry
#
# Env: GATE_UNSIGNED=1 passes --insecure-allow-unsigned (images in a local
# registry before signing). GATE_WORK picks the work directory, where the logs
# and screenshots end up. Graphical images need sway, grim and jq on the host.
#
# How it stands in for Selkie (proot mode, the one most phones use):
#   - the guest runs as the app's uid (the runner's), named selkie in a
#     generated /etc/passwd with the shell spec's HOME, under `droidc enter`
#     without a pid namespace (Android has none), then setpriv to that uid.
#     droidc's own tests found proot unreliable on GitHub runners.
#   - Selkie's writable /tmp, /run and /dev/shm, its resolv.conf, hostname and
#     /etc/localtime, the shell spec's environment plus TZ and the adb socket.
#   - Selkie's processes: the user-services keeper, a terminal
#     (`supervise -- bash -l`), each app on its own (`supervise --systemd auto
#     -- argv`) and the graphical session (`supervise --session ...`), each with
#     the environment Selkie gives it.
#   - Selkie's compositor is a headless sway on the host at $XDG_RUNTIME_DIR/
#     wayland-0, shm only like Selkie's. grim reads its frames and swaymsg its
#     windows.
# Not covered: the guest's sudo (Selkie's spawn-server), Android's hidden /proc
# entries and SELinux, sound, and input.
#
# Every check runs and the gate fails at the end with all problems listed.
set -euo pipefail

[[ $# -eq 4 ]] || { sed -n '6,14p' "$0"; exit 2; }
D=$(readlink -f "$1")
REF=$2
SESSION=$3
IMAGE=$4
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(dirname "$HERE")
WORK=$(readlink -f "${GATE_WORK:-$(mktemp -d)}")
ROOT=$WORK/root
LOG=$WORK/droidc.log
U=$(id -u)
G=$(id -g)
# The device's time zone, as Selkie reads it from Android.
ZONE=America/Denver
mkdir -p "$WORK"
: >"$LOG"

PROBLEMS=()
declare -A BG=()
SWAY_PID=
GUEST=

section() { echo "== $*"; }
problem() {
  echo "::error::droidc gate ($IMAGE): $*" >&2
  PROBLEMS+=("$*")
}
J() { "$D" --root "$ROOT" --json "$@" | tee -a "$LOG" | tail -n1; }

cleanup() {
  local name
  for name in "${!BG[@]}"; do gstop "$name" quiet; done
  if [[ -n "$SWAY_PID" ]]; then kill "$SWAY_PID" 2>/dev/null || true; fi
  if [[ -n "${LOCK_PID:-}" ]]; then kill "$LOCK_PID" 2>/dev/null || true; fi
  # droidc's own logs from the guest's runtime dirs, for the uploaded artifact.
  if [[ -n "$GUEST" && -d "$GUEST/run" ]]; then
    while IFS= read -r l; do
      sudo cp "$l" "$WORK/guest-$(basename "$(dirname "$l")")-$(basename "$l")" 2>/dev/null || true
    done < <(sudo find "$GUEST/run" -name '*.log' -type f 2>/dev/null)
    sudo chown "$U:$G" "$WORK"/guest-*.log 2>/dev/null || true
  fi
}

finish() {
  cleanup
  if [[ ${#PROBLEMS[@]} -gt 0 ]]; then
    echo
    echo "droidc gate failed for $REF (${#PROBLEMS[@]}):"
    printf '  - %s\n' "${PROBLEMS[@]}"
    exit 1
  fi
  echo "droidc gate passed: $REF"
  exit 0
}

fatal() {
  problem "$*"
  finish
}

case "$SESSION" in none | screencast | wayland) ;; *) fatal "unknown SESSION '$SESSION'" ;; esac

section "droidc platform"
"$D" --json platform | tail -n1

section "switch $REF"
args=(switch "$REF")
[[ "${GATE_UNSIGNED:-0}" == 1 ]] && args+=(--insecure-allow-unsigned)
R=$(J "${args[@]}") || fatal "switch failed: $(tail -n3 "$LOG")"
echo "$R" | jq -e '.ok == true' >/dev/null || fatal "switch: $R"
echo "$R" | jq -c '.data.deployment.stats'
RF=$ROOT/current/rootfs
grep -q '^NAME="Pinniped OS"' "$RF/usr/lib/os-release" || fatal "not a Pinniped OS image (os-release)"
grep -E '^(PRETTY_NAME|VARIANT_ID|IMAGE_VERSION)=' "$RF/usr/lib/os-release"
[[ ! -e "$RF/usr/bin/droidc" && ! -L "$RF/usr/bin/droidc" ]] || problem "the image ships /usr/bin/droidc"

section "catalog entry"
python3 "$REPO/.github/scripts/catalog.py" "$REPO/images.toml" >"$WORK/catalog.json"
ENTRY=$(jq -c --arg id "$IMAGE" '.images[] | select(.id == $id)' "$WORK/catalog.json")
[[ -n "$ENTRY" ]] || fatal "no $IMAGE in the catalog"
echo "$ENTRY"
[[ "$(jq -r .platform <<<"$ENTRY")" == droidc ]] || problem "$IMAGE isn't a droidc entry in the catalog"
[[ "$(jq -r .ref <<<"$ENTRY" | sed 's#.*/##')" == "${REF##*/}" ]] ||
  problem "the catalog lists $IMAGE as $(jq -r .ref <<<"$ENTRY"), the gate started $REF"
[[ "$(jq -r .session <<<"$ENTRY")" == "$SESSION" ]] ||
  problem "the catalog says $IMAGE starts a $(jq -r .session <<<"$ENTRY") session, the gate expects $SESSION"

section "sessions, and which one Selkie starts on each device"
S=$(J session show)
labels=$(J status | jq -c '.data.current.labels')
echo "$labels" | jq -e '."containers.bootc" == "1"' >/dev/null \
  || problem "flattened image is missing containers.bootc=1: $labels"
echo "$S" | jq -c .data
renderer=$(echo "$S" | jq -r '.data.renderer // "none"')
[[ "$renderer" == "$SESSION" ]] || problem "default session renderer is '$renderer', want '$SESSION'"
if [[ "$SESSION" == wayland ]]; then
  echo "$labels" | jq -e '."containers.droidc.session" == "Phosh:GNOME" and
    ."containers.droidc.session.renderer" == "wayland" and
    ."containers.droidc.session.exec" == "[\"env\",\"WLR_BACKENDS=wayland\",\"phosh-session\"]"' >/dev/null \
    || problem "Hooded session labels are missing or incorrect: $labels"
  echo "$S" | jq -e '.data.configured == true and .data.source == "label" and .data.name == "Phosh:GNOME" and
    .data.exec == ["env","WLR_BACKENDS=wayland","phosh-session"]' >/dev/null \
    || problem "Hooded label session is not configured correctly: $(jq -c .data <<<"$S")"
else
  echo "$labels" | jq -e 'has("containers.droidc.session.renderer") | not' >/dev/null \
    || problem "unexpected session renderer label: $labels"
  echo "$labels" | jq -e 'has("containers.droidc.session.exec") | not' >/dev/null \
    || problem "unexpected session exec label: $labels"
fi
J session list | jq '.data' >"$WORK/sessions.json"
OUT=$(python3 "$HERE/selkie.py" sessions "$WORK/sessions.json" "$WORK/catalog.json" "$IMAGE") || true
grep -v '^FAIL: ' <<<"$OUT" || true
while IFS= read -r l; do problem "${l#FAIL: }"; done < <(grep '^FAIL: ' <<<"$OUT" || true)
SID=$(sed -n 's/^first-device-session=//p' <<<"$OUT")
FIRST_DEVICE=$(jq -r '.form_factors[0] // "phone"' <<<"$ENTRY")

# --- The guest, set up as Selkie sets it up (GuestFiles.kt, ProotCommandBuilder.kt)
section "guest setup (Selkie's proot mode)"
SPEC=$(J shell-spec --launcher chroot)
echo "$SPEC" | jq -c '.data | {cwd, env, binds, systemd}'
GUEST=$WORK/guest
GEN=$GUEST/generated
RUNTIME=$GUEST/run/user/$U
mkdir -p "$GUEST/tmp/gate" "$GUEST/shm" "$GUEST/run/droidc" "$RUNTIME" "$GEN"
chmod 1777 "$GUEST/tmp" "$GUEST/shm"
chmod 0777 "$GUEST/tmp/gate"
chmod 0700 "$RUNTIME"

# resolv.conf: the device's DNS servers, else Selkie's defaults.
servers=$(awk '/^nameserver/ && $2 !~ /^127\./ {print $2}' /run/systemd/resolve/resolv.conf 2>/dev/null || true)
[[ -n "$servers" ]] || servers=$'1.1.1.1\n8.8.8.8'
sed 's/^/nameserver /' <<<"$servers" >"$GEN/resolv.conf"

# passwd and group: the image's own plus the app uid, only if the image lacks it.
HOMEDIR=$(jq -r '.data.env.HOME // "/root"' <<<"$SPEC")
cp "$RF/etc/passwd" "$GEN/passwd"
cp "$RF/etc/group" "$GEN/group"
awk -F: -v u="$U" '$3 == u {f=1} END {exit !f}' "$GEN/passwd" ||
  echo "selkie:x:$U:$G:Selkie:$HOMEDIR:/bin/bash" >>"$GEN/passwd"
awk -F: -v g="$G" '$3 == g {f=1} END {exit !f}' "$GEN/group" ||
  echo "selkie:x:$G:" >>"$GEN/group"
grep -E "^[^:]*:x:$U:" "$GEN/passwd"
echo selkie >"$GEN/hostname"
if [[ -f "$RF/usr/share/zoneinfo/$ZONE" ]]; then
  cp "$RF/usr/share/zoneinfo/$ZONE" "$GEN/localtime"
else
  problem "the image has no tzdata for $ZONE: /etc/localtime stays unset"
fi

# Selkie's binds, in its order, then the shell spec's again: `droidc enter`
# applies the spec's binds before these, and Selkie's /run would hide
# /run/droidc/root.
ENTER=(--bind "$D:/usr/bin/droidc")
for shim in cgshim ifshim; do
  so=$(dirname "$D")/$shim.so
  if [[ -f "$so" ]]; then ENTER+=(--bind "$so:/usr/lib/droidc/$shim.so"); else problem "no $shim.so next to $D"; fi
done
while IFS=$'\t' read -r host guest; do
  [[ -n "$host" ]] || continue
  mkdir -p "$host"
  chown "$U:$G" "$host"
  ENTER+=(--bind "$host:$guest")
done < <(jq -r '.data.systemd.binds[]? | [.host, .guest] | @tsv' <<<"$SPEC")
ENTER+=(--bind "$GUEST/tmp:/tmp" --bind "$GUEST/run:/run" --bind "$GUEST/shm:/dev/shm"
  --bind "$GEN/resolv.conf:/etc/resolv.conf")
for f in group hostname localtime passwd; do
  [[ -f "$GEN/$f" ]] && ENTER+=(--bind "$GEN/$f:/etc/$f")
done
while IFS=$'\t' read -r host guest; do
  [[ -n "$host" ]] && ENTER+=(--bind "$host:$guest")
done < <(jq -r '.data.binds[]? | [.host, .guest] | @tsv' <<<"$SPEC")

# The guest's environment: the shell spec's, then the device's TZ and LANG and
# the adb socket where the image sets none (ProotCommandBuilder.environment).
ENV=()
while IFS= read -r kv; do ENV+=("$kv"); done < <(jq -r '.data.env | to_entries[] | "\(.key)=\(.value)"' <<<"$SPEC")
has_env() { printf '%s\n' "${ENV[@]}" | grep -q "^$1="; }
has_env TZ || ENV+=("TZ=$ZONE")
has_env LANG || ENV+=("LANG=C.UTF-8")
has_env ADB_SERVER_SOCKET || ENV+=("ADB_SERVER_SOCKET=localfilesystem:/run/droidc-adb.sock")
CWD=$(jq -r '.data.cwd // "/"' <<<"$SPEC")
# What Selkie adds for each kind of process (a debug build's diagnostics
# included, so CI has the journal).
DIAG=(DROIDC_JOURNAL=stderr DROIDC_SYSTEMD_STDIO=inherit DROIDC_SYSTEMD_LOG_LEVEL=info)
SESSION_DEFAULTS=(LIBGL_ALWAYS_SOFTWARE=1 PIPEWIRE_REMOTE=pipewire-0-manager)
JOIN=(DROIDC_USER_SERVICES_WAIT=10)
WAYLAND_ONLY=(XDG_SESSION_TYPE=wayland GDK_BACKEND=wayland QT_QPA_PLATFORM=wayland SDL_VIDEODRIVER=wayland
  MOZ_ENABLE_WAYLAND=1 ELECTRON_OZONE_PLATFORM_HINT=wayland)

# The command line for one guest process: [K=V ...] argv.
guest_cmd() {
  local extra=()
  while [[ $# -gt 0 && "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do extra+=("$1"); shift; done
  GUEST_CMD=(sudo env DROIDC_ENTER_NO_NS=pid "$D" --root "$ROOT" enter "${ENTER[@]}" --
    /usr/bin/setpriv --reuid="$U" --regid="$G" --clear-groups --
    /usr/bin/env -i "${ENV[@]}" "${extra[@]}" /bin/sh -c 'cd "$0" 2>/dev/null; exec "$@"' "$CWD" "$@")
}
# Run one in the foreground; its output is ours.
gx() {
  guest_cmd "$@"
  "${GUEST_CMD[@]}" 2>&1
}
# Start one in the background as NAME, its output in $WORK/NAME.log.
gbg() {
  local name=$1
  shift
  guest_cmd "$@"
  "${GUEST_CMD[@]}" >"$WORK/$name.log" 2>&1 &
  BG[$name]=$!
}
# Whether PID still runs. The launcher is sudo, which runs as root, so
# `kill -0` from here gets EPERM; read /proc instead (a zombie has exited).
running() { [[ -r "/proc/$1/stat" ]] && [[ "$(cut -d' ' -f3 "/proc/$1/stat" 2>/dev/null)" != Z ]]; }
alive() { [[ -n "${BG[$1]:-}" ]] && running "${BG[$1]}"; }
# Stop NAME as Selkie does when its window closes: TERM to the launcher.
gstop() {
  local name=$1 pid=${BG[$1]:-}
  [[ -n "$pid" ]] || return 0
  unset "BG[$name]"
  sudo kill -TERM "$pid" 2>/dev/null || true
  for _ in $(seq 50); do running "$pid" || break; sleep 0.2; done
  sudo kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [[ "${2:-}" == quiet ]] || echo "stopped $name"
}
tail_log() {
  echo "== $1.log (tail)"
  tail -n "${2:-40}" "$WORK/$1.log" 2>/dev/null || true
}
# A call on the guest's session bus, as one of Selkie's processes makes it.
on_bus() {
  gx DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$U/bus" XDG_RUNTIME_DIR="/run/user/$U" "$@"
}
bus_names() {
  on_bus gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
    --method org.freedesktop.DBus.ListNames
}
# What the guest runs and what the keeper said, once, when something fails to show.
DIAGNOSED=
diagnose() {
  [[ -z "$DIAGNOSED" ]] || return 0
  DIAGNOSED=1
  echo "== guest processes"
  ps -u "$U" -o pid,ppid,etimes,args --forest 2>/dev/null | cut -c1-200 | head -n 80
  echo "== session bus names"
  bus_names 2>&1 | tr ',' '\n' | head -n 80
  echo "== what the session's processes were given"
  local pid
  for pid in $(pgrep -u "$U" -x 'phoc|gnome-shell|phosh|gst-launch-1.0' 2>/dev/null); do
    echo "$pid $(tr '\0' ' ' <"/proc/$pid/cmdline" | cut -c1-120)"
    tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null |
      grep -E '^(WAYLAND_DISPLAY|WLR_[A-Z_]*|XDG_(CURRENT_DESKTOP|SESSION_TYPE|RUNTIME_DIR)|GDK_BACKEND|DISPLAY)=' | sed 's/^/  /'
    # Where it is stuck, and whether it holds a connection to sway's socket.
    echo "  threads: $(for t in /proc/$pid/task/*; do printf '%s:%s:%s ' "$(cat "$t/comm" 2>/dev/null)" \
      "$(cut -d' ' -f3 "$t/stat" 2>/dev/null)" "$(cat "$t/wchan" 2>/dev/null)"; done)"
    # A client's end of a socket has no path; sway's end does, and names the
    # client's end as its peer.
    echo "  connections to the host compositor: $(comm -12 \
      <(ls -l "/proc/$pid/fd" 2>/dev/null | grep -o 'socket:\[[0-9]*\]' | tr -dc '0-9\n' | sort -u) \
      <(ss -x 2>/dev/null | awk -v p="$RUNTIME/$SWAY_SOCK" '$5 == p {print $8}' | sort -u) | wc -l)"
  done
  echo "== Wayland sockets: $(cd "$RUNTIME" && ls -l wayland-* 2>&1 | awk '{print $9, $10, $11}' | tr '\n' ';')"
  echo "== sway's windows: $(swaymsg -t get_tree 2>&1 | jq -c '[.. | objects | select(.type? == "con" or .type? == "floating_con") | {app_id, name, pid, visible}]' 2>&1 | head -c 2000)"
  echo "== what sway saw of its clients' surfaces"
  # (Not its IPC clients: the gate asks for sway's tree every few seconds.)
  grep -av 'ipc-server' "$WORK/sway.log" 2>/dev/null |
    grep -aE 'xdg_shell|xdg_surface|layer_shell|[Uu]nmap|[Dd]estroy|[Cc]lient|[Ee]rror' | cut -c1-220 | tail -n 40 || true
  echo "== sway.log (tail, without IPC)"
  grep -av 'ipc-server' "$WORK/sway.log" 2>/dev/null | tail -n 30 || true
  echo "== droidc's logs in the guest"
  local l
  while IFS= read -r l; do
    echo "-- $l"
    sudo tail -n 40 "$l" 2>/dev/null
  done < <(sudo find "$GUEST/run" -name '*.log' -type f 2>/dev/null | head -n 8)
  # phosh-session runs phoc under `systemd-cat -t phoc`, and the shells log to
  # the journal too, so the compositor's own lines are in the keeper's log
  # (DROIDC_JOURNAL=stderr), far above its tail.
  echo "== the session compositor's own log (from the keeper's journal)"
  grep -aE '^journal: (phoc|gnome-shell|mutter|phosh): ' "$WORK/keeper.log" 2>/dev/null |
    grep -avE 'keybinding|dconf-DEBUG|Remote wayland global' | cut -c1-240 | tail -n 80 || true
  tail_log keeper 120
}
section "the user-services keeper (droidc user-services --systemd auto --stay)"
gbg keeper "${DIAG[@]}" "${SESSION_DEFAULTS[@]}" /usr/bin/droidc user-services --systemd auto --stay
for _ in $(seq 120); do
  [[ -S "$RUNTIME/bus" ]] && break
  alive keeper || break
  sleep 0.5
done
if [[ -S "$RUNTIME/bus" ]]; then
  echo "the session bus is up"
else
  tail_log keeper 60
  problem "the keeper didn't bring up the session bus in 60s$(alive keeper || echo ' (it exited)')"
fi

# --- The terminal
section "terminal: who, where, brew install, BROWSER, tools (first login)"
cat >"$GUEST/tmp/gate/terminal.sh" <<'GUEST'
set -u
P() { echo "PROBLEM: $*"; }
[ "$(id -un)" = selkie ] || P "the guest user is $(id -un), not selkie"
[ "$(id -u)" != 0 ] || P "the terminal runs as root"
home=$(getent passwd "$(id -u)" | cut -d: -f6)
[ "$HOME" = "$home" ] || P "HOME is $HOME, passwd says $home"
[ -w "$HOME" ] || P "HOME ($HOME) isn't writable"
[ "$(cat /etc/hostname)" = selkie ] || P "/etc/hostname is $(cat /etc/hostname)"
case "$(date +%Z)" in MST | MDT) ;; *) P "the clock is in $(date +%Z), not the device's America/Denver" ;; esac
[ -n "${XDG_RUNTIME_DIR:-}" ] && [ -w "$XDG_RUNTIME_DIR" ] || P "XDG_RUNTIME_DIR (${XDG_RUNTIME_DIR:-unset}) isn't writable"
[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || P "the terminal has no session bus"
getent hosts formulae.brew.sh >/dev/null || P "DNS doesn't resolve formulae.brew.sh"

if command -v brew >/dev/null; then
  brew --version | head -n1
  prefix=$(brew --prefix)
  mkdir -p "$prefix/var/homebrew/locks" 2>/dev/null || P "brew can't write $prefix/var/homebrew"
  ro=$(find "$prefix" ! -type l ! -perm -u+w -print -quit 2>/dev/null)
  [ -z "$ro" ] || P "the Homebrew prefix isn't writable: $ro"
  # A real install, as a tester's first `brew install` would be.
  out=$(timeout 900 brew install hello 2>&1)
  rc=$?
  echo "$out" | tail -n 25
  if [ "$rc" = 0 ]; then
    got=$(hello 2>&1)
    [ "$got" = "Hello, world!" ] || P "brew installed hello, but it printed: $got"
    brew uninstall hello >/dev/null 2>&1 || P "brew uninstall hello failed"
  else
    why=$(echo "$out" | grep -m1 -iE 'error|permission|denied' || echo "$out" | tail -n1)
    P "brew install hello failed ($rc): $why"
  fi
else
  P "brew is not on PATH after the first login"
fi

[ "${BROWSER:-}" = /usr/libexec/pinniped-os/droidc-browser ] || P "BROWSER is '${BROWSER:-}'"
# No Android here: the link must appear before droidc open fails or times out.
browser_log=$(mktemp)
timeout 15 "${BROWSER:-false}" https://example.org/droidc-gate >/dev/null 2>"$browser_log" &
browser_pid=$!
sleep 1
if grep -Fxq 'Opening on Android (or open it yourself): https://example.org/droidc-gate' "$browser_log"; then
  wait "$browser_pid" || P "BROWSER failed or hung: $(cat "$browser_log")"
  grep -Fxq 'Could not reach Android; open the link above.' "$browser_log" || P "BROWSER lost the fallback: $(cat "$browser_log")"
else
  kill "$browser_pid" 2>/dev/null || true
  wait "$browser_pid" 2>/dev/null || true
  P "BROWSER did not promptly print the link: $(cat "$browser_log")"
fi
cat "$browser_log"
rm -f "$browser_log"
for t in git gh rg jq make gcc node python3 ssh adb xdg-open flatpak; do
  command -v "$t" >/dev/null || P "$t is missing"
done
if command -v flatpak >/dev/null; then
  flatpak remotes --columns=name 2>&1 | grep -qx flathub || P "Flathub isn't a Flatpak remote: $(flatpak remotes 2>&1 | head -n3)"
fi
echo "terminal done"
GUEST
OUT=$(gx "${JOIN[@]}" /usr/bin/droidc supervise -- /bin/bash -l -i /tmp/gate/terminal.sh) || true
echo "$OUT" | tail -n 80
while IFS= read -r l; do problem "terminal: ${l#PROBLEM: }"; done < <(grep '^PROBLEM: ' <<<"$OUT" || true)
grep -q '^terminal done$' <<<"$OUT" || problem "the terminal didn't finish its checks"

if [[ "$SESSION" == none ]]; then
  echo "No graphical session, as expected"
  finish
fi

# --- Selkie's compositor, on the host
case "$SESSION" in
screencast) W=1600 H=1000 APPS=(org.gnome.TextEditor.desktop org.gnome.Nautilus.desktop org.gnome.Ptyxis.desktop) ;;
wayland) W=1080 H=2340 APPS=(org.gnome.TextEditor.desktop org.gnome.Nautilus.desktop org.gnome.Console.desktop) ;;
esac
section "Selkie's compositor: headless sway at ${W}x${H}, wayland-0"
cat >"$WORK/sway.conf" <<CONF
output * mode --custom ${W}x${H}
default_border none
default_floating_border none
focus_on_window_activation focus
xwayland disable
CONF
env -u WAYLAND_DISPLAY -u DISPLAY XDG_RUNTIME_DIR="$RUNTIME" WLR_BACKENDS=headless WLR_RENDERER=pixman \
  WLR_LIBINPUT_NO_DEVICES=1 sway -d -c "$WORK/sway.conf" >"$WORK/sway.log" 2>&1 &
SWAY_PID=$!
# libwayland names the first socket wayland-1, never wayland-0, so sway can't
# be told to listen where Selkie's compositor does. Link wayland-0 to it: a
# client only ever connects to the path.
SWAY_SOCK=
for _ in $(seq 100); do
  running "$SWAY_PID" || break
  if compgen -G "$RUNTIME/sway-ipc.*.sock" >/dev/null; then
    for s in "$RUNTIME"/wayland-[1-9]*; do [[ -S "$s" ]] && SWAY_SOCK=$(basename "$s") && break; done
    [[ -n "$SWAY_SOCK" ]] && break
  fi
  sleep 0.2
done
if [[ -z "$SWAY_SOCK" ]]; then
  tail -n 30 "$WORK/sway.log"
  fatal "sway did not start$(running "$SWAY_PID" || echo ' (it exited)')"
fi
# Hold wayland-0's lock as a compositor holds its own socket's. A session's own
# compositor (Mutter, phoc) takes the first Wayland name whose lock is free,
# and libwayland unlinks the socket it finds there, so without the lock the
# session would take wayland-0 and cut Selkie's display from under its bridge.
: >"$RUNTIME/wayland-0.lock"
flock -n "$RUNTIME/wayland-0.lock" sleep infinity &
LOCK_PID=$!
sleep 0.5
running "$LOCK_PID" || fatal "can't hold $RUNTIME/wayland-0.lock"
ln -sfn "$SWAY_SOCK" "$RUNTIME/wayland-0"
echo "sway listens on $SWAY_SOCK, linked as wayland-0"
SWAYSOCK=$(compgen -G "$RUNTIME/sway-ipc.*.sock" | head -n1)
export SWAYSOCK
swaymsg -t get_outputs | jq -c '.[] | {name, rect}'

views() {
  swaymsg -t get_tree | jq -c '[.. | objects | select(.pid? != null and (.type == "con" or .type == "floating_con"))
    | {app_id, class: .window_properties.class?, name, pid, rect}]'
}
# shot NAME: the compositor's frame as $WORK/NAME.ppm and .png.
shot() {
  XDG_RUNTIME_DIR=$RUNTIME WAYLAND_DISPLAY=wayland-0 grim -t ppm "$WORK/$1.ppm" 2>>"$WORK/grim.log" || return 1
  python3 "$HERE/frame.py" png "$WORK/$1.ppm" "$WORK/$1.png"
}
# blank NAME [MAX_DOMINANT]: whether the frame shows nothing (frame.py stats).
blank() { ! python3 "$HERE/frame.py" stats "$WORK/$1.ppm" ${2:+"$2"} >"$WORK/$1.json"; }
changed() { python3 "$HERE/frame.py" diff "$WORK/$1.ppm" "$WORK/$2.ppm" "${3:-0.03}" >"$WORK/$2-diff.json"; }

shot empty || fatal "grim can't read sway's frames: $(tail -n3 "$WORK/grim.log")"
blank empty || problem "the frame check is broken: sway's empty output doesn't count as blank ($(cat "$WORK/empty.json"))"

# --- Portals. GTK and libadwaita apps ask xdg-desktop-portal for settings,
# the file chooser and more as they start, and wait 25s for each call that
# goes unanswered, so a portal that never answers makes every app slow to open.
if [[ "$SESSION" != none ]]; then
  section "xdg-desktop-portal answers on the session bus"
  t0=$SECONDS
  if out=$(on_bus WAYLAND_DISPLAY=wayland-0 gdbus call --session --timeout 40 \
    --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop \
    --method org.freedesktop.DBus.Properties.Get org.freedesktop.portal.Settings version 2>&1); then
    echo "portal Settings version $out after $((SECONDS - t0))s"
    on_bus gdbus call --session --timeout 10 --dest org.freedesktop.portal.Desktop \
      --object-path /org/freedesktop/portal/desktop --method org.freedesktop.portal.Settings.ReadOne \
      org.freedesktop.appearance color-scheme 2>&1 | sed 's/^/color-scheme: /' || true
  else
    echo "$out" | tail -n 5
    diagnose
    problem "xdg-desktop-portal didn't answer in 40s, so every GTK app waits on it as it opens"
  fi
fi

# The portal calls an app gave up on as it started (GLib logs each one).
portal_waits() {
  local waits
  waits=$(grep -c 'Cannot get portal .* Timeout was reached' "$WORK/$2.log" 2>/dev/null || true)
  [[ "${waits:-0}" -eq 0 ]] || problem "$1 waited for xdg-desktop-portal $waits times as it started (25s each): $(grep -o 'portal [^ ]* version' "$WORK/$2.log" | tr '\n' ' ')"
}

# --- Apps on their own, as Selkie's Apps tab opens them
section "apps on their own (supervise --systemd auto -- argv)"
J apps | jq '.data' >"$WORK/apps.json"
jq -r '.apps[] | "\(.id)\t\(.name)"' "$WORK/apps.json" | head -n 60
mapfile -t CANDIDATES < <(python3 "$HERE/selkie.py" apps "$WORK/apps.json" "${APPS[@]}")
OPENED=0
TRIED=0
for c in "${CANDIDATES[@]}"; do
  id=$(jq -r .id <<<"$c")
  stem=${id%.desktop}
  echo "-- $id: $(jq -c '{argv, alone, dbus, wm_class, icon}' <<<"$c")"
  if [[ "$(jq -r .alone <<<"$c")" != true ]]; then
    problem "$id: Selkie's Apps tab can't open it on its own"
    continue
  fi
  icon=$(jq -r '.icon // empty' <<<"$c")
  [[ -n "$icon" && -f "$icon" ]] || problem "$id: droidc found no icon file for Selkie to show"
  TRIED=$((TRIED + 1))
  mapfile -t argv < <(jq -r '.argv[]' <<<"$c")
  wm=$(jq -r '.wm_class // empty' <<<"$c")
  name=app-$stem
  gbg "$name" "${DIAG[@]}" "${SESSION_DEFAULTS[@]}" "${JOIN[@]}" "${WAYLAND_ONLY[@]}" WAYLAND_DISPLAY=wayland-0 \
    /usr/bin/droidc supervise --systemd auto -- "${argv[@]}"
  seen=
  t0=$SECONDS
  for _ in $(seq 120); do
    if views | jq -e --arg a "$stem" --arg w "$wm" '
      def lc: (. // "") | ascii_downcase;
      any(.[]; (.app_id | lc) == ($a | lc) or ($w != "" and ((.app_id | lc) == ($w | lc) or (.class | lc) == ($w | lc))))' >/dev/null; then
      seen=1
      break
    fi
    alive "$name" || break
    sleep 1
  done
  if [[ -z "$seen" ]]; then
    echo "windows: $(views)"
    tail_log "$name" 60
    diagnose
    problem "$id opened no window in 120s$(alive "$name" || echo ' (its process exited)')"
    portal_waits "$id" "$name"
    gstop "$name"
    continue
  fi
  echo "its window came after $((SECONDS - t0))s"
  sleep 4 # its first frames
  echo "window: $(views | jq -c '.[0] | {app_id, name, rect}')"
  if ! shot "$name"; then
    problem "$id: grim failed"
  elif blank "$name" 1; then
    problem "$id's window is blank ($(cat "$WORK/$name.json"))"
  elif ! changed empty "$name" 0.2; then
    problem "$id's window barely covers the screen ($(cat "$WORK/$name-diff.json"))"
  else
    echo "$id shows: $(jq -c '{dominant, colours}' "$WORK/$name.json")"
    OPENED=$((OPENED + 1))
  fi
  portal_waits "$id" "$name"
  gstop "$name"
  for _ in $(seq 20); do
    [[ "$(views | jq length)" == 0 ]] && break
    sleep 0.5
  done
done
echo "opened $OPENED of $TRIED apps"
[[ $TRIED -ge 2 ]] || problem "only $TRIED of ${APPS[*]} are in the image for Selkie's Apps tab"

# --- The graphical session, as Selkie starts it
# phosh_checks: what a phone user would hit in Phosh under Selkie, from the
# clients' Wayland calls since the session started. droidc's guest user has no
# password, so a lock screen can't be unlocked; and Android owns the screen,
# so phosh turning its output off takes the window away from Selkie.
phosh_checks() {
  [[ "$SESSION" == wayland ]] || return 0
  local calls
  calls=$(tail -n +"$((SESSION_FROM + 1))" "$WORK/keeper.log" | grep -avE '^journal: ' || true)
  if grep -qaF '"phosh lockscreen")' <<<"$calls"; then
    problem "Phosh started on its lock screen, and Selkie's user has no password to unlock it (factory #172)"
  fi
  if grep -qaE 'zwlr_output_power_v1#[0-9]+\.set_mode\(0\)' <<<"$calls"; then
    problem "Phosh turned its screen off when idle, so Selkie's window went away (factory #72)"
  fi
  # The image's session label names the desktop (#156); phosh and the apps it
  # starts read it from XDG_CURRENT_DESKTOP.
  local pid desktop
  for pid in $(pgrep -u "$U" -x phosh 2>/dev/null); do
    desktop=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^XDG_CURRENT_DESKTOP=//p')
    [[ "$desktop" == Phosh:GNOME ]] \
      || problem "Phosh's session has XDG_CURRENT_DESKTOP=${desktop:-unset}, want Phosh:GNOME"
  done
}

section "the session Selkie starts on a $FIRST_DEVICE: ${SID:-none} (supervise --session)"
if [[ -z "$SID" || "$SID" == - ]]; then
  problem "Selkie would start no session on a $FIRST_DEVICE"
  finish
fi
# For a nested session (Phosh), log the clients' Wayland calls. They are the
# only way to see what phosh did: whether it said the shell is up (phoc keeps
# a black shield over its output until it does), whether it started on its
# lock screen, and whether it turned the screen off.
SESSION_DEBUG=()
[[ "$SESSION" == wayland ]] && SESSION_DEBUG=(WAYLAND_DEBUG=client)
SESSION_FROM=$(wc -l <"$WORK/keeper.log")
gbg session "${DIAG[@]}" "${SESSION_DEFAULTS[@]}" "${JOIN[@]}" WAYLAND_DISPLAY=wayland-0 "${SESSION_DEBUG[@]}" \
  /usr/bin/droidc supervise --session --systemd auto --session-id "$SID" --width "$W" --height "$H" --scale 1
# Wait for a window that shows something. Note when the window came and went
# and keep the last frame, so a failure says which of the three it was: no
# window, a window that stayed blank, or one that went away.
up= mapped= unmapped= shots=0
for i in $(seq 100); do
  sleep 3
  alive session || break
  if [[ "$(views | jq length)" -eq 0 ]]; then
    [[ -n "$mapped" && -z "$unmapped" ]] && unmapped=$((i * 3))
    continue
  fi
  [[ -n "$mapped" ]] || mapped=$((i * 3))
  unmapped=
  shot session-start || continue
  shots=$((shots + 1))
  if ! blank session-start; then
    up=$((i * 3))
    break
  fi
done
[[ "$(readlink "$RUNTIME/wayland-0")" == "$SWAY_SOCK" ]] ||
  problem "the $SID session took wayland-0, Selkie's display ($(ls -l "$RUNTIME"/wayland-* 2>&1 | tr '\n' ' '))"
if [[ -z "$up" ]]; then
  echo "windows: $(views)"
  tail_log session 150
  DIAGNOSED=
  diagnose
  if [[ -z "$mapped" ]]; then
    what="opened no window"
  else
    what="showed a window after ${mapped}s, but it stayed blank in $shots frames"
    [[ -n "$unmapped" ]] && what+=" and was gone by ${unmapped}s"
    echo "== the session's last frame: $(cat "$WORK/session-start.json")"
    python3 "$HERE/frame.py" ascii "$WORK/session-start.ppm" || true
    if [[ "$SESSION" == wayland ]]; then
      echo "== the shell's state, as phoc and phosh tell it"
      grep -ahiE 'shell state|shield|\(phosh:[0-9]+\): [a-z-]*-(WARNING|CRITICAL)' "$WORK/keeper.log" "$WORK/session.log" 2>/dev/null |
        grep -avE 'keybinding|Found icon of unknown type' | cut -c1-240 | head -n 40 || true
      # phosh's own Wayland calls to phoc (the lines without phoc's journal
      # prefix): whether it said the shell is up, and the layer surfaces it
      # made (panels, lock screen, home) with their sizes.
      echo "== phosh's calls to phoc: shell state, layer surfaces, locks"
      grep -avE '^journal: ' "$WORK/keeper.log" |
        grep -aE 'phosh_private#[0-9]+\.(set_shell_state|get_)|zwlr_layer_shell_v1#[0-9]+\.get_layer_surface|zwlr_layer_surface_v1#[0-9]+\.(set_size|configure)|ext_session_lock|zwlr_output_power_v1#[0-9]+\.set_mode|idled' |
        cut -c1-200 | head -n 60 || true
    fi
  fi
  alive session || what+=" (it exited)"
  problem "in 300s the $SID session $what"
  phosh_checks
  finish
fi
echo "the session showed its first frame after ${up}s: $(views | jq -c '[.[] | {app_id, name}]')"
sleep 20 # the shell settles: animations, the overview, first-run dialogs
shot session || problem "grim failed on the session"
if blank session; then problem "the session's screen went blank ($(cat "$WORK/session.json"))"; fi
alive session || { tail_log session 150; fatal "the $SID session exited after its first frame"; }
phosh_checks

# The session's own compositor socket, for its apps.
SOCK=
for s in "$RUNTIME"/wayland-[1-9]*; do
  [[ "$(basename "$s")" == "$SWAY_SOCK" ]] && continue
  [[ -S "$s" && ( -z "$SOCK" || "$s" -nt "$RUNTIME/$SOCK" ) ]] && SOCK=$(basename "$s")
done
[[ -n "$SOCK" ]] || problem "the session made no Wayland socket of its own"
echo "session socket: ${SOCK:-none}"
case "$SESSION" in screencast) SHELL_PROC=gnome-shell ;; wayland) SHELL_PROC=phosh ;; esac
pgrep -u "$U" -x "$SHELL_PROC" >/dev/null || problem "no $SHELL_PROC process in the session"

# The session bus names it owns. Every app the gate opens is a GApplication,
# which owns its app id there while it runs. (GNOME Shell's own window list,
# org.gnome.Shell.Introspect, only answers in unsafe mode.)
section "apps in the session"
DIAGNOSED= # the first app that doesn't show here gets its own look at the session
prev=session
SOPENED=0
STRIED=0
for c in "${CANDIDATES[@]}"; do
  [[ -n "$SOCK" ]] || break
  id=$(jq -r .id <<<"$c")
  path=$(jq -r .path <<<"$c")
  stem=${id%.desktop}
  name=session-$stem
  argv0=$(jq -r '.argv[0] // empty' <<<"$c")
  STRIED=$((STRIED + 1))
  # As the session's own launcher would. GNOME Shell and Phosh activate a
  # DBusActivatable app over the session bus from their own connection, and
  # the bus starts it on the display droidc announced to it; `gio launch`
  # sends that call and exits before it is delivered, so the gate makes the
  # call itself and waits for the answer. Other apps: gio launch, on the
  # session's display.
  if [[ "$(jq -r '.dbus // false' <<<"$c")" == true ]]; then
    objpath="/${stem//./\/}"
    objpath=${objpath//-/_}
    gbg "launch-$stem" "${JOIN[@]}" WAYLAND_DISPLAY="$SOCK" XDG_SESSION_TYPE=wayland \
      /usr/bin/droidc supervise -- /bin/sh -c 'gdbus call --session --timeout 120 --dest "$1" --object-path "$2" \
        --method org.freedesktop.Application.Activate "{}" || exit 1; exec sleep 900' sh "$stem" "$objpath"
  else
    gbg "launch-$stem" "${JOIN[@]}" WAYLAND_DISPLAY="$SOCK" XDG_SESSION_TYPE=wayland \
      /usr/bin/droidc supervise -- /bin/sh -c 'gio launch "$1" || exit 1; exec sleep 900' sh "$path"
  fi
  ok=
  for _ in $(seq 40); do
    sleep 3
    shot "$name" || continue
    if changed "$prev" "$name"; then
      if bus_names | grep -q "'$stem'"; then
        ok=1
        break
      fi
    fi
    alive "launch-$stem" || break
  done
  if [[ -z "$ok" ]]; then
    tail_log "launch-$stem" 30
    bus_names | grep -q "'$stem'" || echo "$stem isn't on the session bus: $(bus_names | head -c 2000)"
    ps -u "$U" -o pid,etimes,args 2>/dev/null | grep -E "gio launch|$stem${argv0:+|$argv0}" | grep -v grep | cut -c1-200 || true
    # gio launch asks the session bus to activate a DBusActivatable app and
    # exits without waiting: what the bus and systemd made of it is in the
    # keeper's journal.
    echo "== $stem in the keeper's journal"
    grep -aF -e "$stem" ${argv0:+-e "$argv0"} "$WORK/keeper.log" 2>/dev/null | cut -c1-240 | tail -n 30 || true
    diagnose
    problem "$id didn't show in the $SID session in 120s ($(cat "$WORK/$name-diff.json" 2>/dev/null || echo 'no frame'))"
    continue
  fi
  sleep 4
  shot "$name" || true
  if blank "$name"; then
    problem "the session went blank after opening $id ($(cat "$WORK/$name.json"))"
  else
    echo "$id shows in the session: $(jq -c .changed "$WORK/$name-diff.json") of the screen changed"
    SOPENED=$((SOPENED + 1))
  fi
  prev=$name
done
echo "opened $SOPENED of $STRIED apps in the session"

section "the session after its apps"
sleep 5
shot session-end || problem "grim failed on the session's last frame"
if blank session-end; then problem "the session ended up blank ($(cat "$WORK/session-end.json"))"; fi
alive session || { tail_log session 150; problem "the $SID session exited while its apps opened"; }
pgrep -u "$U" -x "$SHELL_PROC" >/dev/null || problem "$SHELL_PROC exited while the apps opened"
[[ ${#PROBLEMS[@]} -eq 0 ]] || tail_log session 80
finish
