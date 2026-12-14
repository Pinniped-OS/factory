#!/usr/bin/env bash
# Boot Monk in QEMU with a virtual display and no keyboard, and check what
# buffyboard (the on-screen console keyboard) does there (#304).
#
#   tests/buffyboard-qemu/run.sh [IMAGE]
#
# IMAGE is a Monk image (default ghcr.io/pinniped-os/monk:45). Its files are
# the guest's root, so the test sees the real kmscon units. Everything runs in
# a throwaway Fedora container: nothing is installed on this machine, and
# buffyboard is built from source inside the container. The guest runs under
# QEMU TCG (no KVM) and takes a few minutes to boot.
#
# The files under system_files/monk (the udev rule and units) are copied into
# the guest, so the test runs the files the image would ship.
#
# Environment:
#   PODMAN        command that runs podman (default podman; on a toolbox or
#                 distrobox use "host-spawn podman")
#   BUFFY_WORK    cache for the disk image and results (default
#                 ~/.cache/pinniped-buffyboard-qemu). Screenshots, the serial
#                 log and results.txt end up in $BUFFY_WORK/out.
#   BUFFY_REF     buffybox tag to build (default 3.6.0)
#   BUFFY_BASE    builder container image (default registry.fedoraproject.org/fedora:45;
#                 it runs as amd64, since the guest is x86_64)
#   BUFFY_DRIVE   script in this directory to run instead of drive.py
#   BUFFY_REBUILD set to 1 to rebuild the disk image
#
# No part of this is run in CI. It needs podman, about 8 GB of disk and
# network access.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/../.." && pwd)"
image="${1:-ghcr.io/pinniped-os/monk:45}"
work="${BUFFY_WORK:-${HOME}/.cache/pinniped-buffyboard-qemu}"
mkdir -p "${work}/dnf" "${work}/out"

# shellcheck disable=SC2206
podman=(${PODMAN:-podman})

exec "${podman[@]}" run --rm --arch amd64 \
    --security-opt label=disable \
    --mount "type=image,source=${image},destination=/image,rw=false" \
    -v "${repo}:/repo:ro" \
    -v "${work}:/work" \
    -v "${work}/dnf:/var/cache/libdnf5" \
    -e BUFFY_REF="${BUFFY_REF:-3.6.0}" \
    -e BUFFY_REBUILD="${BUFFY_REBUILD:-0}" \
    -e BUFFY_DRIVE="${BUFFY_DRIVE:-drive.py}" \
    "${BUFFY_BASE:-registry.fedoraproject.org/fedora:45}" \
    bash /repo/tests/buffyboard-qemu/in-container.sh
