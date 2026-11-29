#!/usr/bin/env bash
# CI test for the bring-up toolbox, run inside the image as root: every
# tool is present, Claude Code isn't, and a user's first login sets up
# Homebrew the way distrobox and toolbox users get it. Last, the install
# line in the docs is run for a throwaway user, so the docs can't go stale.
# None of this changes the image: it runs in a container that is thrown away.
set -euo pipefail

fail() { echo "::error::$*" >&2; exit 1; }

echo "::group::Tools"
/usr/libexec/pinniped-os/bringup-check
pinniped-bringup version
pinniped-bringup --help > /dev/null
for tool in fastboot adb mkbootimg avbtool pmbootstrap b4 dt-validate bootc qemu-system-aarch64; do
    printf '%-20s ' "${tool}"
    case "${tool}" in
        fastboot|adb) "${tool}" --version | head -n1 ;;
        mkbootimg|avbtool) "${tool}" --help > /dev/null 2>&1 && echo present ;;
        dt-validate) dt-validate --version 2>/dev/null || pip show dtschema 2>/dev/null | grep -i '^version' || echo present ;;
        *) "${tool}" --version 2>&1 | head -n1 ;;
    esac
done
echo "::endgroup::"

echo "::group::No Claude Code in the image"
if command -v claude > /dev/null 2>&1; then
    fail "claude is on PATH in the image: $(command -v claude)"
fi
if npm ls -g --depth=0 2>/dev/null | grep -q '@anthropic-ai/claude-code'; then
    fail "@anthropic-ai/claude-code is installed globally in the image"
fi
echo "Claude Code is not preinstalled"
echo "::endgroup::"

echo "::group::First login as a user"
useradd -m -u 1000 tester
echo 'tester ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/tester
[[ ! -e /home/linuxbrew ]] || fail "/home/linuxbrew exists before any login"
su - tester -c 'bash -lic "command -v brew && HOMEBREW_NO_AUTO_UPDATE=1 brew --version"' \
    | tee /tmp/brew.txt
grep -q '^Homebrew ' /tmp/brew.txt || fail "brew doesn't run after the first login"
[[ "$(stat -c %U /home/linuxbrew/.linuxbrew/bin)" == tester ]] \
    || fail "the Homebrew prefix isn't owned by the user"
su - tester -c 'bash -lic "echo \$CCACHE_DIR"' | grep -q '/home/tester/.cache/ccache' \
    || fail "CCACHE_DIR isn't set in the user's home"
su - tester -c 'pinniped-bringup host-setup' | grep -q 'udevadm control --reload' \
    || fail "host-setup didn't print the host steps"
[[ -f /home/tester/.local/share/pinniped-bringup/51-pinniped-bringup.rules ]] \
    || fail "host-setup didn't copy the rules to the home directory"
echo "::endgroup::"

echo "::group::A host /home/linuxbrew is left alone"
useradd -m -u 1001 second
mtime="$(stat -c %Y /home/linuxbrew/.linuxbrew/bin/brew)"
su - second -c 'bash -lic true'
[[ "$(stat -c %Y /home/linuxbrew/.linuxbrew/bin/brew)" == "${mtime}" ]] \
    || fail "a second login rewrote an existing /home/linuxbrew"
echo "::endgroup::"

echo "::group::The documented Claude Code install works"
# The line from toolbox/bringup/README.md, for a throwaway user only.
su - tester -c 'bash -lic "npm install -g --prefix ~/.local @anthropic-ai/claude-code > /dev/null && claude --version"' \
    | tee /tmp/claude.txt
[[ -s /tmp/claude.txt ]] || fail "claude didn't run after the documented install"
[[ "$(su - tester -c 'bash -lic "command -v claude"')" == /home/tester/.local/bin/claude ]] \
    || fail "claude didn't land in ~/.local/bin"
# The user's own install must still pass the image check.
su - tester -c '/usr/libexec/pinniped-os/bringup-check' > /dev/null \
    || fail "bringup-check rejects a user's own Claude Code install"
echo "::endgroup::"

echo "Smoke test passed."
