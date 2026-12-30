#!/usr/bin/env bash
# Installs an image in Selkie's watch app on a running Wear OS emulator, the
# way a person would: New container, Another image, Type, the address. Then
# opens what the image brings: its screen if it has a session for a watch,
# and its terminal. Records what the watch showed at each step (factory#399).
#
# usage: emulator.sh <selkie-watch.apk> <image-ref> <out-dir>
# Needs adb with one emulator attached, and python3 with Pillow.
set -u
APK=${1:?watch apk}; REF=${2:?image ref}; OUT=${3:?out dir}
PKG=io.github.keplersj.selkie
ACTIVITY=$PKG/$PKG.wear.WatchActivity
# How long the pull, signature check and unpack may take.
INSTALL_SECS=${INSTALL_SECS:-2400}
mkdir -p "$OUT"
rc=0

dump() {
  adb shell uiautomator dump /data/local/tmp/ui.xml >/dev/null 2>&1
  adb shell cat /data/local/tmp/ui.xml 2>/dev/null > "$OUT/ui.xml"
}

# The screen's text nodes, one per line (uiautomator sees Compose text).
screen_text() {
  dump
  tr '>' '\n' < "$OUT/ui.xml" | sed -n 's/.* text="\([^"]*\)".*/\1/p' | grep -v '^$'
}

# Waits up to $2 seconds for a line matching the regex $1, printing each new
# screen into the log. Saves the last one as $3.txt.
wait_for_text() {
  local re=$1 name=$3 end=$((SECONDS + $2)) last=""
  while ((SECONDS < end)); do
    screen_text > "$OUT/$name.txt"
    if [ "$(cat "$OUT/$name.txt")" != "$last" ]; then
      last=$(cat "$OUT/$name.txt"); echo "  screen: $(tr '\n' '|' < "$OUT/$name.txt")"
    fi
    grep -qE "$re" "$OUT/$name.txt" && return 0
    sleep 3
  done
  return 1
}

# Taps the node whose text is exactly $1, scrolling the list up to find it.
tap_text() {
  local want=$1 xy try
  for try in 1 2 3 4 5 6 7 8 9 10; do
    dump
    xy=$(WANT="$want" python3 - "$OUT/ui.xml" <<'PY'
import os, re, sys, xml.etree.ElementTree as ET
for node in ET.parse(sys.argv[1]).iter("node"):
    if node.get("text") == os.environ["WANT"]:
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
PY
)
    if [ -n "$xy" ]; then
      # shellcheck disable=SC2086 # two words: x and y
      adb shell input tap $xy
      return 0
    fi
    adb shell input swipe "$MID" $((MID + MID / 3)) "$MID" $((MID - MID / 3)) 300
    sleep 1
  done
  echo "  no \"$want\" on the screen: $(screen_text | tr '\n' '|')"
  return 1
}

shot() { adb exec-out screencap -p > "$OUT/$1.png" || true; }

# Prints a small copy of a screenshot into the log, as base64: the log can be
# read in places the run's artifacts can't. To see one, decode what is between
# its two markers.
log_shot() {
  python3 - "$OUT/$1.png" "$1" <<'PY'
import base64, io, sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
im.thumbnail((240, 240))
out = io.BytesIO()
im.save(out, "JPEG", quality=70)
print(f"screenshot {sys.argv[2]} begin")
print(base64.b64encode(out.getvalue()).decode())
print(f"screenshot {sys.argv[2]} end")
PY
}

# The memory of everything Selkie runs, the container's processes included
# (they run as the app's user), and what the watch has left.
memory() {
  local user
  user=$(adb shell ps -A -o USER,NAME | tr -d '\r' | awk -v p="$PKG" '$2 == p { print $1; exit }')
  {
    echo "$1: $(adb shell cat /proc/meminfo | tr -d '\r' | grep MemAvailable)"
    adb shell ps -A -o USER,RSS,NAME | tr -d '\r' \
      | awk -v u="$user" '$1 == u { n++; t += $2; print "  " $2 " kB " $3 } END { print "  " n " processes, " t " kB resident (shared pages counted in each)" }'
  } | tee -a "$OUT/memory.txt"
}

# How many different colours a screenshot has: a screen that drew has many.
colours() {
  python3 - "$OUT/$1.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
print(len(im.getcolors(maxcolors=1 << 24) or []))
PY
}

keep_awake() {
  adb shell dumpsys battery unplug
  adb shell svc power stayon true
  adb shell settings put system screen_off_timeout 1800000
  adb shell input keyevent KEYCODE_WAKEUP
}

fail() { echo "FAIL: $*"; rc=1; }

finish() {
  kill "$LOGCAT" 2>/dev/null
  if grep -q "AndroidRuntime: Process: $PKG" "$OUT/logcat.txt"; then
    echo "FAIL: a Selkie process crashed:"
    grep -B1 -A20 "AndroidRuntime: Process: $PKG" "$OUT/logcat.txt" | head -60
    rc=1
  fi
  if [ "$rc" != 0 ]; then
    echo "::group::Selkie's log"
    grep -iE "selkie|droidc" "$OUT/logcat.txt" | grep -vE "PackageManager|installd|dex2oat|SysUI|RecentTasks" | tail -120
    echo "::endgroup::"
  fi
  exit "$rc"
}

adb install -r -t -g "$APK" || { echo "FAIL: the watch app didn't install"; exit 1; }
adb logcat -c
adb logcat -v threadtime > "$OUT/logcat.txt" &
LOGCAT=$!

echo "== The watch: $(adb shell getprop ro.product.cpu.abilist | tr -d '\r'), $(adb shell wm size | tr -d '\r')"
adb shell df -k /data | tee "$OUT/disk-before.txt"
# The middle of the screen, for scrolling.
MID=$(($(adb shell wm size | grep -oE '[0-9]+' | head -1) / 2))

echo "== Open the watch app"
keep_awake
adb shell am start -W -n "$ACTIVITY" > "$OUT/start.txt"
wait_for_text '^New container$' 90 home || { fail "the watch app doesn't offer a new container"; shot home; finish; }
shot home

echo "== Ask for ${REF} by its address"
# "Another image" is at the end of a list: tap_text scrolls to it.
tap_text "New container" && wait_for_text '^Pinniped OS$' 30 new && tap_text "Another image" \
  && wait_for_text '^Type$' 30 address && tap_text "Type" \
  && wait_for_text '^Get it$' 30 type && tap_text "registry.example/name:tag" \
  || { fail "couldn't reach the address field"; shot address; finish; }
sleep 2
adb shell input text "$REF"
sleep 1
adb shell input keyevent KEYCODE_ENTER
sleep 3
# The keyboard's Done may not reach the field on every Wear OS: the button does.
if screen_text | grep -qx 'Get it'; then tap_text "Get it"; fi
shot asked

echo "== Install (pull, signature, unpack)"
start=$SECONDS
# When it is done the app goes back to its first screen, which now lists
# the image under "This watch".
if wait_for_text "^(This watch|Couldn't get.*)$" "$INSTALL_SECS" install && grep -qx 'This watch' "$OUT/install.txt"; then
  echo "installed in $((SECONDS - start))s"
else
  fail "the image didn't install; the watch showed: $(tr '\n' '|' < "$OUT/install.txt")"
  shot install; finish
fi
shot installed
adb shell df -k /data | tee "$OUT/disk-after.txt"

echo "== Open the image's page"
tap_text "This watch" && wait_for_text '^(Open terminal|Terminal)$' 60 detail \
  || { fail "the image's page didn't open"; shot detail; finish; }
shot detail

# An image with a session for a watch shows "Open" with the session's name
# under it and "Terminal" below; one without shows only "Open terminal".
if grep -qx 'Terminal' "$OUT/detail.txt"; then
  echo "== Open its screen: $(grep -A1 -x 'Open' "$OUT/detail.txt" | tail -1)"
  tap_text "Open" || { fail "no Open button"; finish; }
  sleep 90
  shot screen
  n=$(colours screen)
  echo "the screen has $n colours"
  [ "${n:-0}" -ge 16 ] || fail "the image's screen is blank or nearly so ($n colours)"
  log_shot screen
  memory screen
  adb shell input keyevent KEYCODE_BACK
  wait_for_text '^Terminal$' 30 back || { fail "Back didn't return from the screen"; shot back; finish; }
  echo "== Open its terminal"
  tap_text "Terminal" || { fail "no Terminal button"; finish; }
else
  echo "== No session for a watch; open its terminal"
  tap_text "Open terminal" || { fail "no Open terminal button"; finish; }
fi
# The terminal draws its own text, which uiautomator can't read: it is open
# when the page's buttons are gone, and it drew when the screenshot isn't flat.
sleep 45
shot terminal
screen_text > "$OUT/terminal.txt"
if grep -qxE 'Open terminal|Terminal|On this watch' "$OUT/terminal.txt"; then
  fail "the terminal didn't open; the watch showed: $(tr '\n' '|' < "$OUT/terminal.txt")"
fi
n=$(colours terminal)
echo "the terminal has $n colours"
[ "${n:-0}" -ge 3 ] || fail "the terminal is blank ($n colours)"
log_shot terminal
memory terminal

finish
