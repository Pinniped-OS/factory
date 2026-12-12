#!/usr/bin/env bash
# The login screen takes tty1. A console started there too holds the display:
# on Hooded, phoc failed with "Device or resource busy". Fedora enables
# kmsconvt@tty1 by preset, so the display manager's unit must conflict with and
# start after it, and any other console enabled on that VT. Fedora's gdm, sddm
# and plasmalogin units do; Hooded adds a drop-in to phrog.service. checks.sh
# runs this for every image with a display manager.
set -euo pipefail

fail() { echo "check failed: $*" >&2; exit 1; }

link=/etc/systemd/system/display-manager.service
[[ -L "${link}" && -e "${link}" ]] || fail "no display-manager.service"
dm="$(basename "$(readlink -f "${link}")")"
dm_unit="$(systemctl cat "${dm}")" || fail "systemctl cat ${dm} failed"
consoles="$(find /etc/systemd/system /usr/lib/systemd/system \
    -path '*.wants/*@tty1.service' -printf '%f\n')"
for unit in kmsconvt@tty1.service ${consoles}; do
    for key in Conflicts After; do
        grep -qE "^${key}=(.*[[:space:]])?${unit}([[:space:]]|$)" <<< "${dm_unit}" \
            || fail "${dm} lacks ${key}=${unit}, which would share tty1 with it"
    done
done
