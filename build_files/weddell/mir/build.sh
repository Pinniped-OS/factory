#!/usr/bin/env bash
# Rebuild one module of Debian's Mir with Weddell's patch, in a build stage of
# debian/Containerfile, and leave its package in /out.
#
# resize.patch: under Selkie, Lomiri's Mir draws in a window of Selkie's
# compositor, and two size changes close together crashed it (factory#403).
#
# Only the Wayland platform module changes, so only it is built, and it goes
# into Debian's own package in place of the module there. Drop this once
# Debian's Mir has the fix.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
here="$(cd "$(dirname "$0")" && pwd)"

apt-get update
# The package with the module in it; its name carries Mir's platform ABI.
package="$(apt-cache depends mir-platform-graphics-wayland | awk '/Depends: mir-platform-graphics-wayland[0-9]/ {print $2; exit}')"
[[ -n "${package}" ]]

apt-get install -y --no-install-recommends dpkg-dev fakeroot patch
apt-get build-dep -y --no-install-recommends mir
mkdir -p /build/mir /out
cd /build/mir
apt-get source mir
apt-get download "${package}"
debs=("${package}"_*.deb)
[[ ${#debs[@]} -eq 1 ]]
dpkg-deb -R "${debs[0]}" /build/package
modules=(/build/package/usr/lib/*/mir/server-platform/graphics-wayland.so.*)
[[ ${#modules[@]} -eq 1 && -f "${modules[0]}" ]]

cd mir-*/
patch -p1 --fuzz=0 < "${here}/resize.patch"
# Debian's own flags, without the tests and most other platforms (the Wayland
# one links GBM, which only the KMS one looks for).
eval "$(dpkg-buildflags --export=sh)"
cmake -B build -DCMAKE_BUILD_TYPE=None -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_INSTALL_LIBDIR="lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)" \
    -DMIR_ENABLE_RUST=OFF -DMIR_ENABLE_TESTS=OFF -DMIR_ENABLE_WLCS_TESTS=OFF \
    -DMIR_USE_PRECOMPILED_HEADERS=OFF "-DMIR_PLATFORM=gbm-kms;wayland"
cmake --build build --parallel "$(nproc)" --target mirplatformwayland
built="$(find build -name "$(basename "${modules[0]}")" -type f)"
[[ -n "${built}" ]]
# The same libraries as the module it replaces, or it won't load.
needed() { objdump -p "$1" | awk '/NEEDED/ {print $2}' | sort; }
diff <(needed "${modules[0]}") <(needed "${built}")
strip --strip-unneeded -o "${modules[0]}" "${built}"

# A version just above Debian's, so apt keeps this build over the archive's.
sed -i -E 's/^(Version: .*)$/\1+pinniped1/' /build/package/DEBIAN/control
(cd /build/package && find usr -type f -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums)
dpkg-deb --root-owner-group -b /build/package /out
ls -l /out
