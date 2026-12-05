#!/usr/bin/env bash
# Write Pinniped OS identity into /usr/lib/os-release and
# /usr/share/pinniped-os/image-info.json.
#
# ID stays "fedora" so tools that key off it (dnf, toolbox, distrobox,
# Flatpak runtimes) keep working; the image is named through NAME,
# VARIANT, VARIANT_ID, IMAGE_ID and IMAGE_VERSION, which os-release(5)
# defines for exactly this.
set -euo pipefail

pretty="${IMAGE_PRETTY_NAME:-${IMAGE_NAME^}}"
platform="${IMAGE_PLATFORM:-}"
tag="${RELEASE}${platform:+-${platform}}"
version="${IMAGE_VERSION:-${tag}}"
variant_id="${IMAGE_NAME}${platform:+-${platform}}"
osr=/usr/lib/os-release

set_key() {
    local key="$1" value="$2"
    if grep -q "^${key}=" "${osr}"; then
        sed -i "s|^${key}=.*|${key}=\"${value}\"|" "${osr}"
    else
        echo "${key}=\"${value}\"" >> "${osr}"
    fi
}

set_key NAME "Pinniped OS"
set_key PRETTY_NAME "Pinniped OS ${pretty} ${RELEASE}${platform:+ (${platform})}"
set_key VARIANT "${pretty}${platform:+ for ${platform}}"
set_key VARIANT_ID "${variant_id}"
set_key IMAGE_ID "${IMAGE_NAME}"
set_key IMAGE_VERSION "${version}"
set_key HOME_URL "https://github.com/Pinniped-OS"
set_key DOCUMENTATION_URL "https://github.com/Pinniped-OS/factory"
set_key SUPPORT_URL "https://github.com/Pinniped-OS/factory/issues"
set_key BUG_REPORT_URL "https://github.com/Pinniped-OS/factory/issues"
set_key DEFAULT_HOSTNAME "pinniped"

mkdir -p /usr/share/pinniped-os
cat > /usr/share/pinniped-os/image-info.json <<JSON
{
  "image-name": "${IMAGE_NAME}",
  "image-vendor": "${IMAGE_VENDOR:-pinniped-os}",
  "image-ref": "${IMAGE_REF}",
  "image-tag": "${tag}",
  "image-platform": "${platform}",
  "image-version": "${version}",
  "image-base": "${IMAGE_BASE:-fedora}",
  "base-release": "${RELEASE}",
  "fedora-version": "${RELEASE}"
}
JSON

cat "${osr}"
