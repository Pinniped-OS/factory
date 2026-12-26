#!/usr/bin/env bash
# Rebuild Debian's qtmir with Weddell's patches, in a build stage of
# debian/Containerfile, and leave the packages Weddell installs in /out.
#
# resize.patch: under Selkie, Lomiri's screen is a window that changes size
# when the device turns or folds. Mir follows, but qtmir went on drawing at
# the old size.
#
# software-rendering.patch: on a display with no hardware GL (a VM without
# 3D, a GPU Mesa has no driver for) Lomiri ran and drew nothing. From
# qtmir's merge request 197.
#
# Drop each once Debian's qtmir has the fix.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive DEB_BUILD_OPTIONS="nocheck nodoc parallel=$(nproc)"
here="$(cd "$(dirname "$0")" && pwd)"

apt-get update
apt-get install -y --no-install-recommends dpkg-dev fakeroot patch
apt-get build-dep -y --no-install-recommends qtmir
mkdir -p /build /out
cd /build
apt-get source qtmir
cd qtmir-*/
for p in resize software-rendering; do
    patch -p1 --fuzz=0 < "${here}/${p}.patch"
done

# A version just above Debian's, so apt keeps this build over the archive's.
version="$(dpkg-parsechangelog -S Version)+pinniped2"
{
    printf 'qtmir (%s) UNRELEASED; urgency=medium\n\n' "${version}"
    printf '  * Ask Mir for a new surface when the output changes size.\n'
    printf '  * Draw on displays without hardware GL.\n\n'
    printf ' -- Pinniped OS <factory@pinniped-os.invalid>  %s\n\n' "$(date -R -u -d "@$(dpkg-parsechangelog -S Timestamp)")"
    cat debian/changelog
} > debian/changelog.new
mv debian/changelog.new debian/changelog
dpkg-buildpackage -b -uc -us
cp ../libqtmirserver2_*.deb ../qml-module-qtmir_*.deb ../qtmir_*.deb /out/
ls -l /out
