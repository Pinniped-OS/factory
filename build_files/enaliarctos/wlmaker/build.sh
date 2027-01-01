#!/usr/bin/env bash
# Fedora's wlmaker with frames.patch, so that GTK 3 windows get its frames and
# the miniaturize button works. The documentation of the libbase it bundles
# stops the build at any warning, and Fedora 45's Doxygen has one.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
exec "${here}/../../patch-fedora-rpm.sh" wlmaker "${here}/frames.patch" xdg_decoration.c wlr_server_decoration_manager_create \
    "Enaliarctos keeps Fedora's wlmaker, where GTK windows draw their own frames and miniaturize does nothing" \
    "sed -i 's/^WARN_AS_ERROR .*/WARN_AS_ERROR = NO/' submodules/libbase/Doxyfile.in"
