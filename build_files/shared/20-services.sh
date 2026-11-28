#!/usr/bin/env bash
set -euo pipefail

# Stage bootc updates in the background; they apply on the next reboot.
systemctl enable bootc-fetch-apply-updates.timer || true
