#!/usr/bin/env bash
# Runs backup/pinephone-backup's own finish() with the phone's tools stubbed,
# and checks the light and STATUS it leaves: green only for a checked copy,
# red otherwise, also when the service is stopped mid-copy by a power-off
# (which it once reported as green). factory#251.
#
#   test-backup-finish.sh [BACKUP-SCRIPT]
#
# The single-quoted bodies are expanded by the harness script, not here.
# shellcheck disable=SC2016
set -euo pipefail

script="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/backup/pinephone-backup}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

finish_source="$(sed -n '/^finish() {$/,/^}$/p' "${script}")"
[[ -n "${finish_source}" ]] || { echo "no finish() in ${script}" >&2; exit 1; }

# harness BODY: a script that traps finish() as the real one does, then BODY.
harness() {
    cat <<STUBS
set -euo pipefail
out='${work}/out'
testing=0
light() { echo "\$1" > '${work}/light'; }
say() { :; }
dmesg() { :; }
journalctl() { :; }
sync() { :; }
${finish_source}
trap finish EXIT
$1
STUBS
}

failures=0
check() { # name want-light want-status-prefix
    local light status
    light="$(cat "${work}/light" 2>/dev/null || echo none)"
    status="$(cat "${work}/out/STATUS" 2>/dev/null || echo none)"
    if [[ "${light}" == "$2" && "${status}" == "$3"* ]]; then
        echo "ok   $1: ${light}, ${status}"
    else
        echo "FAIL $1: light ${light}, STATUS ${status}; wanted $2, $3" >&2
        failures=$((failures + 1))
    fi
}
reset() { rm -rf "${work}/out" "${work}/light" "${work}/ready"; mkdir -p "${work}/out"; }

reset
harness 'echo "OK now" > "${out}/STATUS"' | bash || true
check "a checked copy" green OK

reset
harness 'echo "FAILED: the copy does not match" > "${out}/STATUS"; exit 1' | bash || true
check "a failed check keeps its reason" red "FAILED: the copy does not match"

reset
harness 'false' | bash || true
check "a command that fails" red FAILED

# A power-off: systemd sends SIGTERM to the script and its pipeline together.
reset
harness "touch '${work}/ready'; sleep 60 | cat" > "${work}/interrupted.sh"
setsid bash "${work}/interrupted.sh" &
leader=$!
for ((i = 0; i < 100; i++)); do [[ -e "${work}/ready" ]] && break; command sleep 0.1; done
command sleep 0.5
kill -TERM -- "-${leader}"
wait "${leader}" || true
check "stopped mid-copy" red FAILED

((failures == 0)) || exit 1
