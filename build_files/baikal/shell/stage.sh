#!/usr/bin/env bash
# Baikal's shell, in a build stage of debian/Containerfile: AsteroidOS's
# asteroid-launcher and the Nemo libraries under it, which Debian doesn't
# package, built from the commits AsteroidOS pins (components.tsv). Leaves
# /out/shell.tar, the files the image unpacks over /.
#
# The components' own install steps don't all take DESTDIR, so they install
# into this stage's /usr and the archive is what changed.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

"${here}/packages.sh"
"${here}/fast-cc.sh" /cross
touch /marker
sleep 1
"${here}/build.sh"

# The mce stand-in (mce-stand-in.c).
install -d /usr/libexec/pinniped-os
gcc -O2 -Wall -Wextra -o /usr/libexec/pinniped-os/baikal-mce "${here}/mce-stand-in.c" \
    $(pkg-config --cflags --libs libsystemd)

# What a running image needs: no headers, build metadata or test programs.
find /usr /etc /var/lib /opt -newer /marker \( -type f -o -type l \) \
    -not -path '/var/lib/apt/*' -not -path '/var/lib/dpkg/*' \
    -not -path '/usr/include/*' -not -path '*/pkgconfig/*' -not -path '*/cmake/*' \
    -not -path '*/mkspecs/*' -not -path '/opt/tests/*' -not -path '/usr/share/doc/*' \
    -not -name '*.prl' -not -name '*.a' -not -name '*.la' > /shell.list
# Debug information is most of an unstripped build.
while read -r f; do
    if [[ -f "${f}" && ! -L "${f}" ]] && head -c 4 "${f}" | grep -q $'\x7fELF'; then
        strip --strip-unneeded "${f}" 2>/dev/null || true
    fi
done < /shell.list
mkdir -p /out
tar -cf /out/shell.tar -T /shell.list
wc -l < /shell.list
du -h /out/shell.tar
test -x /usr/bin/asteroid-launcher
# From the list, not a pipe from tar: grep -q leaves at the first match, and
# tar then dies of SIGPIPE, which pipefail turns into a failed build.
grep -qx /usr/bin/asteroid-launcher /shell.list
