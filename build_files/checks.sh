#!/usr/bin/env bash
# Last step of every build: fail if the image is missing something every
# Pinniped OS image must have, or ships something none may.
set -euo pipefail

fail() { echo "check failed: $*" >&2; exit 1; }

[[ -x /usr/share/homebrew/.linuxbrew/Homebrew/bin/brew ]] || fail "no Homebrew seed"
[[ -L /usr/share/homebrew/.linuxbrew/bin/brew ]] || fail "no brew link in the Homebrew seed"
[[ -x /usr/libexec/pinniped-os/brew-setup ]] || fail "no brew-setup"
systemctl is-enabled --quiet pinniped-brew-setup.service || fail "pinniped-brew-setup.service is not enabled"
command -v flatpak >/dev/null || fail "flatpak is missing from the shared base"
[[ -r /usr/share/flatpak/remotes.d/flathub.flatpakrepo ]] || fail "no Flathub remote file"
[[ -x /usr/libexec/pinniped-os/flathub-setup ]] || fail "no flathub-setup"
systemctl is-enabled --quiet pinniped-flathub-setup.service || fail "pinniped-flathub-setup.service is not enabled"

for tool in fd file gcc gh git jq make node npm python3 rg ssh unzip zstd; do
    command -v "${tool}" >/dev/null || fail "${tool} is missing from the shared base"
done

for path in /usr/bin/claude /usr/bin/claude-tester /usr/lib/node_modules/@anthropic-ai; do
    [[ ! -e "${path}" ]] || fail "${path} must not ship in the image"
done

# A few of the languages Android users run, as a sample of glibc-all-langpacks.
for loc in de_DE.utf8 es_ES.utf8 ja_JP.utf8 pt_BR.utf8 zh_CN.utf8; do
    locale -a | grep -qx "${loc}" || fail "locale ${loc} is missing"
done

echo "Image checks passed"
