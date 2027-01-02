#!/bin/bash
# Turns an AOSP Cuttlefish build from AOSP's CI into a root filesystem image
# the Containerfile can take as ANDROID.
#
#   spikes/android/import-cuttlefish.sh [build-id] [work-dir]
#
# With no build id, takes the latest build of BRANCH. Prints the image's name:
#
#   docker build -f spikes/android/Containerfile --target bootc \
#       --build-arg PAYLOAD=cuttlefish --build-arg ANDROID=<name> ...
#
# Each partition is a layer of its own (pack-layers.py), and the two halves
# Android is made of come as images too, to put together with another
# build's:
#
#   localhost/aosp-cf:<product>-<build>           all of it
#   localhost/aosp-cf-base:<product>-<build>      system, system_ext, product
#   localhost/aosp-cf-hardware:<product>-<build>  vendor, odm and the rest
#
# Needs docker, curl and python3, about 12 GB of disk while it runs, and
# ci.android.com and storage.googleapis.com reachable.
#
# Run once from start to finish, for an aarch64 build.
set -euo pipefail

BRANCH="${BRANCH:-aosp-android-latest-release}"
TARGET="${TARGET:-aosp_cf_x86_64_only_phone-userdebug}"
FEDORA="${FEDORA:-quay.io/fedora/fedora:44}"
product="${TARGET%-*}"

bid="${1:-}"
work="${2:-$(mktemp -d)}"
mkdir -p "${work}/img"

# CI's pages carry the signed download address of an artifact in their source.
artifact_url() {
    curl -sS --fail -L "$1" | python3 -I -c '
import json, re, sys
m = re.search(r"\"artifactUrl\":\"([^\"]+)\"", sys.stdin.read())
if not m:
    sys.exit("No download address on the page")
print(json.loads("\"" + m.group(1) + "\""))'
}

if [ -z "${bid}" ]; then
    bid="$(curl -sS --fail -L "https://ci.android.com/builds/latest/branches/${BRANCH}/targets/${TARGET}/view/BUILD_INFO" |
        grep -o -E '"buildId":"[0-9]+"' | head -1 | grep -o -E '[0-9]+')"
fi
echo "Build ${bid} of ${TARGET}" >&2

zip="${product}-img-${bid}.zip"
curl -sS --fail -L -o "${work}/${zip}" \
    "$(artifact_url "https://ci.android.com/builds/submitted/${bid}/${TARGET}/latest/view/${zip}")"

# Unpacking wants root (the files' owners and capabilities) and tools Fedora
# packages, so it runs in a container. The build's super.img holds the
# partitions; each is an EROFS image. They go into one tree, each partition
# where Android would mount it.
cat > "${work}/unpack.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
dnf -y -q install android-tools erofs-utils unzip tar >/dev/null
cd /w/img
unzip -q -o "/w/$1" super.img
simg2img super.img super.raw
find super.img -delete
mkdir -p parts
lpunpack super.raw parts
find super.raw -delete

r=/root-tree
mkdir -p "${r}"
fsck.erofs --extract="${r}" --overwrite --xattrs parts/system_a.img >/dev/null
for p in system_ext product vendor odm vendor_dlkm system_dlkm odm_dlkm; do
    [ -L "${r}/${p}" ] && continue
    [ -f "parts/${p}_a.img" ] || continue
    mkdir -p "${r}/${p}"
    # A mounted partition hides what the system image keeps at its mount point.
    find "${r}/${p}" -mindepth 1 -delete
    fsck.erofs --extract="${r}/${p}" --overwrite --xattrs "parts/${p}_a.img" >/dev/null
done
# One tar file per partition, each of which becomes a layer. Labels are left
# behind on purpose: bootc writes them again from the image's own file
# contexts. Sorted, and with no time later than the build's own, so that the
# same partition gives the same file whenever it is unpacked.
stamp="$(stat -c %Y "${r}/system/build.prop")"
layer() {
    local out="$1"
    shift
    tar --sort=name --numeric-owner --xattrs --xattrs-include='security.capability' \
        --mtime="@${stamp}" --clamp-mtime \
        --pax-option='exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime' \
        -C "${r}" -cf "${out}" "$@"
}
mkdir -p /w/base /w/hardware
find /w/base /w/hardware -mindepth 1 -delete
hardware=()
n=10
for p in vendor odm vendor_dlkm system_dlkm odm_dlkm; do
    [ -d "${r}/${p}" ] && [ ! -L "${r}/${p}" ] || continue
    [ -n "$(ls -A "${r}/${p}")" ] || continue
    layer "/w/hardware/${n}-${p}.tar" "${p}"
    hardware+=("${p}")
    n=$((n + 10))
done
layer /w/base/20-system_ext.tar system_ext
layer /w/base/30-product.tar product
# The system layer is the root and everything not in a layer above. The
# other partitions' directories stay in it, empty, as the mount points
# they are.
excludes=(--exclude=./system_ext/* --exclude=./product/*)
for p in "${hardware[@]}"; do
    excludes+=("--exclude=./${p}/*")
done
layer /w/base/10-system.tar "${excludes[@]}" .
EOF
chmod +x "${work}/unpack.sh"
# DOCKER_RUN_ARGS: extra arguments for a build host that needs them, such as
# a proxy for dnf.
# shellcheck disable=SC2086
docker run --rm ${DOCKER_RUN_ARGS:-} -v "${work}:/w" "${FEDORA}" /w/unpack.sh "${zip}" >&2

# PLATFORM: the images' platform when it isn't the build host's, for
# example linux/arm64 for an aosp_cf_arm64 target.
here="$(cd "$(dirname "$0")" && pwd)"
platform="${PLATFORM:-linux/$(docker version --format '{{.Server.Arch}}')}"
tag="${product}-${bid}"
"${here}/pack-layers.py" "localhost/aosp-cf-base:${tag}" "${platform}" "${work}"/base/*.tar | docker load >&2
"${here}/pack-layers.py" "localhost/aosp-cf-hardware:${tag}" "${platform}" "${work}"/hardware/*.tar | docker load >&2
"${here}/pack-layers.py" "localhost/aosp-cf:${tag}" "${platform}" "${work}"/base/*.tar "${work}"/hardware/*.tar | docker load >&2
echo "localhost/aosp-cf:${tag}"
