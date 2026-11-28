#!/usr/bin/env bash
# Monk: terminal only. No display server, boots to a console login.
set -euo pipefail

systemctl set-default multi-user.target
