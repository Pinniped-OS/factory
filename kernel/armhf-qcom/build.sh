#!/usr/bin/env bash
# Builds Debian's armhf kernel with Qualcomm APQ8064/APQ8060 support
# (factory#256): Debian's linux source and Debian's own armmp config, plus
# build-env.config and qcom.config. Run it as root in the Debian base that
# images.toml pins ([bases.debian]), on any arch; it cross-compiles:
#
#   docker run --rm -v "$PWD":/w -w /w -e OUT=/w/out/armhf-qcom \
#       docker.io/library/debian:forky@sha256:... kernel/armhf-qcom/build.sh
#
# Env:
#   OUT             results (default out/armhf-qcom)
#   WORK            source and objects, about 15 GB (default $OUT/work)
#   KERNEL_VERSION  Debian source version, e.g. 7.3.8-1. Default: the version
#                   linux-image-armmp:armhf resolves to in this apt state,
#                   the one an image built now would ship.
#   JOBS            make -j (default nproc)
#   CONFIG_ONLY=1   stop after the config check
#   DTSCHEMA_VERSION  dtschema for dtbs_check (default 2026.9, as Tegra210's)
#
# Writes to OUT: debs/linux-image-*.deb, dtbs/*.dtb, config, zImage, Image,
# kernelrelease, source-version, unpack.env, sizes.md and dtbs-check/.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/../.." && pwd)"
OUT="${OUT:-${repo}/out/armhf-qcom}"
WORK="${WORK:-${OUT}/work}"
JOBS="${JOBS:-$(nproc)}"
DTSCHEMA_VERSION="${DTSCHEMA_VERSION:-2026.9}"
export DEBIAN_FRONTEND=noninteractive
mkdir -p "${OUT}" "${WORK}"
OUT="$(cd "${OUT}" && pwd)"
WORK="$(cd "${WORK}" && pwd)"

# The device trees: the Nexus 7 2013, and the in-tree APQ8060 board. There is
# no TouchPad (tenderloin/topaz) device tree in the kernel tree; the
# DragonBoard shares its SoC file (qcom-msm8660.dtsi) and stands in for it.
DTBS=(qcom/qcom-apq8064-asus-nexus7-flo.dtb qcom/qcom-apq8060-dragonboard.dtb)

echo "::group::Build tools"
dpkg --add-architecture armhf
sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/debian.sources
apt-get update
apt-get install -y --no-install-recommends \
    build-essential gcc-arm-linux-gnueabihf bc bison flex cpio kmod rsync \
    libssl-dev libelf-dev libdw-dev openssl dpkg-dev debhelper fakeroot \
    python3 python3-venv python3-dev swig xz-utils zstd ca-certificates
echo "::endgroup::"

version="${KERNEL_VERSION:-$(apt-cache policy linux-image-armmp:armhf | awk '/Candidate:/ {print $2}')}"
[[ "${version}" =~ ^[0-9][0-9A-Za-z.+~]*-[0-9A-Za-z.+~]+$ ]] || {
    echo "Not a Debian kernel version: '${version}'" >&2
    exit 1
}
# Debian's armmp image package for that version, e.g. linux-image-7.3.8+deb14-armmp.
image_pkg="$(apt-cache depends "linux-image-armmp:armhf=${version}" | grep -o 'linux-image-[^ ]*-armmp' | head -n 1)"
[[ -n "${image_pkg}" ]] || { echo "No linux-image-armmp ${version} in this apt state" >&2; exit 1; }
echo "Debian linux ${version} (${image_pkg})"
echo "${version}" > "${OUT}/source-version"

echo "::group::Debian's source and armmp config"
cd "${WORK}"
src="${WORK}/linux-${version%-*}"
if [[ ! -f "${src}/Makefile" ]]; then
    apt-get source --only-source "linux=${version}"
fi
# Since 7.3 the config sits in linux-base-<abi>-armmp under /usr/lib/modules;
# before, in the image package under /boot. Take whichever holds it.
rm -rf "${WORK}/stock" "${WORK}"/*.deb
mkdir "${WORK}/stock"
apt-get download "${image_pkg}:armhf=${version}"
apt-get download "${image_pkg/linux-image-/linux-base-}:armhf=${version}" || true
for deb in "${WORK}"/*.deb; do dpkg-deb -x "${deb}" "${WORK}/stock"; done
stock_config="$(find "${WORK}/stock" \( -path '*/usr/lib/modules/*/config' -o -path '*/boot/config-*' \) -type f | head -n 1)"
[[ -n "${stock_config}" ]] || { echo "No config in ${image_pkg}" >&2; exit 1; }
echo "Base config: ${stock_config#"${WORK}"/stock}"
echo "::endgroup::"

obj="${WORK}/build"
mkdir -p "${obj}"
make_args=(-C "${src}" O="${obj}" ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- -j"${JOBS}")

echo "::group::Config"
cp "${stock_config}" "${obj}/.config"
"${src}/scripts/kconfig/merge_config.sh" -m -O "${obj}" "${obj}/.config" \
    "${here}/build-env.config" "${here}/qcom.config"
make "${make_args[@]}" olddefconfig
echo "::endgroup::"
python3 "${here}/check_config.py" "${src}" "${obj}/.config" \
    "${here}/build-env.config" "${here}/qcom.config"
cp "${obj}/.config" "${OUT}/config"
krel="$(make -s "${make_args[@]}" kernelrelease)"
echo "${krel}" > "${OUT}/kernelrelease"
echo "Kernel release ${krel}"
[[ "${CONFIG_ONLY:-0}" == 1 ]] && exit 0

echo "::group::Build (bindeb-pkg)"
# The image package only: no headers or debug packages. The package lands
# in the parent of O, which is WORK.
rm -f "${WORK}"/linux-*.deb "${WORK}"/linux-upstream_*
make "${make_args[@]}" \
    DEB_BUILD_PROFILES="pkg.linux-upstream.nokernelheaders pkg.linux-upstream.nokerneldbg" \
    KDEB_PKGVERSION="${version}+qcom1" bindeb-pkg
echo "::endgroup::"
rm -rf "${OUT}/debs" "${OUT}/dtbs"
mkdir -p "${OUT}/debs" "${OUT}/dtbs"
mv "${WORK}/linux-image-${krel}_"*.deb "${OUT}/debs/"
cp "${obj}/arch/arm/boot/zImage" "${obj}/arch/arm/boot/Image" "${OUT}/"
for dtb in "${DTBS[@]}"; do
    cp "${obj}/arch/arm/boot/dts/${dtb}" "${OUT}/dtbs/"
done
ls -l "${OUT}/debs" "${OUT}/dtbs" "${OUT}/zImage" "${OUT}/Image"

# The kernel's own TEXT_OFFSET: _text sits at PAGE_OFFSET + TEXT_OFFSET.
text="$(awk '$3 == "_text" {print $1}' "${obj}/System.map")"
page_offset="$(sed -n 's/^CONFIG_PAGE_OFFSET=//p' "${obj}/.config")"
text_offset="$(printf '%#x' $((0x${text} - page_offset)))"
bss_start="$(awk '$3 == "__bss_start" {print $1}' "${obj}/System.map")"
bss_stop="$(awk '$3 == "__bss_stop" {print $1}' "${obj}/System.map")"
bss="$((0x${bss_stop} - 0x${bss_start}))"
printf 'TEXT_OFFSET=%s\nBSS=%s\n' "${text_offset}" "${bss}" > "${OUT}/unpack.env"
python3 "${here}/sizes.py" --zimage "${OUT}/zImage" --image "${OUT}/Image" \
    --text-offset "${text_offset}" --bss "${bss}" \
    --initramfs-note "not built here; the QEMU gate job measures the image's dracut initramfs" \
    --device "Nexus 7 2013 (flo)|0x07c00000|${OUT}/dtbs/qcom-apq8064-asus-nexus7-flo.dtb|lk2nd msm8960 target" \
    --device "HP TouchPad|0x03200000||no TouchPad device tree in the kernel tree" \
    --device "APQ8060 DragonBoard (TouchPad stand-in)|0x03200000|${OUT}/dtbs/qcom-apq8060-dragonboard.dtb|same SoC file as the TouchPad; lk2nd's default 50 MiB window" \
    | tee "${OUT}/sizes.md"

echo "::group::dtbs_check"
# dtschema needs pylibfdt, which pip builds from source here (python3-dev, swig).
rm -rf "${WORK}/dts"
python3 -m venv "${WORK}/dts"
"${WORK}/dts/bin/pip" install --quiet "dtschema==${DTSCHEMA_VERSION}"
PATH="${WORK}/dts/bin:${PATH}" ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- \
    "${repo}/tests/dtbs-check.sh" "${obj}" "${repo}/tests/dtbs-baseline/armhf-qcom" \
    "${OUT}/dtbs-check" "${DTBS[@]}"
echo "::endgroup::"
