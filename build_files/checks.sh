#!/usr/bin/env bash
# Last step of every build: check shared requirements and image-specific ones.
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

if [[ "${IMAGE_NAME}" == harbor || "${IMAGE_NAME}" == hooded ]]; then
    systemctl is-enabled --quiet bootc-fetch-apply-updates.timer \
        || fail "bootc-fetch-apply-updates.timer is not enabled"
    python3 "${CTX:-/ctx}/build_files/check-gtk-desktop.py" "${IMAGE_NAME}"
fi

if [[ "${IMAGE_NAME}" == hooded ]]; then
    python3 "${CTX:-/ctx}/build_files/check-wallpapers.py"
    config=/etc/xdg-desktop-portal/phosh-portals.conf
    portals=/usr/share/xdg-desktop-portal/portals
    [[ -r "${config}" ]] || fail "missing ${config}"

    backends="$(awk '
        /^[[:space:]]*\[/ { preferred = ($0 ~ /^[[:space:]]*\[preferred\][[:space:]]*$/) }
        preferred && /^[[:space:]]*[^#;[:space:]=][^=]*=/ {
            sub(/^[^=]*=/, "")
            count = split($0, names, ";")
            for (i = 1; i <= count; i++) {
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", names[i])
                if (names[i] != "") print names[i]
            }
        }
    ' "${config}")" || fail "could not read portal preferences from ${config}"
    [[ -n "${backends}" ]] || fail "no preferred portal backends in ${config}"
    while IFS= read -r backend; do
        # Fedora does not package phrosh or phosh; the default falls back to gtk.
        case "${backend}" in phrosh|phosh) continue ;; esac
        [[ -f "${portals}/${backend}.portal" ]] \
            || fail "${config} names ${backend}, but ${portals}/${backend}.portal is missing"
    done <<< "${backends}"
fi

echo "Image checks passed"
