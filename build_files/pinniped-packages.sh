#!/usr/bin/env bash
# Install RPMs from Pinniped-OS/packages: what Pinniped OS needs and Fedora
# doesn't ship (docs/packages.md). Source it from a variant or overlay script:
#
#   source "${CTX}/build_files/pinniped-packages.sh"
#   pinniped_dnf -y install luna-next-cardshell
#
# The Containerfile mounts the repository, from the pinned
# ghcr.io/pinniped-os/packages image, at /var/cache/pinniped-packages for
# the variant and overlay steps only. pinniped_dnf is dnf with that
# repository added for the one command, so no repository file is written
# and the booted system has no repository it can't reach.
#
# The RPMs are not signed: the pinned image digest is what's trusted, as
# for the base image. Fedora's own packages are still signature-checked.
# The repository has a lower priority than Fedora's (a higher number), so a
# package Fedora ships is never replaced by one of the same name from here.

PINNIPED_PACKAGES_DIR="${PINNIPED_PACKAGES_DIR:-/var/cache/pinniped-packages}"

pinniped_dnf() {
    if [[ ! -f "${PINNIPED_PACKAGES_DIR}/repodata/repomd.xml" ]]; then
        echo "No package repository at ${PINNIPED_PACKAGES_DIR}:" \
            "the Containerfile mounts it for the variant and overlay steps" >&2
        return 1
    fi
    dnf --repofrompath="pinniped-packages,file://${PINNIPED_PACKAGES_DIR}" \
        --setopt=pinniped-packages.gpgcheck=0 \
        --setopt=pinniped-packages.priority=200 \
        --setopt=pinniped-packages.metadata_expire=0 \
        "$@"
}
