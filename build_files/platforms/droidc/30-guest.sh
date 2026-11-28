#!/usr/bin/env bash
# Guest pieces for droidc. droidc drops /boot, kernel modules and firmware
# when it unpacks the image, and Selkie binds its own droidc binary at
# /usr/bin/droidc, so the image must not ship one there.
set -euo pipefail

if [[ -e /usr/bin/droidc ]]; then
    echo "/usr/bin/droidc must stay free for Selkie's bind" >&2
    exit 1
fi

chmod 0755 /usr/bin/claude-tester /usr/libexec/pinniped-os/droidc-browser
