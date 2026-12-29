#!/usr/bin/env bash
# The spike's three runs. Passes when the shell draws its first-run screen
# and its watch face with the mce stand-in, and draws nothing without it.
set -uo pipefail
out="${OUT:-/out}"
here="$(dirname "$0")"
fail=0

run() { # <name> <expected: drawn|blank> <env...>
    local name="$1" want="$2"; shift 2
    env OUT="${out}/${name}" NAME="${name}" "$@" "${here}/run-nested.sh" > "${out}/${name}.log" 2>&1
    local state got
    state="$(cat "${out}/${name}/state" 2>/dev/null || echo missing)"
    got="$(python3 - "${out}/${name}/${name}.png" <<'PY' 2>/dev/null || echo unreadable
import sys
from PIL import Image
colors = Image.open(sys.argv[1]).convert("RGB").getcolors(1 << 24)
print("drawn" if len(colors) > 16 else "blank")
PY
)"
    local rss; rss="$(tr -d ' ' < "${out}/${name}/rss-kb" 2>/dev/null)"
    echo "${name}: launcher ${state}, screen ${got} (expected ${want}), ${rss:-?} kB resident"
    [[ "${state}" == alive && "${got}" == "${want}" ]] || fail=1
}

mkdir -p "${out}"
run first-run drawn SKIP_FIRST_RUN=0
run watchface drawn SKIP_FIRST_RUN=1
run no-mce    blank SKIP_FIRST_RUN=1 MCE_STAND_IN=0 SECONDS_TO_RUN=15
echo "shell: $(cat "${here}/shell-files") files, $(( $(cat "${here}/shell-bytes") / 1048576 )) MB unpacked"
exit "${fail}"
