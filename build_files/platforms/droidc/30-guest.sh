#!/usr/bin/env bash
# Guest pieces for droidc. droidc drops /boot, kernel modules and firmware
# when it unpacks the image, and Selkie binds its own droidc binary at
# /usr/bin/droidc, so the image must not ship one there (40-checks.sh).
set -euo pipefail

chmod 0755 /usr/libexec/pinniped-os/droidc-browser /usr/libexec/pinniped-os/droidc-skel \
    /usr/libexec/pinniped-os/droidc-nested-session /usr/libexec/pinniped-os/droidc-nested-start
