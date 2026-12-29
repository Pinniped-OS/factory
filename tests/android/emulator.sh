#!/usr/bin/env bash
# Installs an image in Selkie's phone app on a running Android emulator, the
# way a person would: New container, More images, the address, Create. Then
# opens the image's desktop, and keeps what the phone showed at each step
# (tests/wear/emulator.sh is the same for the watch app).
#
# usage: emulator.sh <selkie.apk> <image-ref> <out-dir>
# Needs adb with one emulator attached (one that allows adb root, for the
# session's logs), and python3 with Pillow.
set -u
APK=${1:?selkie apk}; REF=${2:?image ref}; OUT=${3:?out dir}
PKG=io.github.keplersj.selkie
# How long the pull, signature check and unpack may take, and the session's start.
INSTALL_SECS=${INSTALL_SECS:-2700}
SESSION_SECS=${SESSION_SECS:-420}
mkdir -p "$OUT"
rc=0

dump() {
  adb shell uiautomator dump /data/local/tmp/ui.xml >/dev/null 2>&1
  adb shell cat /data/local/tmp/ui.xml 2>/dev/null >"$OUT/ui.xml"
}

# The nodes of the last dump whose text matches the regex $1 (all without
# one): the middle of each and its text.
nodes() {
  python3 - "$OUT/ui.xml" "${1:-.}" <<'PY'
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1])
except ET.ParseError:
    sys.exit()
for node in root.iter("node"):
    text = node.get("text") or node.get("content-desc") or ""
    if text and re.search(sys.argv[2], text):
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
        print((x1 + x2) // 2, (y1 + y2) // 2, text.replace("\n", " "))
PY
}
screen_text() { dump; nodes | cut -d' ' -f3-; }

# Waits up to $2 seconds for text matching the regex $1, printing each new
# screen into the log.
wait_for_text() {
  local re=$1 end=$((SECONDS + $2)) last="" now
  while ((SECONDS < end)); do
    now=$(screen_text)
    [[ "$now" == "$last" ]] || { last=$now; echo "  screen: $(tr '\n' '|' <<<"$now" | cut -c1-600)"; }
    [[ -n "$(nodes "$re")" ]] && return 0
    sleep 3
  done
  return 1
}

# Taps the first node whose text matches the regex $1, scrolling to find it.
tap_text() {
  local xy try
  for ((try = 0; try < 25; try++)); do
    dump
    xy=$(nodes "$1" | head -1 | cut -d' ' -f1,2)
    if [[ -n "$xy" ]]; then
      # shellcheck disable=SC2086 # two words: x and y
      adb shell input tap $xy
      return 0
    fi
    adb shell input swipe 540 1500 540 800 400
    sleep 1
  done
  echo "  nothing matching \"$1\" on the screen: $(screen_text | tr '\n' '|')"
  return 1
}

shot() { adb exec-out screencap -p >"$OUT/$1.png" || true; }

# Prints a small copy of a screenshot into the log, for a reader who can't
# download the artifact: base64 of a JPEG.
print_shot() {
  echo "::group::$1.jpg (base64)"
  python3 - "$OUT/$1.png" <<'PY'
import base64, io, sys, textwrap
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
im.thumbnail((540, 1170))
out = io.BytesIO()
im.save(out, "JPEG", quality=70)
print(textwrap.fill(base64.b64encode(out.getvalue()).decode(), 1000))
PY
  echo "::endgroup::"
}

# How many colours a screenshot has below the status bar: a session that drew has many.
colours() {
  python3 - "$OUT/$1.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
im = im.crop((0, im.height // 12, im.width, im.height * 11 // 12))
print(len(im.getcolors(maxcolors=1 << 24) or []))
PY
}

fail() { echo "FAIL: $*"; rc=1; }

finish() {
  local f
  for f in home installed desktop desktop-later tapped; do [[ ! -s "$OUT/$f.png" ]] || print_shot "$f"; done
  for f in desktop user-services; do
    adb shell cat "/data/data/$PKG/cache/$f.log" >"$OUT/$f.log" 2>&1
  done
  adb shell cat "/data/data/$PKG/files/gpu/proot-fail.log" >"$OUT/proot-fail.log" 2>&1
  # Whatever else the guest's services wrote.
  adb shell "find /data/data/$PKG/files /data/data/$PKG/cache -name '*.log' -size +0 -mmin -60 2>/dev/null" | tr -d '\r' >"$OUT/logs.txt"
  # The guest's journal (its user units), read with this machine's journalctl.
  local j n=0
  for j in $(adb shell "find /data/data/$PKG/files/guest/run -name '*.journal*' 2>/dev/null" | tr -d '\r'); do
    n=$((n + 1)); adb pull "$j" "$OUT/guest-$n.journal" >/dev/null 2>&1
    journalctl --no-pager -o short-precise --file "$OUT/guest-$n.journal" >>"$OUT/journal.log" 2>&1
  done
  adb shell ps -A -o PID,ARGS >"$OUT/processes.txt" 2>&1
  kill "$LOGCAT" 2>/dev/null
  if grep -q "AndroidRuntime: Process: $PKG" "$OUT/logcat.txt"; then
    fail "Selkie crashed:"
    grep -A20 "AndroidRuntime: Process: $PKG" "$OUT/logcat.txt" | head -60
  fi
  grep -E '^(warn|note): ' "$OUT/user-services.log"
  if [[ "$rc" != 0 || -n "${LOG_LINES:-}" ]]; then
    for f in desktop user-services journal proot-fail; do
      echo "::group::$f.log (its end)"; tail -${LOG_LINES:-400} "$OUT/$f.log" | cut -c1-400; echo "::endgroup::"
    done
    echo "::group::logs in the app"; cat "$OUT/logs.txt"; echo "::endgroup::"
    echo "::group::Selkie's lines in logcat"
    grep -iE 'selkie|droidc' "$OUT/logcat.txt" | grep -vE 'PackageManager|installd|dex2oat' | tail -100 | cut -c1-400
    echo "::endgroup::"
  fi
  exit "$rc"
}

# For the session's logs, which are the app's own. The app isn't run as root.
adb root >/dev/null 2>&1
for _ in $(seq 30); do [[ "$(adb shell id -u 2>/dev/null | tr -d '\r')" == 0 ]] && break; sleep 2; done

# Android stops a guest's processes ("phantom processes") unless told not to;
# Selkie asks a person to change the same setting.
adb shell settings put global settings_enable_monitor_phantom_procs false
adb shell device_config put activity_manager max_phantom_processes 2147483647 || true
# Another app's "isn't responding" dialog would cover Selkie.
adb shell settings put global hide_error_dialogs 1
adb shell settings put system accelerometer_rotation 0
adb shell settings put system screen_off_timeout 1800000
adb shell svc power stayon true
adb shell wm size 1080x2340
adb shell wm density 420
# Android's own "Viewing full screen" hint covers the session, and any error
# under it, until a person taps it away.
adb shell settings put secure immersive_mode_confirmations confirmed

adb install -r -t -g "$APK" || { echo "FAIL: Selkie didn't install"; exit 1; }
adb logcat -c
adb logcat -v threadtime >"$OUT/logcat.txt" &
LOGCAT=$!
echo "== $(adb shell getprop ro.product.cpu.abilist | tr -d '\r'), $(adb shell wm size | tr '\r\n' '  ')"

echo "== Open Selkie"
adb shell am start -W -n "$PKG/.MainActivity" >"$OUT/start.txt"
wait_for_text '^New container$|^Continue anyway$' 90 || { shot home; fail "Selkie didn't open"; finish; }
shot home
if [[ -n "$(nodes '^Continue anyway$')" ]]; then
  tap_text '^Continue anyway$'
  wait_for_text '^New container$' 30 || { shot home; fail "Selkie didn't get to its first screen"; finish; }
fi

echo "== Ask for $REF by its address"
[[ -n "$(nodes '^Name$')" ]] || tap_text '^New container$'
wait_for_text '^Name$' 30 && tap_text '^More images$' && tap_text '^Container image address$' \
  || { shot address; fail "couldn't reach the address field"; finish; }
sleep 2
adb shell input text "$REF"
sleep 1
# Escape closes the keyboard and leaves the screen as it is.
adb shell dumpsys input_method | grep -q 'mInputShown=true' && adb shell input keyevent KEYCODE_BACK
sleep 2
shot address
screen_text >/dev/null
[[ -n "$(nodes "^$REF$")" ]] || { fail "the address isn't in the field: $(screen_text | tr '\n' '|')"; finish; }
tap_text '^Create' || { shot address; fail "no Create button"; finish; }

echo "== Install (pull, signature, unpack)"
start=$SECONDS
READY=' is ready$'
DESKTOP='^Open desktop$|^Desktop$'
BAD="^Try again$|^Use (it )?without checking|^Choose another image$"
wait_for_text "$READY|$BAD|^Download anyway$" "$INSTALL_SECS" || { shot install; fail "the image didn't install in ${INSTALL_SECS}s"; finish; }
if [[ -n "$(nodes '^Download anyway$')" ]]; then
  tap_text '^Download anyway$'
  wait_for_text "$READY|$BAD" "$INSTALL_SECS" || { shot install; fail "the image didn't install"; finish; }
fi
shot installed
[[ -z "$(nodes "$BAD")" ]] || { fail "the image didn't install: $(screen_text | tr '\n' '|')"; finish; }
echo "installed in $((SECONDS - start))s"
# "Done" is also what each finished step is called while it installs.
tap_text '^Done$'
wait_for_text "$DESKTOP" 60 || { shot installed; fail "no way to open the desktop"; finish; }

# Files to try in the guest in place of the image's: PATCHES is a directory
# laid out like the guest's /.
if [[ -n "${PATCHES:-}" ]]; then
  while IFS= read -r f; do
    adb push "$PATCHES/$f" /data/local/tmp/patch >/dev/null
    # Written into the installed file, which keeps its owner, mode and label.
    for t in $(adb shell "find /data/data/$PKG/files -type f -path '*/$f' 2>/dev/null" </dev/null | tr -d '\r'); do
      echo "patched $t"; adb shell "cat /data/local/tmp/patch > '$t'" </dev/null
    done
  done < <(cd "$PATCHES" && find . -type f | sed 's|^\./||')
fi

echo "== Open the desktop"
tap_text "$DESKTOP" || { shot desktop; fail "no way to open the desktop"; finish; }
STOPPED='^The session (stopped|ended|exited)'
end=$((SECONDS + SESSION_SECS))
n=0
while ((SECONDS < end)); do
  sleep 15
  screen=$(screen_text)
  if [[ -n "$(nodes "$STOPPED")" ]]; then
    shot desktop; fail "the session didn't stay up: $(tr '\n' '|' <<<"$screen")"; finish
  fi
  shot desktop
  n=$(colours desktop)
  echo "  $((SESSION_SECS - end + SECONDS))s: $n colours; screen: $(tr '\n' '|' <<<"$screen" | cut -c1-200)"
  [[ -z "$(nodes 'Starting the session')" ]] && ((n > 200)) && break
done
((n > 200)) || fail "the desktop is blank or nearly so ($n colours)"

echo "== Still up a minute later"
sleep 60
shot desktop-later
screen_text >/dev/null
[[ -z "$(nodes "$STOPPED")" ]] || fail "the session stopped: $(screen_text | tr '\n' '|')"
n=$(colours desktop-later); echo "$n colours"
((n > 200)) || fail "the desktop went blank ($n colours)"
adb shell dumpsys meminfo "$PKG" | grep -E 'TOTAL PSS|TOTAL:' | head -2 | tee "$OUT/memory.txt"

# TAP: a place on the screen that does something in this image's shell.
if [[ -n "${TAP:-}" && "$rc" == 0 ]]; then
  echo "== Tap at $TAP"
  # shellcheck disable=SC2086 # two numbers
  adb shell input tap $TAP
  sleep 8
  shot tapped
  python3 - "$OUT/desktop-later.png" "$OUT/tapped.png" <<'PY' || fail "nothing happened on a tap"
import sys
from PIL import Image, ImageChops
# Below the status bar, whose clock changes by itself.
a, b = (Image.open(f).convert("RGB").crop((0, 200, 1080, 2340)) for f in sys.argv[1:])
changed = sum(ImageChops.difference(a, b).convert("L").point(lambda v: v > 16 and 1).histogram()[1:])
print(f"{changed * 100 // (a.width * a.height)}% of the screen changed")
sys.exit(changed * 100 < a.width * a.height * 5)
PY
fi

finish
