#!/usr/bin/env bash
# The droidc gate: start a -droidc image under droidc the way Selkie does, and
# check what a tester would, before CI publishes the tag (factory#45,
# droidc-dev/droidc#63). docs/droidc-gate.md says what it checks and why.
#
# Usage: tests/droidc-gate.sh DROIDC REF SESSION IMAGE
#   DROIDC   a droidc binary for this machine (droidc's static musl build), with
#            cgshim.so, ifshim.so and bufshim.so (droidc's glibc shims) and, for
#            wayland sessions, selkie-compositor (Selkie's compositor built for
#            Linux) beside it
#   REF      the image, e.g. localhost:5000/harbor:45-droidc
#   SESSION  the default session the image must offer and start:
#            none        no graphical session (Monk)
#            screencast  headless compositor shown through droidc's bridge (Harbor)
#            wayland     nested in Selkie's compositor (Hooded, Harp, Ringed,
#                        Elephant, Weddell)
#   IMAGE    the image's id in images.toml (harbor-droidc), for its catalog entry
#
# Env: GATE_UNSIGNED=1 passes --insecure-allow-unsigned (images in a local
# registry before signing). GATE_WORK picks the work directory, where the logs
# and screenshots end up. Graphical images need selkie-compositor beside DROIDC
# and jq on the host. GATE_SETTLE is how many seconds a session's shell gets to
# settle after its first frame (default 20): more where its programs are emulated.
#
# How it stands in for Selkie (proot mode, the one most phones use):
#   - the guest runs as the app's uid (the runner's), named selkie in a
#     generated /etc/passwd with the shell spec's HOME, under `droidc enter`
#     without a pid namespace (Android has none), then setpriv to that uid.
#     droidc's own tests found proot unreliable on GitHub runners.
#   - Selkie's writable /tmp, /run and /dev/shm, its resolv.conf, hostname,
#     hosts, timezone and /etc/localtime link, locale.conf, the shell spec's
#     environment plus TZ, LANG and the adb socket.
#   - Selkie's processes: the user-services keeper, a terminal
#     (`supervise -- bash -l`), each app on its own (`supervise --systemd auto
#     -- argv`) and the graphical session (`supervise --session ...`), each with
#     the environment Selkie gives it.
#   - Selkie's compositor, built for Linux, on the host at $XDG_RUNTIME_DIR/
#     wayland-0: in app mode for each app on its own, in session mode for the
#     session. Its stats count its windows; its frames are read back as PPM.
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
SETTLE=${GATE_SETTLE:-20}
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
  declare -F comp_stop >/dev/null && comp_stop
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
[[ "$renderer" == "$SESSION" ]] || problem "default session renderer is '$renderer', want '$SESSION' ($(J session list | jq -c '.data'))"
# Hooded alone has the session as labels too (images.toml, session_compat).
if grep -Eq '^VARIANT_ID="?hooded-droidc"?$' "$RF/usr/lib/os-release"; then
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
# hosts: the hostname on loopback, then the image's own names.
{ printf '127.0.0.1\tselkie\n::1\tselkie\n'; cat "$RF/etc/hosts" 2>/dev/null || true; } >"$GEN/hosts"
echo "$ZONE" >"$GEN/timezone"
# localtime: a relative link in the image to its zoneinfo, which glib, GNOME and
# Java read rather than $TZ (GuestFiles.localtime); else a copy, bound.
if [[ -f "$RF/usr/share/zoneinfo/$ZONE" ]]; then
  if ! { rm -f "$RF/etc/localtime" && ln -s "../usr/share/zoneinfo/$ZONE" "$RF/etc/localtime"; } 2>/dev/null &&
    ! sudo sh -c 'rm -f "$1/etc/localtime" && ln -s "../usr/share/zoneinfo/$2" "$1/etc/localtime"' sh "$RF" "$ZONE"; then
    cp "$RF/usr/share/zoneinfo/$ZONE" "$GEN/localtime"
  fi
else
  problem "the image has no tzdata for $ZONE: /etc/localtime stays unset"
fi
# LANG: the device's language where the image has it, else C.UTF-8
# (GuestFiles.guestLang), seeded into a missing /etc/locale.conf.
LOCALE=en_US
GLANG=C.UTF-8
[[ -d "$RF/usr/lib/locale/$LOCALE.utf8" || -f "$RF/usr/lib/locale/locale-archive" ]] && GLANG=$LOCALE.UTF-8
if [[ "$GLANG" != C.UTF-8 && ! -e "$RF/etc/locale.conf" && ! -L "$RF/etc/locale.conf" ]]; then
  echo "LANG=$GLANG" >"$RF/etc/locale.conf" 2>/dev/null ||
    echo "LANG=$GLANG" | sudo tee "$RF/etc/locale.conf" >/dev/null || true
fi
echo "LANG $GLANG, localtime $(readlink "$RF/etc/localtime" 2>/dev/null || echo "bound copy")"

# Selkie's binds, in its order, then the shell spec's again: `droidc enter`
# applies the spec's binds before these, and Selkie's /run would hide
# /run/droidc/root.
ENTER=(--bind "$D:/usr/bin/droidc")
for shim in cgshim ifshim bufshim; do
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
for f in group hostname hosts localtime passwd timezone; do
  [[ -f "$GEN/$f" ]] && ENTER+=(--bind "$GEN/$f:/etc/$f")
done
while IFS=$'\t' read -r host guest; do
  [[ -n "$host" ]] && ENTER+=(--bind "$host:$guest")
done < <(jq -r '.data.binds[]? | [.host, .guest] | @tsv' <<<"$SPEC")

# The guest's environment: the shell spec's, then the device's TZ and LANG and
# the adb socket where the image sets none (ProotCommandBuilder.environment).
ENV=()
while IFS= read -r kv; do ENV+=("$kv"); done < <(jq -r '.data.env | to_entries[] | select(.key | startswith("LD_") | not) | "\(.key)=\(.value)"' <<<"$SPEC")
has_env() { printf '%s\n' "${ENV[@]}" | grep -q "^$1="; }
has_env TZ || ENV+=("TZ=$ZONE")
has_env LANG || ENV+=("LANG=$GLANG")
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
    /usr/bin/env -i "${ENV[@]}" "${extra[@]}" /bin/sh -c 'umask 022; cd "$0" 2>/dev/null; exec "$@"' "$CWD" "$@")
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
  for pid in $(pgrep -u "$U" -x 'phoc|gnome-shell|phosh|kwin_wayland|plasmashell|lomiri|gst-launch-1.0' 2>/dev/null); do
    echo "$pid $(tr '\0' ' ' <"/proc/$pid/cmdline" | cut -c1-120)"
    tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null |
      grep -E '^(WAYLAND_DISPLAY|WLR_[A-Z_]*|XDG_(CURRENT_DESKTOP|SESSION_TYPE|RUNTIME_DIR)|GDK_BACKEND|DISPLAY)=' | sed 's/^/  /'
    # Where it is stuck, and whether it holds a connection to Selkie's compositor.
    echo "  threads: $(for t in /proc/$pid/task/*; do printf '%s:%s:%s ' "$(cat "$t/comm" 2>/dev/null)" \
      "$(cut -d' ' -f3 "$t/stat" 2>/dev/null)" "$(cat "$t/wchan" 2>/dev/null)"; done)"
    # A client's end of a socket has no path; the compositor's end does, and
    # names the client's end as its peer.
    echo "  connections to the host compositor: $(comm -12 \
      <(ls -l "/proc/$pid/fd" 2>/dev/null | grep -o 'socket:\[[0-9]*\]' | tr -dc '0-9\n' | sort -u) \
      <(ss -x 2>/dev/null | awk -v p="$RUNTIME/wayland-0" '$5 == p {print $8}' | sort -u) | wc -l)"
  done
  echo "== Wayland sockets: $(cd "$RUNTIME" && ls -l wayland-* 2>&1 | awk '{print $9, $10, $11}' | tr '\n' ';')"
  echo "== Selkie's compositor ($COMP_NAME): $(comp_stats 2>&1 | head -c 600)"
  echo "== its log (tail)"
  tail -n 30 "$WORK/$COMP_NAME.compositor.log" 2>/dev/null || true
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
  grep -aE '^journal: (phoc|gnome-shell|mutter|phosh|kwin_wayland|plasmashell|lomiri|asteroid-launcher|gamescope|gamescope-wl|surface-manager): ' "$WORK/keeper.log" 2>/dev/null |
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
# Without $TZ, as glib, GNOME and Java read it: /etc/localtime.
case "$(env -u TZ date +%Z)" in MST | MDT) ;; *) P "/etc/localtime gives $(env -u TZ date +%Z), not America/Denver" ;; esac
getent hosts selkie >/dev/null || P "the hostname selkie doesn't resolve (/etc/hosts)"
[ -n "${XDG_RUNTIME_DIR:-}" ] && [ -w "$XDG_RUNTIME_DIR" ] || P "XDG_RUNTIME_DIR (${XDG_RUNTIME_DIR:-unset}) isn't writable"
[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || P "the terminal has no session bus"
getent hosts formulae.brew.sh >/dev/null || P "DNS doesn't resolve formulae.brew.sh"

# 32-bit ARM (Debian armhf): Homebrew and GitHub's gh have no build, so the
# image has a brew that says so and no gh (debian/droidc.sh).
armhf=0
[ "$(dpkg --print-architecture 2>/dev/null)" = armhf ] && armhf=1
if [ "$armhf" = 1 ]; then
  if ! command -v brew >/dev/null; then
    P "brew is not on PATH after the first login"
  elif brew --version 2>&1 | grep -q 'no build for 32-bit ARM'; then
    echo "armhf: no Homebrew, and brew says so"
  else
    P "brew doesn't say it has no 32-bit ARM build: $(brew --version 2>&1 | head -n1)"
  fi
elif command -v brew >/dev/null; then
  brew --version | head -n1
  # brew downloads with curl and can't install its own without one.
  curl --version >/dev/null 2>&1 || P "curl doesn't run, so brew can't download anything"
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

# Selkie passes Android's language in as LANG, and Lomiri's first-run wizard
# lists only the languages locale -a has: with C alone the list is empty and
# the wizard can't be finished. Only Lomiri images need every locale; Debian's
# Monk and Baikal ship C.utf8 alone, which is all a terminal or watch needs.
if command -v lomiri >/dev/null; then
  for loc in en_US.utf8 de_DE.utf8 ja_JP.utf8; do
    locale -a 2>/dev/null | grep -qx "$loc" || P "locale $loc is missing"
  done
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
  # Flathub has no 32-bit ARM apps, so armhf images leave Flatpak out (#370).
  [ "$armhf" = 1 ] && { [ "$t" = gh ] || [ "$t" = flatpak ]; } && continue
  command -v "$t" >/dev/null || P "$t is missing"
done
if [ "$armhf" = 0 ] && command -v flatpak >/dev/null; then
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
# Selkie's own compositor, built for Linux (selkie-compositor-headless), on the
# guest's wayland-0 as in Selkie. Selkie starts one per thing it shows: in app
# mode, at Android's density, for an app on its own; in session mode for a
# desktop session. Its stats say how many windows it has and what it drew; its
# frames are read back as PPM.
HOSTCOMP=$(dirname "$D")/selkie-compositor
[[ -x "$HOSTCOMP" ]] || fatal "no selkie-compositor next to $D"
# Each desktop's shell, identity and the apps to open (the first three it has).
case "$IMAGE" in
harbor-droidc | ribbon-droidc)
  SHELL_PROC=gnome-shell DESKTOP=GNOME
  APPS=(org.gnome.TextEditor.desktop org.gnome.Nautilus.desktop org.gnome.Ptyxis.desktop org.gnome.Console.desktop) ;;
hooded-droidc)
  SHELL_PROC=phosh DESKTOP=Phosh:GNOME
  APPS=(org.gnome.TextEditor.desktop org.gnome.Nautilus.desktop org.gnome.Console.desktop) ;;
harp-droidc | ringed-droidc | elephant-droidc)
  SHELL_PROC=plasmashell DESKTOP=KDE
  APPS=(org.kde.konsole.desktop org.kde.qmlkonsole.desktop org.kde.dolphin.desktop org.kde.discover.desktop systemsettings.desktop) ;;
weddell-droidc)
  SHELL_PROC=lomiri DESKTOP=Lomiri
  APPS=(lomiri-calculator-app.desktop lomiri-clock-app.desktop lomiri-calendar-app.desktop lomiri-terminal-app.desktop) ;;
leopard-droidc)
  # gamescope's process is gamescope-wl. Leopard is game mode: gamescope runs
  # one client, Steam, which would fetch itself from Valve, so the gate has it
  # draw with vkcube instead and opens no apps. Steam is an X11 client of
  # gamescope's Xwayland, and so is vkcube here: on Wayland it reaches
  # Selkie's compositor, where gamescope's WSI layer finds none of its own
  # objects and vkcube exits, taking gamescope with it.
  SHELL_PROC=gamescope-wl SHELL_BIN=gamescope DESKTOP=gamescope
  APPS=()
  SESSION_CLIENT=("PINNIPED_GAMESCOPE_CLIENT=vkcube --wsi xcb") ;;
baikal-droidc)
  # pgrep sees 15 characters of a process's name: asteroid-launch(er).
  SHELL_PROC=asteroid-launch SHELL_BIN=asteroid-launcher DESKTOP=Asteroid
  # The watch app has no Apps tab, and Baikal packages no apps of its own yet.
  APPS=() ;;
caspian-droidc)
  # The LuneOS card shell: surface-manager.sh starts the compositor,
  # surface-manager. Its apps are web apps, and the web app manager isn't
  # packaged, so there are none to open.
  SHELL_PROC=surface-manager SHELL_BIN=surface-manager.sh DESKTOP=LuneOS
  APPS=() ;;
*) fatal "the gate doesn't know $IMAGE's desktop" ;;
esac
SHELL_BIN=${SHELL_BIN:-$SHELL_PROC}
[[ -v SESSION_CLIENT ]] || SESSION_CLIENT=()
# The screen of the image's first device, as Selkie sizes a session there
# (sides rounded down to 12, except a phone's nested shell), and Android's
# density on it (DisplayScale.of) for apps on their own.
case "$FIRST_DEVICE" in
phone) W=1080 H=2340 SCALE=2.625 ;;
tv) W=1920 H=1080 SCALE=2 ;;
desktop) W=1596 H=996 SCALE=1.5 ;;
# Selkie's watch app starts the session at the screen's own size, not rounded,
# and says its shape in SELKIE_SCREEN (Wayland has no word for it): a round
# 454 px Wear OS watch.
watch) W=454 H=454 SCALE=2 ;;
*) W=1596 H=996 SCALE=2 ;;
esac
SCREEN_ENV=()
[[ "$FIRST_DEVICE" == watch ]] && SCREEN_ENV=(SELKIE_SCREEN=round)

COMP_PID='' COMP_FD='' COMP_NAME=''
# A command on the compositor's stdin. In a subshell that ignores SIGPIPE, so a
# compositor that died fails the write instead of killing the gate.
comp_cmd() {
  [[ -n "$COMP_FD" ]] && running "$COMP_PID" || return 1
  (trap '' PIPE; echo "$*" >&"$COMP_FD") 2>/dev/null
}
comp_stop() {
  [[ -n "$COMP_PID" ]] || return 0
  comp_cmd quit 2>/dev/null || true
  exec {COMP_FD}>&-
  COMP_FD=
  for _ in $(seq 25); do running "$COMP_PID" || break; sleep 0.2; done
  kill "$COMP_PID" 2>/dev/null || true
  wait "$COMP_PID" 2>/dev/null || true
  COMP_PID=
}
# comp_start NAME [SCALE]: a fresh compositor on wayland-0, in app mode with
# SCALE. Its stats go to $WORK/NAME.stats and its log to NAME.compositor.log.
comp_start() {
  comp_stop
  COMP_NAME=$1
  local fifo=$WORK/$1.in
  rm -f "$fifo" "$RUNTIME/wayland-0" "$RUNTIME/wayland-0.lock" "$WORK/$1.frame.ppm"
  mkfifo "$fifo"
  "$HOSTCOMP" "$RUNTIME/wayland-0" "${W}x${H}" "$WORK/$1.frame.ppm" ${2:+"$2"} \
    <"$fifo" >"$WORK/$1.stats" 2>"$WORK/$1.compositor.log" &
  COMP_PID=$!
  exec {COMP_FD}>"$fifo"
  for _ in $(seq 50); do
    [[ -S "$RUNTIME/wayland-0" ]] && break
    running "$COMP_PID" || break
    sleep 0.2
  done
  [[ -S "$RUNTIME/wayland-0" ]] ||
    { tail -n 20 "$WORK/$1.compositor.log"; fatal "Selkie's compositor didn't start$(running "$COMP_PID" || echo ' (it exited)')"; }
}
# The compositor's stats as JSON, asked for now.
comp_stats() {
  local f=$WORK/$COMP_NAME.stats n
  n=$(wc -l <"$f")
  comp_cmd stats || return 0
  for _ in $(seq 30); do
    [[ $(wc -l <"$f") -gt $n ]] && break
    sleep 0.1
  done
  tail -n1 "$f"
}
# How many windows (xdg toplevels) the compositor has.
toplevels() {
  local n
  n=$(comp_stats | jq -r '.toplevels // 0' 2>/dev/null || true)
  echo "${n:-0}"
}
# shot NAME: the compositor's latest frame as $WORK/NAME.ppm and .png.
shot() {
  local f=$WORK/$COMP_NAME.frame.ppm
  rm -f "$f"
  comp_cmd save || return 1
  for _ in $(seq 30); do
    [[ -s "$f" ]] && break
    sleep 0.1
  done
  [[ -s "$f" ]] || return 1
  cp "$f" "$WORK/$1.ppm"
  python3 "$HERE/frame.py" png "$WORK/$1.ppm" "$WORK/$1.png"
}
# blank NAME [MAX_DOMINANT]: whether the frame shows nothing (frame.py stats).
blank() { ! python3 "$HERE/frame.py" stats "$WORK/$1.ppm" ${2:+"$2"} >"$WORK/$1.json"; }
changed() { python3 "$HERE/frame.py" diff "$WORK/$1.ppm" "$WORK/$2.ppm" "${3:-0.03}" >"$WORK/$2-diff.json"; }

section "Selkie's compositor at ${W}x${H} on wayland-0 (apps at ${SCALE}x)"
# What the compositor shows with nothing on it: black.
{ printf 'P6\n%d %d\n255\n' "$W" "$H"; head -c $((W * H * 3)) /dev/zero; } >"$WORK/empty.ppm"
blank empty || problem "the frame check is broken: a black screen doesn't count as blank ($(cat "$WORK/empty.json"))"
# Up while the portal check below runs, as Selkie's would be for an app.
comp_start probe "$SCALE"
comp_stats

# --- Portals. GTK and libadwaita apps ask xdg-desktop-portal for settings,
# the file chooser and more as they start, and wait 25s for each call that
# goes unanswered, so a portal that never answers makes every app slow to open.
if [[ "$SESSION" != none ]]; then
  section "xdg-desktop-portal answers on the session bus"
  t0=$SECONDS
  if ! on_bus gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
    --method org.freedesktop.DBus.ListActivatableNames 2>/dev/null | grep -q "'org.freedesktop.portal.Desktop'"; then
    echo "the image has no xdg-desktop-portal: apps get an error from the bus at once, and don't wait"
  elif out=$(on_bus WAYLAND_DISPLAY=wayland-0 gdbus call --session --timeout 40 \
    --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop \
    --method org.freedesktop.DBus.Properties.Get org.freedesktop.portal.Settings version 2>&1); then
    echo "portal Settings version $out after $((SECONDS - t0))s"
    on_bus gdbus call --session --timeout 10 --dest org.freedesktop.portal.Desktop \
      --object-path /org/freedesktop/portal/desktop --method org.freedesktop.portal.Settings.ReadOne \
      org.freedesktop.appearance color-scheme 2>&1 | sed 's/^/color-scheme: /' || true
  elif grep -q 'No such interface' <<<"$out"; then
    # The portal runs, but no backend for this desktop offers Settings: GTK
    # gets the answer at once and goes without the desktop's color scheme.
    echo "$out" | tail -n 5
    echo "::warning::droidc gate ($REF): xdg-desktop-portal answers but has no Settings interface on this desktop ($(grep -m1 '^Error:' <<<"$out" | cut -c1-160))"
  elif [[ $((SECONDS - t0)) -lt 30 ]]; then
    # droidc tells the bus at once when the portal can't start (droidc #305),
    # so apps get an error and don't wait: they open, without the portal.
    echo "$out" | tail -n 5
    diagnose
    problem "xdg-desktop-portal can't start for apps on their own ($(grep -m1 '^Error:' <<<"$out" | cut -c1-160)): they open without waiting, but without the portal's settings, file chooser or link opening"
  else
    echo "$out" | tail -n 5
    diagnose
    problem "xdg-desktop-portal didn't answer in 40s, so every GTK app waits on it as it opens"
  fi
fi

comp_stop

# The portal calls an app gave up on as it started (GLib logs each one).
portal_waits() {
  local waits
  waits=$(grep -c 'Cannot get portal .* Timeout was reached' "$WORK/$2.log" 2>/dev/null || true)
  [[ "${waits:-0}" -eq 0 ]] || problem "$1 waited for xdg-desktop-portal $waits times as it started (25s each): $(grep -o 'portal [^ ]* version' "$WORK/$2.log" | tr '\n' ' ')"
}

# --- Apps on their own, as Selkie's Apps tab opens them
section "apps on their own (supervise --systemd auto -- argv), each in its own app-mode compositor"
J apps | jq '.data' >"$WORK/apps.json"
jq -r '.apps[] | "\(.id)\t\(.name)"' "$WORK/apps.json" | head -n 60
mapfile -t CANDIDATES < <(python3 "$HERE/selkie.py" apps "$WORK/apps.json" "${APPS[@]}")
CANDIDATES=("${CANDIDATES[@]:0:3}")
# Selkie opens an app that needs its desktop only inside the session: that one
# is tried there alone. At least two must open on their own (checked below):
# where the desktop's own apps need it (Lomiri's), the first others that don't.
ALONE=$(printf '%s\n' "${CANDIDATES[@]}" | jq -s '[.[] | select(.alone)] | length')
if [[ ${#APPS[@]} -eq 0 ]]; then
  echo "no apps to open on their own for $IMAGE"
elif [[ "$ALONE" -lt 2 ]]; then
  mapfile -t ALL < <(jq -r '.apps[].id' "$WORK/apps.json")
  while IFS= read -r c; do
    [[ "$ALONE" -ge 2 ]] && break
    printf '%s\n' "${CANDIDATES[@]}" | grep -qF "\"id\":$(jq -c .id <<<"$c")" && continue
    echo "the desktop's own apps need it; also trying $(jq -r .id <<<"$c")"
    CANDIDATES+=("$c")
    ALONE=$((ALONE + 1))
  done < <(python3 "$HERE/selkie.py" apps "$WORK/apps.json" "${ALL[@]}" | jq -c 'select(.alone)')
fi
OPENED=0
TRIED=0
for c in "${CANDIDATES[@]}"; do
  id=$(jq -r .id <<<"$c")
  stem=${id%.desktop}
  echo "-- $id: $(jq -c '{argv, alone, unavailable, dbus, wm_class, icon}' <<<"$c")"
  if [[ "$(jq -r .alone <<<"$c")" != true ]]; then
    if [[ -n "$(jq -r '.unavailable // empty' <<<"$c")" ]]; then
      problem "$id: droidc says it can't start ($(jq -r .unavailable <<<"$c"))"
    else
      echo "$id needs its desktop, so Selkie opens it only in the session"
    fi
    continue
  fi
  icon=$(jq -r '.icon // empty' <<<"$c")
  [[ -n "$icon" && -f "$icon" ]] || problem "$id: droidc found no icon file for Selkie to show"
  TRIED=$((TRIED + 1))
  mapfile -t argv < <(jq -r '.argv[]' <<<"$c")
  name=app-$stem
  comp_start "$name" "$SCALE"
  gbg "$name" "${DIAG[@]}" "${SESSION_DEFAULTS[@]}" "${JOIN[@]}" "${WAYLAND_ONLY[@]}" WAYLAND_DISPLAY=wayland-0 \
    /usr/bin/droidc supervise --systemd auto -- "${argv[@]}"
  seen=
  t0=$SECONDS
  for _ in $(seq 120); do
    if [[ "$(toplevels)" -ge 1 ]]; then
      seen=1
      break
    fi
    alive "$name" || break
    sleep 1
  done
  if [[ -z "$seen" ]]; then
    tail_log "$name" 60
    diagnose
    problem "$id opened no window in 120s$(alive "$name" || echo ' (its process exited)')"
    portal_waits "$id" "$name"
    gstop "$name"
    comp_stop
    continue
  fi
  echo "its window came after $((SECONDS - t0))s"
  sleep 4 # its first frames
  echo "compositor: $(comp_stats)"
  if ! shot "$name"; then
    problem "$id: its window showed no frame"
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
  comp_stop
done
echo "opened $OPENED of $TRIED apps"
[[ ${#APPS[@]} -eq 0 || $TRIED -ge 2 ]] || problem "only $TRIED of ${APPS[*]} are in the image and open on their own in Selkie's Apps tab"

# --- The graphical session, as Selkie starts it
# phosh_checks: what a phone user would hit in Phosh under Selkie, from the
# clients' Wayland calls since the session started. droidc's guest user has no
# password, so a lock screen can't be unlocked; and Android owns the screen,
# so phosh turning its output off takes the window away from Selkie.
# What systemd did with the session's units, from the whole of the keeper's
# journal and the session's log: the tails can miss the moment a shell went
# down (factory#179). Fail when the shell's own unit was stopped on the way,
# or a unit it requires crashed; warn about crashes elsewhere.
unit_checks() {
  local logs=("$WORK/keeper.log" "$WORK/session.log") units unit dir shell_units needs su
  section "unit lifecycle (whole keeper and session output)"
  cat "${logs[@]}" 2>/dev/null |
    grep -aE 'systemd \[[^]]*\]: .*(Start(ed|ing) |Stopp(ed|ing) |Main process exited|Scheduled restart|Failed with result|[Ss]tart request repeated|Failed to start|Dependency failed|core dump)' |
    cut -c1-240 | tail -n 200 || true
  # Why systemd stopped or restarted a unit is in how the units depend on
  # each other: show that for each unit it stopped or that failed.
  units=$(cat "${logs[@]}" 2>/dev/null |
    grep -aoE 'systemd \[[^]]*\]: (Stopping |Stopped )?[A-Za-z0-9@_.-]+\.service(: (Failed with result|Scheduled restart))?' |
    grep -E 'Stopping |Stopped |Failed with|Scheduled restart' | grep -oE '[A-Za-z0-9@_.-]+\.service' | sort -u | head -n 12 || true)
  while IFS= read -r unit; do
    [[ -n "$unit" ]] || continue
    for dir in etc/systemd/user usr/lib/systemd/user; do
      [[ -f "$RF/$dir/$unit" ]] || continue
      echo "-- $dir/$unit"
      grep -E '^(Requires|Requisite|BindsTo|PartOf|Wants|After|Before|Conflicts|OnFailure|Upholds|Restart|RestartSec|StartLimit[A-Za-z]*|Type|ExecStart|ExecStop[A-Za-z]*)=' "$RF/$dir/$unit" || true
    done
  done <<<"$units"
  section "messages repeated in the whole session output (five times or more)"
  sed -E 's/0x[0-9a-f]+/0x…/g; s/^[0-9:. -]+//' "$WORK/session.log" 2>/dev/null | sort | uniq -c | sort -rn | awk '$1 >= 5' | head -n 30 | cut -c1-320 || true
  # The shell's own units: the user units that run its program.
  shell_units=$(grep -lE "^ExecStart=.*/${SHELL_BIN}( |\$)" "$RF"/{etc,usr/lib}/systemd/user/*.service 2>/dev/null |
    xargs -r -n1 basename | sort -u || true)
  if [[ "$SHELL_PROC" == lomiri ]]; then
    shell_units=$(printf '%s\nlomiri.service\n' "$shell_units" | sed '/^$/d' | sort -u)
  fi
  echo "the shell's units: $(tr '\n' ' ' <<<"${shell_units:-none}")"
  needs=
  while IFS= read -r su; do
    [[ -n "$su" ]] || continue
    # A shell can be up at the end and still have been taken down and started
    # again on the way: systemd restarts a unit along with one it Requires,
    # and stops it for good once that one runs out of restarts.
    if cat "${logs[@]}" 2>/dev/null | grep -aqE "systemd \\[[^]]*\\]: Stopping ${su//./\\.}( |\$)"; then
      problem "systemd stopped $su while the session ran"
    fi
    needs+=$(cat "$RF"/{etc,usr/lib}/systemd/user/"$su" 2>/dev/null |
      sed -n -E 's/^(Requires|BindsTo)=//p' | tr ' ' '\n' | grep '\.service$' || true)$'\n'
  done <<<"$shell_units"
  # A crash in a unit the shell requires is what takes the shell down; one
  # anywhere else is reported and left to that image.
  while IFS= read -r unit; do
    [[ -n "$unit" ]] || continue
    if grep -qxF "$unit" <<<"$needs"; then
      problem "$unit, which the $SHELL_PROC session requires, crashed"
    else
      echo "::warning::droidc gate ($REF): $unit crashed during the session"
    fi
  done < <(cat "${logs[@]}" 2>/dev/null |
    grep -aoE 'systemd \[[^]]*\]: [A-Za-z0-9@_.-]+\.service: Main process exited, code=dumped' |
    grep -oE '[A-Za-z0-9@_.-]+\.service' | sort -u)
}
phosh_checks() {
  shell_identity
  [[ "$SHELL_PROC" == phosh ]] || return 0
  local calls
  calls=$(tail -n +"$((SESSION_FROM + 1))" "$WORK/keeper.log" | grep -avE '^journal: ' || true)
  if grep -qaF '"phosh lockscreen")' <<<"$calls"; then
    problem "Phosh started on its lock screen, and Selkie's user has no password to unlock it (factory #172)"
  fi
  if grep -qaE 'zwlr_output_power_v1#[0-9]+\.set_mode\(0\)' <<<"$calls"; then
    problem "Phosh turned its screen off when idle, so Selkie's window went away (factory #72)"
  fi
}
# The desktop's identity: the shell and the apps it starts read it from
# XDG_CURRENT_DESKTOP (for Hooded, the image's session label names it, #156).
shell_identity() {
  local pid desktop
  for pid in $(pgrep -u "$U" -x "$SHELL_PROC" 2>/dev/null); do
    desktop=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^XDG_CURRENT_DESKTOP=//p')
    [[ "$desktop" == "$DESKTOP" || ( "$DESKTOP" == GNOME && "$desktop" == GNOME* ) ]] \
      || problem "$SHELL_PROC's session has XDG_CURRENT_DESKTOP=${desktop:-unset}, want $DESKTOP"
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
[[ "$SHELL_PROC" == phosh ]] && SESSION_DEBUG=(WAYLAND_DEBUG=client)
SESSION_FROM=$(wc -l <"$WORK/keeper.log")
# Session mode. (Selkie gives a phone shell its phone mode, with the screen's
# dpi, which the Linux build doesn't take.)
comp_start session
gbg session "${DIAG[@]}" "${SESSION_DEFAULTS[@]}" "${JOIN[@]}" WAYLAND_DISPLAY=wayland-0 "${SESSION_DEBUG[@]}" "${SCREEN_ENV[@]}" "${SESSION_CLIENT[@]}" \
  /usr/bin/droidc supervise --session --systemd auto --session-id "$SID" --width "$W" --height "$H" --scale 1
# Wait for a window that shows something. Note when the window came and went
# and keep the last frame, so a failure says which of the three it was: no
# window, a window that stayed blank, or one that went away.
up= mapped= unmapped= shots=0
for i in $(seq 100); do
  sleep 3
  alive session || break
  if [[ "$(toplevels)" -eq 0 ]]; then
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
[[ -S "$RUNTIME/wayland-0" ]] && running "$COMP_PID" ||
  problem "the $SID session took wayland-0, Selkie's display ($(ls -l "$RUNTIME"/wayland-* 2>&1 | tr '\n' ' '))"
if [[ -z "$up" ]]; then
  echo "compositor: $(comp_stats)"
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
    if [[ "$SHELL_PROC" == phosh ]]; then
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
  unit_checks
  finish
fi
echo "the session showed its first frame after ${up}s: $(comp_stats)"
sleep "$SETTLE" # the shell settles: animations, the overview, first-run dialogs
shot session || problem "the session showed no frame"
if blank session; then problem "the session's screen went blank ($(cat "$WORK/session.json"))"; fi
alive session || { tail_log session 150; unit_checks; fatal "the $SID session exited after its first frame"; }
phosh_checks
# Lomiri keeps its per-user settings, and its wizard saves its choices, in
# AccountsService, which droidc's system bus doesn't start: the image's
# session has to (factory#179). Asked as the guest's user, as Lomiri asks.
if [[ "$SHELL_PROC" == lomiri ]]; then
  section "AccountsService on the system bus, for Lomiri"
  # shellcheck disable=SC2016
  ACCOUNTS=$(gx /bin/sh -c '
call() { gdbus call --system --timeout 10 --dest org.freedesktop.Accounts "$@" 2>&1; }
user=$(call --object-path /org/freedesktop/Accounts --method org.freedesktop.Accounts.FindUserById "$(id -u)") \
  || { echo "accounts: no user: $user"; exit 0; }
path=$(printf "%s" "$user" | sed -n "s/.*objectpath .\([^ ]*\)..*/\1/p" | tr -d "\047,)")
[ -n "$path" ] || { echo "accounts: no user: $user"; exit 0; }
for iface in org.freedesktop.Accounts.User com.lomiri.shell.AccountsService; do
  out=$(call --object-path "$path" --method org.freedesktop.DBus.Properties.GetAll "$iface") \
    || { echo "accounts: no $iface: $out"; exit 0; }
  echo "accounts $iface: $(printf "%s" "$out" | cut -c1-300)"
done
# Saving a choice, as the wizard does: reported, not required (root owns the
# daemon'"'"'s /var/lib here, where in Selkie the app'"'"'s user owns the guest).
echo "accounts SetLanguage: $(call --object-path "$path" --method org.freedesktop.Accounts.User.SetLanguage en_US.UTF-8 | cut -c1-200)"
echo "accounts: $path"' 2>&1) || true
  grep -E '^accounts( |:)' <<<"$ACCOUNTS" || echo "$ACCOUNTS" | tail -n 5
  grep -q '^accounts: /org/freedesktop/Accounts/User' <<<"$ACCOUNTS" ||
    problem "AccountsService doesn't answer for Selkie's user on the system bus, so Lomiri can't keep its settings (factory#179)"
fi

# Selkie runs droidc's link to Android beside every desktop, and droidc's
# stand-ins for NetworkManager, ModemManager, UPower and the sensors answer only
# with it. A shell that starts fine without them can crash on what they say
# (factory#393), so give this one a phone on Wi-Fi with a SIM, as Selkie's
# files under /run/android would, and look for the same process after.
section "the session with droidc's link to Android (a phone on Wi-Fi with a SIM)"
shell_pid=$(pgrep -o -u "$U" -x "${SHELL_PROC:0:15}" 2>/dev/null) || shell_pid=
sudo mkdir -p "$GUEST/run/android/wifi" "$GUEST/run/android/telephony"
echo 'Gate Wi-Fi' | sudo tee "$GUEST/run/android/wifi/ssid" >/dev/null
echo 'Gate Mobile' | sudo tee "$GUEST/run/android/telephony/operator" >/dev/null
echo 3 | sudo tee "$GUEST/run/android/telephony/signal" >/dev/null
echo idle | sudo tee "$GUEST/run/android/telephony/call_state" >/dev/null
# Its input is JSON lines from Android, and it ends when that input closes.
# A light theme: in a dark one, a dark app window over another changes too
# little of the screen for the checks below to see it open.
rm -f "$WORK/host-link.in" && mkfifo "$WORK/host-link.in"
guest_cmd "${SESSION_DEFAULTS[@]}" "${JOIN[@]}" /usr/bin/droidc supervise -- /usr/bin/droidc host-link
"${GUEST_CMD[@]}" <"$WORK/host-link.in" >"$WORK/host-link.log" 2>&1 &
BG[host-link]=$!
exec {LINK_FD}>"$WORK/host-link.in"
# In a subshell that ignores SIGPIPE, so a link that died fails the write
# instead of killing the gate.
(trap '' PIPE; printf '%s\n' >&"$LINK_FD" \
  '{"kind":"lock-state","locked":false,"screen_on":true}' \
  '{"kind":"battery","present":true,"percent":80,"status":"discharging","plugged":false}' \
  '{"kind":"power-save","on":false}' \
  '{"kind":"network","connected":true,"validated":true,"portal":false,"metered":false,"transport":"wifi","interface":"wlan0"}' \
  '{"kind":"sensors","has_accelerometer":true,"orientation":"normal","has_light":true,"light":120.0,"has_proximity":false}' \
  '{"kind":"appearance","dark":false,"accent":"#6750A4","text_scale":1.0}') 2>/dev/null || true
nm_up= nm_out=
for _ in $(seq 30); do
  nm_out=$(gx busctl --system get-property org.freedesktop.NetworkManager /org/freedesktop/NetworkManager \
    org.freedesktop.NetworkManager State 2>&1) && grep -q '^u ' <<<"$(tail -n1 <<<"$nm_out")" && { nm_up=1; break; }
  sleep 1
done
if [[ -z "$nm_up" ]]; then
  tail_log host-link 20
  problem "droidc's NetworkManager never answered with its link to Android ($(tail -n1 <<<"$nm_out" | cut -c1-160))"
else
  sleep 15
  now_pid=$(pgrep -o -u "$U" -x "${SHELL_PROC:0:15}" 2>/dev/null) || now_pid=
  if ! alive session; then
    tail_log session 150
    fatal "the $SID session exited once droidc's link to Android was up"
  elif [[ -n "$shell_pid" && "$now_pid" != "$shell_pid" ]]; then
    tail_log host-link 20
    problem "$SHELL_PROC crashed once droidc's link to Android was up (it was process $shell_pid, now ${now_pid:-none})"
  else
    echo "$SHELL_PROC stayed up with droidc's link to Android"
  fi
fi

# Selkie's control bar and Android's keyboard change the window's size two or
# three times within a few milliseconds, and the shell has to live through it
# (factory#403). systemd starts a crashed shell again, so it must be the same
# process afterwards.
section "the session lives through quick resizes"
shell_pid=$(pgrep -o -u "$U" -x "${SHELL_PROC:0:15}" 2>/dev/null) || shell_pid=
for gap in 0.002 0.01 0.03 0.06 0.12; do
  for size in "$W $((H * 94 / 100))" "$W $((H * 60 / 100))" "$H $W" "$W $H"; do
    comp_cmd size "$size" || break
    sleep "$gap"
  done
  sleep 2
done
sleep 5
if ! alive session; then
  tail_log session 150
  fatal "the $SID session exited when Selkie resized its window"
fi
now_pid=$(pgrep -o -u "$U" -x "${SHELL_PROC:0:15}" 2>/dev/null) || now_pid=
if [[ -n "$shell_pid" && "$now_pid" != "$shell_pid" ]]; then
  problem "$SHELL_PROC didn't survive quick resizes (it was process $shell_pid, now ${now_pid:-none})"
else
  echo "$SHELL_PROC survived the resizes: $(comp_stats)"
fi

# The session's own compositor socket, for its apps: a Wayland server's socket
# has a .lock beside it (wayland-1 for phoc and KWin, lomiri-0 for Lomiri).
# Caspian's compositor keeps LuneOS's runtime directory, /tmp/luna-session,
# and gives its clients the socket there by its full path.
SOCK= sock_host=
SOCK_DIR=$RUNTIME SOCK_GUEST=
[[ "$SHELL_PROC" == surface-manager ]] && SOCK_DIR=$GUEST/tmp/luna-session SOCK_GUEST=/tmp/luna-session/
for lock in "$SOCK_DIR"/*.lock; do
  s=${lock%.lock}
  [[ "$SOCK_DIR" == "$RUNTIME" && "$(basename "$s")" == wayland-0 ]] && continue # Selkie's display
  [[ "$s" == *-ei ]] && continue # gamescope's libei socket, for input emulation
  [[ -S "$s" && ( -z "$sock_host" || "$s" -nt "$sock_host" ) ]] && sock_host=$s SOCK=$SOCK_GUEST$(basename "$s")
done
[[ -n "$SOCK" ]] || problem "the session made no Wayland socket of its own"
echo "session socket: ${SOCK:-none}"
pgrep -u "$U" -x "$SHELL_PROC" >/dev/null || problem "no $SHELL_PROC process in the session"

# Lomiri's terminal and browser load their windows from QML, and a module the
# image lacks shows only when they start: one then stays up with no window,
# the other exits 0 (factory#402). So start both on Lomiri's display, and want
# each still running after 20 seconds with no load error.
if [[ "$SHELL_PROC" == lomiri && -n "$SOCK" ]]; then
  section "Lomiri's terminal and browser load their QML"
  for app in lomiri-terminal-app morph-browser; do
    gbg "qml-$app" "${SESSION_DEFAULTS[@]}" "${JOIN[@]}" WAYLAND_DISPLAY="$SOCK" QT_QPA_PLATFORM=wayland \
      /usr/bin/droidc supervise -- timeout -k 5 20 "$app"
  done
  sleep 15
  declare -A qml_up=()
  for app in lomiri-terminal-app morph-browser; do
    pgrep -u "$U" -x "${app:0:15}" >/dev/null && qml_up[$app]=1
  done
  sleep 7
  for app in lomiri-terminal-app morph-browser; do
    log=$WORK/qml-$app.log
    err=$(grep -m1 -E 'is not installed|failed to load component|Type [A-Za-z]+ unavailable' "$log" | cut -c1-160 || true)
    if [[ -n "$err" ]]; then
      tail_log "qml-$app" 20
      problem "$app didn't load its QML ($err)"
    elif [[ -z "${qml_up[$app]:-}" ]]; then
      tail_log "qml-$app" 20
      problem "$app exited within 15s of starting in Lomiri"
    else
      echo "$app: running after 15s with no load error"
    fi
  done
  for app in lomiri-terminal-app morph-browser; do gstop "qml-$app" quiet; done
fi

# Proof that the app runs: its app id on the session bus (a GApplication owns
# it while it runs), else a process of its own. (GNOME Shell's own window
# list, org.gnome.Shell.Introspect, only answers in unsafe mode.)
# app_runs ARGV0: a process of the app's own runs (its command, or a program
# under it, such as LibreOffice's soffice.bin), not the gate's launcher.
app_runs() {
  local name
  [[ -n "$1" ]] || return 1
  name=$(basename "$1")
  pgrep -u "$U" -x "${name:0:15}" >/dev/null && return 0
  pgrep -u "$U" -af -- "$name" 2>/dev/null | grep -vE 'gio launch|^[0-9]+ (/usr)?(/bin/)?(ba)?sh -c|sudo |droidc (supervise|enter)' | grep -q .
}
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
  mapfile -t argv < <(jq -r '.argv[]' <<<"$c")
  argv0=${argv[0]:-}
  STRIED=$((STRIED + 1))
  # As the session's own launcher would. GNOME Shell and Phosh activate a
  # DBusActivatable app over the session bus from their own connection, and
  # the bus starts it on the display droidc announced to it; `gio launch`
  # sends that call and exits before it is delivered, so the gate makes the
  # call itself and waits for the answer. Other apps: gio launch, on the
  # session's display, or the app's command where the image has no gio.
  if [[ "$(jq -r '.dbus // false' <<<"$c")" == true ]]; then
    objpath="/${stem//./\/}"
    objpath=${objpath//-/_}
    gbg "launch-$stem" "${JOIN[@]}" WAYLAND_DISPLAY="$SOCK" XDG_SESSION_TYPE=wayland \
      /usr/bin/droidc supervise -- /bin/sh -c 'gdbus call --session --timeout 120 --dest "$1" --object-path "$2" \
        --method org.freedesktop.Application.Activate "{}" || exit 1; exec sleep 900' sh "$stem" "$objpath"
  else
    gbg "launch-$stem" "${JOIN[@]}" WAYLAND_DISPLAY="$SOCK" XDG_SESSION_TYPE=wayland \
      /usr/bin/droidc supervise -- /bin/sh -c 'if command -v gio >/dev/null; then gio launch "$1" || exit 1; exec sleep 900; fi
        shift; exec "$@"' sh "$path" "${argv[@]}"
  fi
  ok=
  for _ in $(seq 40); do
    sleep 3
    shot "$name" || continue
    if changed "$prev" "$name"; then
      if bus_names | grep -q "'$stem'" || app_runs "$argv0"; then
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
shot session-end || problem "the session showed no last frame"
if blank session-end; then problem "the session ended up blank ($(cat "$WORK/session-end.json"))"; fi
alive session || { tail_log session 150; problem "the $SID session exited while its apps opened"; }
if ! pgrep -u "$U" -x "$SHELL_PROC" >/dev/null; then
  # Why it left: its own lines in the keeper's journal and the session's log,
  # past Lomiri's repeated QML warnings.
  echo "== $SHELL_PROC's last lines"
  grep -ahE "$SHELL_PROC|[Ss]egmentation|[Aa]bort|core dump|signal|exited|[Ff]atal|terminate" "$WORK/keeper.log" "$WORK/session.log" 2>/dev/null |
    grep -avE 'qml:[0-9]*: TypeError|Failed to get properties' | cut -c1-240 | tail -n 60 || true
  problem "$SHELL_PROC exited while the apps opened"
fi
unit_checks
[[ ${#PROBLEMS[@]} -eq 0 ]] || tail_log session 80

# Where Selkie can't run the image's systemd --user, droidc's own user
# manager starts the session's units. An image whose session is made for both
# (so far Caspian's) has to come up under it too: on its own, with no keeper,
# as supervise starts it then.
if grep -qs '^DesktopNames=LuneOS$' "$RF"/usr/share/wayland-sessions/*.desktop; then
  section "the $SID session again, under droidc's user manager (supervise --session --systemd off)"
  gstop host-link
  gstop session
  gstop keeper
  for _ in $(seq 30); do pgrep -u "$U" -x "$SHELL_PROC" >/dev/null || break; sleep 0.5; done
  if pgrep -u "$U" -x "$SHELL_PROC" >/dev/null; then
    problem "$SHELL_PROC kept running after its session and the keeper stopped"
    sudo pkill -KILL -u "$U" -x "$SHELL_PROC" 2>/dev/null || true
  fi
  comp_start session-um
  gbg session-um "${DIAG[@]}" "${SESSION_DEFAULTS[@]}" WAYLAND_DISPLAY=wayland-0 "${SCREEN_ENV[@]}" "${SESSION_CLIENT[@]}" \
    /usr/bin/droidc supervise --session --systemd off --session-id "$SID" --width "$W" --height "$H" --scale 1
  up=
  for i in $(seq 100); do
    sleep 3
    alive session-um || break
    [[ "$(toplevels)" -gt 0 ]] || continue
    shot session-um || continue
    if ! blank session-um; then
      up=$((i * 3))
      break
    fi
  done
  if [[ -n "$up" ]]; then
    echo "under droidc's user manager the session showed its first frame after ${up}s: $(comp_stats)"
    sleep 10
    um_ok=1
    alive session-um || { um_ok=; problem "the $SID session exited under droidc's user manager after its first frame"; }
    pgrep -u "$U" -x "$SHELL_PROC" >/dev/null || { um_ok=; problem "no $SHELL_PROC process in the session under droidc's user manager"; }
    if [[ -z "$um_ok" ]]; then
      # Why: the manager's own lines about the units, and the session's last words.
      echo "== the user manager's lines"
      grep -a '^user manager: ' "$WORK/session-um.log" | cut -c1-240 | tail -n 60 || true
      tail_log session-um 150
    fi
  else
    tail_log session-um 150
    problem "in 300s the $SID session showed nothing under droidc's user manager$(alive session-um || echo ' (it exited)')"
  fi
  # The compositor can come up without the services behind it: a unit the
  # manager couldn't start is a session that doesn't work.
  if grep -aE '^user manager: .*(dependency failed: |\}: (Failed|Dependency)$)' "$WORK/session-um.log"; then
    problem "droidc's user manager couldn't start all of the $SID session's units"
  fi
  gstop session-um
fi
finish
