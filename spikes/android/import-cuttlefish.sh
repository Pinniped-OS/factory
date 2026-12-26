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
# Needs docker, curl and python3, about 12 GB of disk while it runs, and
# ci.android.com and storage.googleapis.com reachable.
#
# Put together from the commands the spike ran by hand. It hasn't been run
# from start to finish as one script.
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
# Labels are left behind on purpose: bootc writes them again from the
# image's own file contexts.
tar --xattrs --xattrs-include='security.capability' --numeric-owner -C "${r}" -cf /w/aosp-root.tar .
EOF
chmod +x "${work}/unpack.sh"
# DOCKER_RUN_ARGS: extra arguments for a build host that needs them, such as
# a proxy for dnf.
# shellcheck disable=SC2086
docker run --rm ${DOCKER_RUN_ARGS:-} -v "${work}:/w" "${FEDORA}" /w/unpack.sh "${zip}" >&2

# PLATFORM: the image's platform when it isn't the build host's, for
# example linux/arm64 for an aosp_cf_arm64 target.
name="localhost/aosp-cf:${product}-${bid}"
docker import ${PLATFORM:+--platform "${PLATFORM}"} "${work}/aosp-root.tar" "${name}" >&2
echo "${name}"
