#!/usr/bin/env bash
# Ribbon's software center is Bazaar, as on Harbor and Hooded. See
# build_files/gtk-bazaar.sh. It runs after the mobile shell is in place
# (20-mobile-shell.sh), so the dash favorites it rewrites are read from the
# schemas the mobile shell ships.
set -euo pipefail

bash "${CTX}/build_files/gtk-bazaar.sh"
