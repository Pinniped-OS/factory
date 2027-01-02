#!/usr/bin/env bash
# Fedora's wlmaker with two patches:
# - frames.patch: GTK 3 windows get its frames and the miniaturize button works
# - touch.patch: a touch screen works, which wlmaker knows nothing of. A tap is
#   a click, holding still a right click, and two fingers scroll.
# The documentation of the libbase it bundles
# stops the build at any warning, and Fedora 45's Doxygen has one.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# No file is in both, so they fit as one patch.
both=$(mktemp)
cat "${here}/frames.patch" "${here}/touch.patch" > "${both}"
"${here}/../../rebuild-fedora-rpm.sh" wlmaker \
    --patch "${both}" --adds wlmim_cursor_touching \
    --without "Enaliarctos keeps Fedora's wlmaker, where GTK windows draw their own frames, and miniaturize and touch screens do nothing" \
    --prep "sed -i 's/^WARN_AS_ERROR .*/WARN_AS_ERROR = NO/' submodules/libbase/Doxyfile.in"
