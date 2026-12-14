#!/usr/bin/env bash
set -euo pipefail

# Stage bootc updates in the background; they apply on the next reboot.
systemctl enable bootc-fetch-apply-updates.timer || true
# Notice a bootc rollback at boot and pause automatic updates (#235).
systemctl enable pinniped-update-guard.service
# Say when an update is staged: a login message from root, and a
# notification with a Restart button in graphical sessions (#234).
systemctl enable pinniped-update-staged.path
systemctl --global enable pinniped-update-notify.path pinniped-update-notify.service
