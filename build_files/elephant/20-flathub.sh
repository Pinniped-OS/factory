#!/usr/bin/env bash
# Flathub as a system remote, the same way Harbor ships it.
set -euo pipefail

bash "${CTX}/build_files/harbor/20-flathub.sh"
