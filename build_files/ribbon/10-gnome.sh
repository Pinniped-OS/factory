#!/usr/bin/env bash
# Ribbon: GNOME Mobile, step one. Install GNOME exactly as Harbor does, by
# running Harbor's script, so Ribbon follows Harbor's package set, GDM setup
# and anything later added there. The next script swaps in the mobile shell.
set -euo pipefail

bash "${CTX:?CTX is set by build.sh}/build_files/harbor/10-gnome.sh"
