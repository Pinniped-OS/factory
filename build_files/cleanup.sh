#!/usr/bin/env bash
# Leave nothing in /var or /tmp that belongs to the build, so bootc's lint
# stays clean. /var/cache/libdnf5 is a build cache mount and is skipped.
set -euo pipefail

rm -rf /var/log/dnf5.log* /var/lib/dnf
find /var/cache -mindepth 1 -maxdepth 1 ! -name libdnf5 -exec rm -rf {} +
find /tmp -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
