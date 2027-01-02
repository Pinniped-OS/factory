#!/usr/bin/env bash
# Leave nothing in /var or /tmp that belongs to the build, so bootc's lint
# stays clean. /var/cache/libdnf5 is a build cache mount and is skipped.
set -euo pipefail

# The build's dnf history records when each transaction ran, so it differs on
# every build, and the image doesn't need it: why each package is installed is
# in the .toml files beside it. Put an empty history in its place, as a single
# file. With none at all `dnf history` fails on a booted system, where /usr is
# read-only and dnf can't create one. First, since dnf writes logs.
history=/usr/lib/sysimage/libdnf5/transaction_history.sqlite
rm -f "${history}" "${history}-shm" "${history}-wal"
dnf -C -q history list
# Leaving WAL mode folds the -wal file, different every time, into the
# database. mode=rw fails here if dnf didn't create it.
python3 - "${history}" <<'EOF'
import sqlite3
import sys

db = sqlite3.connect(f"file:{sys.argv[1]}?mode=rw", uri=True, isolation_level=None)
mode = db.execute("PRAGMA journal_mode=DELETE").fetchone()[0]
if mode != "delete":
    sys.exit(f"{sys.argv[1]} stayed in {mode} mode")
db.execute("VACUUM")
db.close()
EOF

# What package scripts made for this one machine, the build's. Every install of
# the image would have the same, and every update would change it. An empty
# machine-id is how an image leaves it to the first boot, or to droidc.
: > /etc/machine-id
rm -f /var/lib/systemd/random-seed /var/lib/dbus/machine-id
# Made at boot instead, by pinniped-brlapi-key.service.
if rpm -q brlapi > /dev/null; then
    rm -f /etc/brlapi.key
    systemctl enable pinniped-brlapi-key.service
fi

# Caches that programs run by the build left in root's home.
rm -rf /var/roothome/.cache

rm -rf /var/log/dnf5.log* /var/lib/dnf
find /var/cache -mindepth 1 -maxdepth 1 ! -name libdnf5 -exec rm -rf {} +
find /tmp -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true

# bootc owns /boot: it writes the kernel, initramfs and boot entries there at
# install and upgrade, from /usr/lib/modules. Anything a kernel package's
# kernel-install plugins left there (a BLS entry with the build host's command
# line, DTBs, System.map, the .hmac) only bloats the image, and bootc's
# composefs code fails on such an entry. The base image ships /boot empty.
find /boot -mindepth 1 -delete
