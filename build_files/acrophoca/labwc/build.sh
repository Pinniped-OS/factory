#!/usr/bin/env bash
# Fedora's labwc with bevel.patch, which draws the raised edges of Acrophoca's
# window frames.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
exec "${here}/../../rebuild-fedora-rpm.sh" labwc \
    --patch "${here}/bevel.patch" --adds update_bevel \
    --without "Acrophoca keeps Fedora's labwc, with flat window frames"
