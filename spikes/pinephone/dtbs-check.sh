#!/usr/bin/env bash
# Runs the device tree schema check on the PinePhone's three device trees:
# `make CHECK_DTBS=y` on a kernel source tree, and, with DTB-DIR, the same
# schemas against the DTBs a Fedora kernel ships. Fails on any warning.
# factory#250.
#
#   dtbs-check.sh LINUX-TREE [DTB-DIR]
#
# LINUX-TREE is the kernel source for the version being shipped (the upstream
# tag; Fedora's kernel carries no device tree patches here). DTB-DIR is a
# directory with allwinner/sun50i-a64-pinephone-1.{0,1,2}.dtb, such as
# /usr/lib/modules/<ver>/dtb of the image. Needs dt-validate (pip install
# dtschema), swig, libyaml and a C toolchain.
set -euo pipefail

tree="${1:?usage: dtbs-check.sh LINUX-TREE [DTB-DIR]}"
shipped="${2:-}"
revs=(1.0 1.1 1.2)
command -v dt-validate >/dev/null || { echo "dtbs-check: dt-validate not found (pip install dtschema)" >&2; exit 1; }

build="$(mktemp -d)"
trap 'rm -rf "${build}"' EXIT
make -s -C "${tree}" ARCH=arm64 O="${build}" defconfig
targets=()
for r in "${revs[@]}"; do targets+=("allwinner/sun50i-a64-pinephone-${r}.dtb"); done
log="${build}/check.log"
make -s -C "${tree}" ARCH=arm64 O="${build}" -j"$(nproc)" CHECK_DTBS=y "${targets[@]}" 2> "${log}" || { cat "${log}" >&2; exit 1; }
for r in "${revs[@]}"; do
    [[ -s "${build}/arch/arm64/boot/dts/allwinner/sun50i-a64-pinephone-${r}.dtb" ]] || { echo "dtbs-check: no DTB built for ${r}" >&2; exit 1; }
done

status=0
if grep -E '\.dtb' "${log}"; then
    echo "dtbs-check: the source tree's DTBs have schema warnings" >&2
    status=1
else
    echo "ok   dtbs_check clean for sun50i-a64-pinephone-{1.0,1.1,1.2} (source tree)"
fi

if [[ -n "${shipped}" ]]; then
    schema="${build}/Documentation/devicetree/bindings/processed-schema.json"
    for r in "${revs[@]}"; do
        dtb="${shipped}/allwinner/sun50i-a64-pinephone-${r}.dtb"
        [[ -s "${dtb}" ]] || { echo "dtbs-check: ${dtb} is missing" >&2; status=1; continue; }
        if out="$(dt-validate -p "${schema}" "${dtb}" 2>&1)" && [[ -z "${out}" ]]; then
            echo "ok   shipped sun50i-a64-pinephone-${r}.dtb validates"
        else
            echo "${out}" >&2
            status=1
        fi
    done
fi
exit "${status}"
