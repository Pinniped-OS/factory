#!/usr/bin/env bash
# The droidc gate: start a -droidc image under droidc the way Selkie does, and
# check what a tester needs, before CI publishes the tag (factory#45,
# droidc-dev/droidc#63).
#
# Usage: tests/droidc-gate.sh DROIDC REF SESSION
#   DROIDC   a droidc binary for this machine (droidc's static musl build), with
#            cgshim.so, ifshim.so and bufshim.so (droidc's glibc shims) and, for
#            wayland sessions, selkie-compositor (Selkie's compositor built for
#            Linux) beside it
#   REF      the image, e.g. localhost:5000/harbor:45-droidc
#   SESSION  the default session the image must offer and start:
#            none        no graphical session (Monk)
#            screencast  headless compositor shown through droidc's bridge (Harbor)
#            wayland     nested in Selkie's compositor (Hooded, Harp, Ringed, Elephant,
#                        Leopard, Weddell, Acrophoca, Enaliarctos,
#                        Nanophoca)
#
# Env: GATE_UNSIGNED=1 passes --insecure-allow-unsigned (images in a local
# registry before signing). GATE_WORK picks the work directory. GATE_SETTLE is
# how many seconds a wayland session's shell must stay up, and has to draw in
# (default 20): more where its programs are emulated.
#
# The guest runs under `droidc enter` (namespaces + chroot, as root), then drops
# to an unprivileged user, as Selkie does with `proot -i uid:gid`. droidc's own
# tests/ci-integration.sh found Ubuntu's proot unreliable on GitHub runners.
# The same script works against droidc's CI: point REF at a published tag.
set -euo pipefail

D=$(readlink -f "$1")
REF=$2
SESSION=$3
SETTLE=${GATE_SETTLE:-20}
WORK=$(readlink -f "${GATE_WORK:-$(mktemp -d)}")
ROOT=$WORK/root
LOG=$WORK/droidc.log
U=$(id -u)
G=$(id -g)
mkdir -p "$WORK"
: >"$LOG"

fail() {
  # droidc's own logs from the guest's runtime dir, for the uploaded artifact.
  if [[ -n "${RUN:-}" && -d "$RUN/droidc" ]]; then
    cp "$RUN"/droidc/*.log "$WORK"/ 2>/dev/null || true
    for l in "$RUN"/droidc/*.log; do [[ -f "$l" ]] && { echo "== $(basename "$l") (tail)"; tail -n 40 "$l"; }; done
  fi
  echo "::error::droidc gate ($REF): $*" >&2
  exit 1
}
J() { "$D" --root "$ROOT" --json "$@" | tee -a "$LOG" | tail -n1; }
section() { echo "== $*"; }

case "$SESSION" in none | screencast | wayland) ;; *) fail "unknown SESSION '$SESSION'" ;; esac

section "droidc platform"
"$D" --json platform | tail -n1

section "switch $REF"
args=(switch "$REF")
[[ "${GATE_UNSIGNED:-0}" == 1 ]] && args+=(--insecure-allow-unsigned)
R=$(J "${args[@]}") || fail "switch failed: $(tail -n3 "$LOG")"
echo "$R" | jq -e '.ok == true' >/dev/null || fail "switch: $R"
echo "$R" | jq -c '.data.deployment.stats'
RF=$ROOT/current/rootfs
grep -q '^NAME="Pinniped OS"' "$RF/usr/lib/os-release" || fail "not a Pinniped OS image (os-release)"
grep -E '^(PRETTY_NAME|VARIANT_ID|IMAGE_VERSION)=' "$RF/usr/lib/os-release"
[[ ! -e "$RF/usr/bin/droidc" && ! -L "$RF/usr/bin/droidc" ]] || fail "the image ships /usr/bin/droidc"

section "session droidc finds"
S=$(J session show)
labels=$(J status | jq -c '.data.current.labels')
echo "$labels" | jq -e '."containers.bootc" == "1"' >/dev/null \
  || fail "flattened image is missing containers.bootc=1: $labels"
echo "$S" | jq -c .data
renderer=$(echo "$S" | jq -r '.data.renderer // "none"')
[[ "$renderer" == "$SESSION" ]] || fail "default session renderer is '$renderer', want '$SESSION' ($(J session list | jq -c '.data'))"
# The retro seals set Android's scale on their window themselves. On a Selkie
# that waits for a picture with every commit, they freeze there (Enaliarctos
# until the window changes size, which the gate does, so it passes even then).
session_args=""
if echo "$S" | jq -e '.data.exec | index("{scale}") and any(test("/(acrophoca-droidc|droidc-nested)-session$"))' >/dev/null; then
  session_args="--width 1080 --height 2340 --scale 2"
fi
# Hooded alone has the session as labels too (images.toml, session_compat).
if grep -Eq '^VARIANT_ID="?hooded-droidc"?$' "$RF/usr/lib/os-release"; then
  echo "$labels" | jq -e '."containers.droidc.session" == "Phosh:GNOME" and
    ."containers.droidc.session.renderer" == "wayland" and
    ."containers.droidc.session.exec" == "[\"env\",\"WLR_BACKENDS=wayland\",\"phosh-session\"]"' >/dev/null \
    || fail "Hooded session labels are missing or incorrect: $labels"
  echo "$S" | jq -e '.data.configured == true and .data.source == "label" and .data.name == "Phosh:GNOME" and
    .data.exec == ["env","WLR_BACKENDS=wayland","phosh-session"]' >/dev/null \
    || fail "Hooded label session is not configured correctly: $S"
else
  echo "$labels" | jq -e 'has("containers.droidc.session.renderer") | not' >/dev/null \
    || fail "unexpected session renderer label: $labels"
  echo "$labels" | jq -e 'has("containers.droidc.session.exec") | not' >/dev/null \
    || fail "unexpected session exec label: $labels"
fi

# The guest user, made the way Selkie makes it (Selkie's
# GuestFiles.passwdWithUser): "selkie" with the app uid (here the runner's)
# and the home droidc's shell spec gives, which is HOME in the spec's env.
# The guest's environment is the spec's env too, as in Selkie's terminal, so
# HOME and the rest are what a tester gets. droidc keeps /home outside the
# deployment, at $ROOT/home, so files put there on the host are in the
# guest's /home: the gate's scripts and the session's output go in
# /home/gate.
SPEC_ENV=()
while IFS= read -r kv; do SPEC_ENV+=("$kv"); done \
  < <(J shell-spec --launcher chroot | jq -r '.data.env | to_entries[] | "\(.key)=\(.value)"')
GHOME=$(J shell-spec --launcher chroot | jq -r '.data.env.HOME // "/root"')
echo "Guest user selkie, uid $U, HOME $GHOME; env: ${SPEC_ENV[*]}"
GH=$ROOT/home/gate
RUN=$ROOT/home/.gate-run
mkdir -p "$GH" "$RUN"
chmod 0700 "$RUN"
cp "$RF/etc/passwd" "$WORK/passwd"
cp "$RF/etc/group" "$WORK/group"
echo "selkie:x:$U:$G:Selkie:$GHOME:/bin/bash" >>"$WORK/passwd"
echo "selkie:x:$G:" >>"$WORK/group"

# Selkie's guest has droidc's LD_PRELOAD shims at /usr/lib/droidc; without
# them supervise runs the session without systemd --user and its journal.
SHIMS=()
for shim in cgshim ifshim bufshim; do
  so=$(dirname "$D")/$shim.so
  [[ -f "$so" ]] && SHIMS+=(--bind "$so:/usr/lib/droidc/$shim.so")
done
[[ ${#SHIMS[@]} -gt 0 ]] || echo "warn: no droidc shims next to $D, the session runs without systemd --user"

# `supervise --systemd` needs the launcher to bind droidc's writable cgroup
# stand-in over /sys/fs/cgroup (the shell spec's systemd.binds): cgshim fakes
# cgroup2 on that plain directory. `droidc enter` mounts the kernel's cgroup2
# there instead, which the gate user cannot write, so bind the spec's dirs as
# Selkie does, owned by the guest user.
SDBINDS=()
while IFS=$'\t' read -r host guest; do
  [[ -n "$host" ]] || continue
  mkdir -p "$host" && chown "$U:$G" "$host"
  SDBINDS+=(--bind "$host:$guest")
done < <(J shell-spec --launcher chroot | jq -r '.data.systemd.binds[]? | [.host, .guest] | @tsv')
[[ ${#SDBINDS[@]} -gt 0 ]] || echo "warn: the shell spec has no systemd binds"

# Run a script in the guest, as the selkie user, in a login shell. The launcher's
# /run is a root-owned tmpfs. Under Selkie the app uid owns the whole guest, so
# droidc's journal stand-in and the buses make their sockets there: give /run
# (this namespace's own tmpfs, not the host's) to the gate user first.
guest() {
  local script=$1; shift
  install -m 0755 "$script" "$GH/.gate-step"
  sudo "$D" --root "$ROOT" enter \
    --bind "$D:/usr/bin/droidc" \
    "${SHIMS[@]}" \
    "${SDBINDS[@]}" \
    --bind "$WORK/passwd:/etc/passwd" \
    --bind "$WORK/group:/etc/group" \
    -- /bin/sh -c 'chown "$1" /run && shift && exec "$@"' sh "$U:$G" \
    /usr/bin/setpriv --reuid="$U" --regid="$G" --clear-groups -- \
    /usr/bin/env -i "${SPEC_ENV[@]}" XDG_RUNTIME_DIR=/home/.gate-run "$@" \
    /bin/bash -c 'cd ~ 2>/dev/null || cd /; exec /bin/bash -l -i /home/gate/.gate-step' 2>&1
}

section "terminal: brew, BROWSER, tools (first login)"
cat >"$WORK/basics.sh" <<'GUEST'
set -u
fail() { echo "FAIL: $*"; exit 1; }
[ "$(id -u)" != 0 ] || fail "running as root"
# 32-bit ARM (Debian armhf): Homebrew and GitHub's gh have no build, so the
# image has a brew that says so and no gh (debian/droidc.sh).
armhf=0
[ "$(dpkg --print-architecture 2>/dev/null)" = armhf ] && armhf=1
command -v brew >/dev/null || fail "brew is not on PATH after the first login"
if [ "$armhf" = 1 ]; then
  brew --version 2>&1 | grep -q 'no build for 32-bit ARM' || fail "brew doesn't say it has no 32-bit ARM build"
  echo "armhf: no Homebrew, and brew says so"
else
brew --version | head -n1
# brew downloads with curl and can't install its own without one.
curl --version >/dev/null || fail "curl doesn't run, so brew can't download anything"
# droidc clears the write bits under /usr (its stand-in for bootc's read-only
# /usr), so the prefix copied from the seed must get them back: brew takes
# its locks in var/homebrew and installs into Cellar.
prefix=$(brew --prefix)
mkdir -p "$prefix/var/homebrew/locks" || fail "brew can't write $prefix/var/homebrew"
ro=$(find "$prefix" ! -type l ! -perm -u+w -print -quit 2>/dev/null)
[ -z "$ro" ] || fail "the Homebrew prefix isn't writable: $ro"
fi
# brew keeps its cache and portable Ruby under ~, so HOME has to be a
# directory the user can write. (A real brew install needs the guest's DNS,
# which the gate doesn't set up yet: #66 adds both.)
[ -d "$HOME" ] && [ -w "$HOME" ] || fail "HOME ($HOME) isn't a directory the user can write"
[ "${BROWSER:-}" = /usr/libexec/pinniped-os/droidc-browser ] || fail "BROWSER is '${BROWSER:-}'"
# No Android here: the link must appear before droidc open fails or times out.
browser_log=$(mktemp)
timeout 15 "$BROWSER" https://example.org/droidc-gate >/dev/null 2>"$browser_log" &
browser_pid=$!
sleep 1
if ! grep -Fxq 'Opening on Android (or open it yourself): https://example.org/droidc-gate' "$browser_log"; then
  kill "$browser_pid" 2>/dev/null || true
  wait "$browser_pid" 2>/dev/null || true
  fail "BROWSER did not promptly print the link: $(cat "$browser_log")"
fi
wait "$browser_pid" || fail "BROWSER failed or hung: $(cat "$browser_log")"
grep -Fxq 'Could not reach Android; open the link above.' "$browser_log" || fail "BROWSER lost the fallback: $(cat "$browser_log")"
cat "$browser_log"
rm -f "$browser_log"
for t in git gh rg jq make gcc node python3 ssh adb xdg-open; do
  [ "$armhf" = 1 ] && [ "$t" = gh ] && continue
  command -v "$t" >/dev/null || fail "$t is missing"
done
echo "basics OK"
GUEST
OUT=$(guest "$WORK/basics.sh") || true
echo "$OUT"
grep -q '^basics OK$' <<<"$OUT" || fail "terminal checks failed"

case "$SESSION" in
none)
  echo "No graphical session, as expected"
  ;;
screencast)
  section "start the session (headless compositor, one frame through droidc's bridge)"
  cat >"$WORK/session.sh" <<'GUEST'
set -u
rm -f /home/gate/frame.png
DROIDC_JOURNAL=stderr DROIDC_SYSTEMD_STDIO=inherit \
  timeout 300 droidc supervise --session --systemd auto -- droidc bridge --dump-frame /home/gate/frame.png --timeout 180
rc=$?
# On a line of its own: a journal line cut off without a newline would otherwise run into it.
printf '\nsupervise exited %s\n' "$rc"
GUEST
  OUT=$(guest "$WORK/session.sh") || true
  echo "$OUT" | tail -n 60
  [[ -s "$GH/frame.png" ]] || fail "the session showed no frame"
  head -c 8 "$GH/frame.png" | od -An -tx1 | grep -q '89 50 4e 47' || fail "frame.png is not a PNG"
  echo "Session started: $(stat -c %s "$GH/frame.png") byte frame"
  ;;
wayland)
  section "start the session (nested in Selkie's compositor, at a phone's size)"
  HOST=$(dirname "$D")/selkie-compositor
  [[ -x "$HOST" ]] || fail "no selkie-compositor next to $D"
  # Its stats, every few seconds, say what the session drew.
  # Once the shell is up it asks for resizes: Selkie's control bar and
  # Android's keyboard change the size two or three times within a few
  # milliseconds, and a shell has to live through it (factory#403).
  while sleep 3; do
    echo stats
    [[ -e "$GH/.resize" ]] || continue
    rm -f "$GH/.resize"
    for gap in 0.002 0.01 0.03 0.06 0.12; do
      for size in "1080 2200" "1080 1400" "2340 1080" "1080 2340"; do echo "size $size"; sleep "$gap"; done
      sleep 2
    done
    : >"$GH/.resized"
  done \
    | "$HOST" "$RUN/wayland-host" 1080x2340 "$WORK/frame.ppm" >"$WORK/compositor.log" 2>&1 &
  HPID=$!
  trap 'kill $HPID 2>/dev/null || true' EXIT
  for _ in $(seq 50); do [[ -S "$RUN/wayland-host" ]] && break; sleep 0.2; done
  [[ -S "$RUN/wayland-host" ]] || { cat "$WORK/compositor.log"; fail "Selkie's compositor did not start"; }
  cat >"$WORK/session.sh" <<'GUEST'
set -u
# The session's extra client: wait for the shell to come up and stay up.
cat >/home/gate/.gate-wait <<'WAIT'
case "${XDG_CURRENT_DESKTOP:-}" in
  Phosh:GNOME) shell=phosh ;;
  KDE) shell=plasmashell ;;
  Lomiri) shell=lomiri ;;
  LuneOS) shell=surface-manager ;;
  gamescope) shell=gamescope-wl ;;
  XFCE) shell=xfce4-panel ;;
  Enaliarctos:wlroots) shell=wlmaker ;;
  NugDesk:wlroots) shell=nugdesk-wayland ;; # NugDesk's screen, which ends with it
  Asteroid) shell=asteroid-launch ;; # pgrep sees 15 characters of asteroid-launcher
  *) echo "wrong desktop identity: ${XDG_CURRENT_DESKTOP:-unset}"; exit 1 ;;
esac
# Lomiri keeps its per-user settings in AccountsService, which droidc's system
# bus doesn't start: the image's session has to (factory#179).
accounts_probe() {
  call() { gdbus call --system --timeout 10 --dest org.freedesktop.Accounts "$@" 2>&1; }
  user=$(call --object-path /org/freedesktop/Accounts --method org.freedesktop.Accounts.FindUserById "$(id -u)") \
    || { echo "accounts: no user: $user"; return; }
  path=$(printf '%s' "$user" | sed -n "s/.*objectpath '\([^']*\)'.*/\1/p")
  [ -n "$path" ] || { echo "accounts: no user: $user"; return; }
  for iface in org.freedesktop.Accounts.User com.lomiri.shell.AccountsService; do
    out=$(call --object-path "$path" --method org.freedesktop.DBus.Properties.GetAll "$iface") \
      || { echo "accounts: no $iface: $out"; return; }
    echo "accounts $iface: $(printf '%s' "$out" | cut -c1-300)"
  done
  # Saving a choice, as the wizard does. Reported, not required: root owns
  # the daemon's /var/lib here, where in Selkie the app's user owns the guest.
  echo "accounts SetLanguage: $(call --object-path "$path" --method org.freedesktop.Accounts.User.SetLanguage en_US.UTF-8 | cut -c1-200)"
  echo "accounts: $path"
}
# The terminal and the browser load their windows from QML, and a module the
# image lacks shows only when they start: one then stays up with no window,
# the other exits 0 (factory#402). So start both in Lomiri, and want each
# still running after 20 seconds with no load error.
apps_probe() {
  pids=
  for app in lomiri-terminal-app morph-browser; do
    (
      WAYLAND_DISPLAY=lomiri-0 QT_QPA_PLATFORM=wayland timeout -k 5 20 "$app" >"/home/gate/$app.log" 2>&1
      rc=$?
      sed "s/^/app $app| /" "/home/gate/$app.log" | tail -n 40
      if grep -qE 'is not installed|failed to load component|Type [A-Za-z]+ unavailable' "/home/gate/$app.log"; then
        echo "app $app: didn't load"
      elif [ "$rc" != 124 ]; then
        echo "app $app: exited $rc"
      else
        echo "app $app: running"
      fi
    ) &
    pids="$pids $!"
  done
  # Only these: the link to Android stays up in the background.
  wait $pids
}
# Selkie runs droidc's link to Android beside every desktop, and droidc's
# stand-ins for NetworkManager, ModemManager, UPower and the sensors answer only
# with it. A shell that starts fine without them can crash on what they say
# (factory#393), so give this one a phone on Wi-Fi with a SIM, and look for
# the same process after: systemd starts a crashed shell again.
android_link() {
  local before after
  before=$(pgrep -o -x "$shell") || { echo "$shell exited"; return 1; }
  mkdir -p /run/android/wifi /run/android/telephony
  echo 'Gate Wi-Fi' >/run/android/wifi/ssid
  echo 'Gate Mobile' >/run/android/telephony/operator
  echo 3 >/run/android/telephony/signal
  echo idle >/run/android/telephony/call_state
  # The link ends with its input, which this script holds open until it exits.
  rm -f /home/gate/.link && mkfifo /home/gate/.link
  droidc host-link </home/gate/.link >/home/gate/host-link.log 2>&1 &
  exec 9>/home/gate/.link
  printf '%s\n' >&9 \
    '{"kind":"lock-state","locked":false,"screen_on":true}' \
    '{"kind":"battery","present":true,"percent":80,"status":"discharging","plugged":false}' \
    '{"kind":"power-save","on":false}' \
    '{"kind":"network","connected":true,"validated":true,"portal":false,"metered":false,"transport":"wifi","interface":"wlan0"}' \
    '{"kind":"sensors","has_accelerometer":true,"orientation":"normal","has_light":true,"light":120.0,"has_proximity":false}' \
    '{"kind":"appearance","dark":true,"accent":"#6750A4","text_scale":1.0}'
  for _ in $(seq 30); do
    busctl --system status org.freedesktop.NetworkManager >/dev/null 2>&1 && break
    sleep 1
  done
  busctl --system status org.freedesktop.NetworkManager >/dev/null 2>&1 \
    || { echo "droidc's NetworkManager never came up"; tail -n 20 /home/gate/host-link.log; return 1; }
  sleep 15
  after=$(pgrep -o -x "$shell") || after=
  [ "$after" = "$before" ] || { echo "$shell crashed once droidc's link to Android was up"; return 1; }
  echo "$shell stayed up with droidc's link to Android"
}
for i in $(seq 120); do
  if pgrep -x "$shell" >/dev/null; then
    sleep "${GATE_SETTLE:-20}"
    android_link || exit 1
    [ "$shell" != lomiri ] || apps_probe
    [ "$shell" != lomiri ] || accounts_probe
    pid=$(pgrep -o -x "$shell") || { echo "$shell exited"; exit 1; }
    # systemd starts a crashed shell again, so look for the same process.
    touch /home/gate/.resize
    for j in $(seq 60); do [ -e /home/gate/.resized ] && break; sleep 1; done
    [ -e /home/gate/.resized ] || { echo "the gate never resized the window"; exit 1; }
    sleep 5
    [ "$(pgrep -o -x "$shell")" = "$pid" ] || { echo "$shell didn't survive a resize"; exit 1; }
    echo "$shell survived the resizes"
    printf '\nshell up: %s\n' "$shell"; exit 0
  fi
  sleep 1
done
echo "$shell never started"; exit 1
WAIT
# phosh-session differs between phosh releases: show what this one runs.
if command -v phosh-session >/dev/null; then
  echo "== $(command -v phosh-session)"; sed -n '1,80p' "$(command -v phosh-session)"
fi
# CI has no journal to read later: print what reaches droidc's journal
# stand-in and the units' own output.
# Leopard's session draws a cube in place of Steam, which would fetch itself from Valve.
WAYLAND_DISPLAY=wayland-host WLR_RENDERER=pixman PINNIPED_GAMESCOPE_CLIENT=vkcube DROIDC_JOURNAL=stderr DROIDC_SYSTEMD_STDIO=inherit \
  timeout 300 droidc supervise --session ${GATE_SESSION_ARGS:-} --systemd "${GATE_SYSTEMD:-auto}" -- /bin/bash /home/gate/.gate-wait
rc=$?
# On a line of its own: a journal line cut off without a newline would otherwise run into it.
printf '\nsupervise exited %s\n' "$rc"
GUEST
  OUT=$(guest "$WORK/session.sh" GATE_SETTLE="$SETTLE" GATE_SESSION_ARGS="$session_args") || true
  # The whole output, for the uploaded artifact.
  printf '%s\n' "$OUT" >"$WORK/session.log"
  # What systemd did with the units, from the whole output: the tail below
  # can miss the moment a shell went down (factory#179).
  section "unit lifecycle (whole session output, with line numbers)"
  grep -nE 'systemd \[[^]]*\]: .*(Start(ed|ing) |Stopp(ed|ing) |Main process exited|Scheduled restart|Failed with result|[Ss]tart request repeated|Failed to start|Dependency failed|core dump)|^(shell up: |[a-z]+ (exited|never started)$|supervise exited )' \
    <<<"$OUT" | tail -n 200 || true
  # Why systemd stopped or restarted a unit is in how the units depend on
  # each other: show that for each unit it stopped or that failed.
  while IFS= read -r unit; do
    for dir in etc/systemd/user usr/lib/systemd/user; do
      [[ -f "$RF/$dir/$unit" ]] || continue
      echo "-- $dir/$unit"
      grep -E '^(Requires|Requisite|BindsTo|PartOf|Wants|After|Before|Conflicts|OnFailure|Upholds|Restart|RestartSec|StartLimit[A-Za-z]*|Type|ExecStart|ExecStop[A-Za-z]*)=' "$RF/$dir/$unit" || true
    done
  done < <(grep -oE 'systemd \[[^]]*\]: (Stopping |Stopped )?[A-Za-z0-9@_.-]+\.service(: (Failed with result|Scheduled restart))?' <<<"$OUT" \
    | grep -E 'Stopping |Stopped |Failed with|Scheduled restart' | grep -oE '[A-Za-z0-9@_.-]+\.service' | sort -u | head -n 12)
  # A message logged hundreds of times, and which renderer the shell and its
  # clients ended up with, are also lost to the tail.
  section "messages repeated in the whole session output (five times or more)"
  sed -E 's/0x[0-9a-f]+/0x…/g' <<<"$OUT" | sort | uniq -c | sort -rn | awk '$1 >= 5' | head -n 30 | cut -c1-320 || true
  section "rendering (whole session output, counted)"
  grep -iE 'MESA|ZINK|EGL|llvmpipe|softpipe|lavapipe|swrast|pixman|OpenGL|GL_(RENDERER|VENDOR|VERSION)|renderer|graphics platform|mir::graphics|wl_drm|dmabuf' <<<"$OUT" \
    | sed -E 's/0x[0-9a-f]+/0x…/g' | sort | uniq -c | sort -rn | head -n 40 | cut -c1-320 || true
  section "session output (tail)"
  # Lomiri's menus log the same QML TypeError hundreds of times; it would
  # push why a shell left out of the lines shown.
  echo "$OUT" | grep -v 'qml:[0-9]*: TypeError: Cannot read property' | tail -n 150
  grep -q '^shell up: ' <<<"$OUT" || { echo "== compositor.log (tail)"; tail -n 5 "$WORK/compositor.log"; fail "the session did not start"; }
  grep -q '^supervise exited 0$' <<<"$OUT" || fail "supervise did not exit cleanly"
  # A shell that is up at the end can still have been taken down and started
  # again on the way: systemd restarts a unit along with one it Requires, and
  # stops it for good once that one runs out of restarts (factory#179).
  shell_unit="$(sed -n 's/^shell up: //p' <<<"$OUT" | head -n 1).service"
  if grep -E "systemd \\[[^]]*\\]: Stopping ${shell_unit//./\\.}( |\$)" <<<"$OUT"; then
    fail "systemd stopped ${shell_unit} while the session was starting"
  fi
  # A crash in a unit the shell's unit requires is what takes the shell down;
  # one anywhere else is reported and left to that image.
  needs=$(cat "$RF"/{etc,usr/lib}/systemd/user/"$shell_unit" 2>/dev/null \
    | sed -n -E 's/^(Requires|BindsTo)=//p' | tr ' ' '\n' | grep '\.service$' || true)
  while IFS= read -r unit; do
    [[ -n "$unit" ]] || continue
    if grep -qxF "$unit" <<<"$needs"; then
      fail "$unit, which $shell_unit requires, crashed"
    fi
    echo "::warning::droidc gate ($REF): $unit crashed during the session"
  done < <(grep -oE 'systemd \[[^]]*\]: [A-Za-z0-9@_.-]+\.service: Main process exited, code=dumped' <<<"$OUT" \
    | grep -oE '[A-Za-z0-9@_.-]+\.service' | sort -u)
  # Lomiri's wizard and settings save through AccountsService, which the
  # image's session starts itself under droidc.
  if [[ "$shell_unit" == lomiri.service ]]; then
    grep -E '^accounts( |:)' <<<"$OUT" || true
    grep -q '^accounts: /org/freedesktop/Accounts/User' <<<"$OUT" \
      || fail "AccountsService doesn't answer for the guest's user on the system bus"
    for app in lomiri-terminal-app morph-browser; do
      grep -qxF "app $app: running" <<<"$OUT" \
        || fail "$app didn't open: $(grep "^app $app: " <<<"$OUT" || echo 'no result')"
    done
  fi
  # A desktop is more than a flat colour, and fills the phone's screen.
  # NugDesk's own, in gray with a few small icons, has only about ten.
  colors=16
  [[ "$shell_unit" != nugdesk-wayland.service ]] || colors=5
  grep '^{' "$WORK/compositor.log" \
    | jq -es --argjson colors "$colors" 'any(.[]; .frame != null and .frame.width == 1080 and .frame.height == 2340 and .frame.sampled_colors > $colors)' >/dev/null \
    || { echo "== compositor.log (tail)"; tail -n 5 "$WORK/compositor.log"; fail "the session drew no desktop at the output's size"; }
  echo "Session drew: $(grep '^{' "$WORK/compositor.log" | jq -c 'select(.frame) | .frame' | tail -n 1)"
  # Where Selkie can't run the image's systemd --user, droidc's own user
  # manager starts the session's units. An image whose session is made for
  # both has to come up under it too.
  if grep -qs '^DesktopNames=LuneOS$' "$RF"/usr/share/wayland-sessions/*.desktop; then
    section "start the session again, under droidc's user manager (--systemd off)"
    # The compositor keeps showing the last frame: only commits made from
    # here on count as this session's.
    commits=$(grep '^{' "$WORK/compositor.log" | jq -s 'map(.commits // 0) | max // 0')
    OUT=$(guest "$WORK/session.sh" GATE_SETTLE="$SETTLE" GATE_SYSTEMD=off) || true
    printf '%s\n' "$OUT" >"$WORK/session-user-manager.log"
    echo "$OUT" | tail -n 80
    grep -q '^shell up: ' <<<"$OUT" || fail "the session did not start under droidc's user manager"
    grep -q '^supervise exited 0$' <<<"$OUT" || fail "supervise did not exit cleanly under droidc's user manager"
    # The compositor comes up without the services behind it: a unit the
    # manager could not start is a session that does not work.
    if grep -E '^user manager: .*(dependency failed: |\}: (Failed|Dependency)$)' <<<"$OUT"; then
      fail "droidc's user manager could not start all of the session's units"
    fi
    grep '^{' "$WORK/compositor.log" \
      | jq -es --argjson commits "$commits" 'any(.[]; (.commits // 0) > $commits and .frame != null and .frame.width == 1080 and .frame.height == 2340 and .frame.sampled_colors > 16)' >/dev/null \
      || fail "the session drew no desktop under droidc's user manager"
    echo "Session drew: $(grep '^{' "$WORK/compositor.log" | jq -c 'select(.frame) | .frame' | tail -n 1)"
  fi
  ;;
esac

echo "droidc gate passed: $REF"
