#!/usr/bin/env bash
# Tests system_files/shared/usr/libexec/pinniped-os/flathub-setup against a
# fake flatpak: it must end, and say Flathub is set up only when it is, also
# when flatpak hangs on the network. Seconds to run, nothing to install.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
script="${here}/system_files/shared/usr/libexec/pinniped-os/flathub-setup"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
mkdir "${work}/bin"
touch "${work}/flathub.flatpakrepo"

# FAKE says what remote-add does: ok, hang-added (writes the remote, then
# waits for the server), hang (writes nothing), fail, or second (fails once).
cat > "${work}/bin/flatpak" <<'FAKE'
#!/usr/bin/env bash
state="${FAKE_STATE:?}"
case "$1" in
    remotes) echo fedora; [[ ! -e "${state}/added" ]] || echo flathub ;;
    remote-add)
        echo try >> "${state}/tries"
        case "${FAKE}" in
            ok) touch "${state}/added" ;;
            hang-added) touch "${state}/added"; exec sleep 60 ;;
            hang) exec sleep 60 ;;
            fail) exit 1 ;;
            second) [[ "$(wc -l < "${state}/tries")" == 2 ]] || exit 1; touch "${state}/added" ;;
        esac ;;
esac
FAKE
chmod +x "${work}/bin/flatpak"

failures=0
# run NAME EXPECT(pass|fail) TRIES FAKE
run() {
    local state="${work}/${4}" status=0 tries ok=true
    mkdir "${state}"
    PATH="${work}/bin:${PATH}" FAKE="$4" FAKE_STATE="${state}" FLATHUB_TIMEOUT=1 \
        FLATHUB_REPO="${work}/flathub.flatpakrepo" FLATHUB_DONE="${state}/lib/done" \
        timeout 30 bash "${script}" > "${state}/out" 2>&1 || status=$?
    tries="$(wc -l < "${state}/tries")"
    if [[ "$2" == pass ]]; then
        [[ "${status}" == 0 && -e "${state}/lib/done" ]] || ok=false
    else
        [[ "${status}" == 1 && ! -e "${state}/lib/done" ]] || ok=false
    fi
    [[ "${tries}" == "$3" ]] || ok=false
    if ${ok}; then
        echo "ok: $1"
    else
        echo "FAIL: $1: exit ${status}, ${tries} tries"
        sed 's/^/    /' "${state}/out"
        failures=$((failures + 1))
    fi
}
run "a remote that was added is done" pass 1 ok
run "a remote that was added before flatpak hung is done" pass 1 hang-added
run "a flatpak that hangs without adding it ends and fails" fail 3 hang
run "a flatpak that fails is tried three times" fail 3 fail
run "a second try that works is done" pass 2 second

((failures == 0)) || { echo "${failures} check(s) failed"; exit 1; }
echo "All flathub-setup checks passed"
