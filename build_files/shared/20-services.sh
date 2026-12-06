#!/usr/bin/env bash
set -euo pipefail

# Stage bootc updates in the background; they apply on the next reboot.
systemctl enable bootc-fetch-apply-updates.timer || true
# Notice a bootc rollback at boot and pause automatic updates (#235).
systemctl enable pinniped-update-guard.service
