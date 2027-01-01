#!/usr/bin/env bash
# Fedora's labwc with bevel.patch, which draws the raised edges of Acrophoca's
# window frames.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
exec "${here}/../../patch-fedora-rpm.sh" labwc "${here}/bevel.patch" ssd-border.c update_bevel \
    "Acrophoca keeps Fedora's labwc, with flat window frames"
