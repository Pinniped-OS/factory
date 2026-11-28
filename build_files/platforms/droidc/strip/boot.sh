#!/usr/bin/env bash
# -droidc tags only, in the Containerfile's droidc-strip stage, after
# `bootc container lint` has passed on the full image.
#
# droidc drops /boot, /usr/lib/modules and /usr/lib/firmware when it
# unpacks an image, so on a phone they are download size and nothing else.
# Removing them here, and flattening in the next stage, keeps them out of
# the layers Selkie downloads. The tag is no longer bootable on hardware.
set -euo pipefail

echo "Before:"
du -sh /boot /usr/lib/modules /usr/lib/firmware 2>/dev/null || true

# Every package that owns a file under the kernel module or firmware trees.
mapfile -t pkgs < <(
    rpm -qa --qf '[%{=NAME} %{FILENAMES}\n]' |
        awk '$2 ~ "^/usr/lib/(modules|firmware)/" { print $1 }' |
        sort -u
)
mapfile -t -O "${#pkgs[@]}" pkgs < <(rpm -q --qf '%{NAME}\n' kernel kernel-core 2>/dev/null | grep -v 'not installed' || true)
mapfile -t pkgs < <(printf '%s\n' "${pkgs[@]}" | sort -u)

if ((${#pkgs[@]})); then
    echo "Removing: ${pkgs[*]}"
    # --noscripts: kernel-install hooks would try to write a boot entry.
    rpm -e --nodeps --noscripts --notriggers "${pkgs[@]}"
fi

# What no package owns, such as the initramfs bootc generated.
rm -rf /usr/lib/modules /usr/lib/firmware
find /boot -mindepth 1 -delete

fail() {
    echo "::error::$*" >&2
    exit 1
}
[[ ! -e /usr/lib/modules ]] || fail "/usr/lib/modules is still there"
[[ ! -e /usr/lib/firmware ]] || fail "/usr/lib/firmware is still there"
[[ -z "$(ls -A /boot)" ]] || fail "/boot is not empty"
left="$(rpm -qa --qf '[%{=NAME} %{FILENAMES}\n]' | awk '$2 ~ "^/usr/lib/(modules|firmware)/" { print $1 }' | sort -u)"
[[ -z "${left}" ]] || fail "packages still own kernel or firmware files: ${left//$'\n'/ }"
rpm -q kernel-core >/dev/null 2>&1 && fail "kernel-core is still installed"

echo "Kernel and firmware stripped for droidc"
