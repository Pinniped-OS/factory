#!/usr/bin/env bash
# Point apt at one snapshot.debian.org date instead of the live suite
# (images.toml's apt_snapshot), if APT_SNAPSHOT is set. The image keeps that
# source, so the installed system's apt sees the same archive.
#
#   RELEASE=forky APT_SNAPSHOT=20261203T000000Z debian/apt-source.sh [src]
#
# "src" adds the source packages, for build stages.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
release="${RELEASE:?}"
want_src="${1:-}"

[[ -n "${APT_SNAPSHOT:-}" ]] || exit 0
[[ "${APT_SNAPSHOT}" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]

# The base image has no CA certificates, and the snapshot is on HTTPS.
apt-get update
apt-get install -y --no-install-recommends ca-certificates

# Snapshots never get a new Release file, hence check-valid-until=no.
rm -f /etc/apt/sources.list.d/debian.sources
archive="[check-valid-until=no] https://snapshot.debian.org/archive/debian/${APT_SNAPSHOT} ${release} main"
echo "deb ${archive}" > /etc/apt/sources.list
if [[ "${want_src}" == src ]]; then
    echo "deb-src ${archive}" >> /etc/apt/sources.list
fi

# The base image can be newer than the snapshot. Packages that need an exact
# version of their library wouldn't install then, so move what the base has to
# the snapshot's versions first.
printf 'Package: *\nPin: release n=%s\nPin-Priority: 1001\n' "${release}" \
    > /etc/apt/preferences.d/pinniped-snapshot
apt-get update
apt-get -y --allow-downgrades dist-upgrade
rm /etc/apt/preferences.d/pinniped-snapshot
