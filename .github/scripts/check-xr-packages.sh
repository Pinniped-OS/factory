#!/usr/bin/env bash
# Checks that every package in build_files/harbor/xr-packages.txt resolves
# against the Fedora repositories, on each arch in ARCHES, without installing
# anything. Run it inside the Fedora base image Harbor is built from:
#
#   podman run --rm -v "$PWD":/w:ro,z quay.io/fedora/fedora-bootc:45 \
#       bash /w/.github/scripts/check-xr-packages.sh
#
# ARCHES (default "x86_64 aarch64") and LIST (default: the file above) can be
# set in the environment. Other arches use dnf's --forcearch, so no emulation.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
list="${LIST:-${here}/../../build_files/harbor/xr-packages.txt}"
arches="${ARCHES:-x86_64 aarch64}"
# shellcheck source=/dev/null
release="$(. /etc/os-release && echo "${VERSION_ID}")"

mapfile -t packages < <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "${list}" | grep -v '^$' || true)
if [[ ${#packages[@]} -eq 0 ]]; then
    echo "::error::${list} names no packages"
    exit 1
fi
echo "Fedora ${release}: checking ${packages[*]} on ${arches}"

failed=0
for arch in ${arches}; do
    root="$(mktemp -d)"
    dnf=(dnf -y --forcearch="${arch}" --installroot="${root}" --use-host-config --releasever="${release}")

    # One query per package, so a gap is reported by name.
    for pkg in "${packages[@]}"; do
        found="$("${dnf[@]}" repoquery -q --available --latest-limit=1 --arch="${arch}" \
            --qf '%{name}-%{evr}.%{arch}\n' "${pkg}" | sort -u || true)"
        if [[ -z "${found}" ]]; then
            echo "::error::${pkg} is not available for ${arch} on Fedora ${release}"
            failed=1
        else
            echo "${arch}: ${found}"
        fi
    done

    # Then all of them at once, so a missing dependency or a conflict fails
    # too. --assumeno stops after the transaction is resolved and prints it.
    out="$("${dnf[@]}" install --assumeno "${packages[@]}" 2>&1)" && rc=0 || rc=$?
    # dnf5 exits 1 when --assumeno declines a resolved transaction; a real
    # resolution failure says so in the output.
    if grep -Eqi 'Failed to resolve|Problem|No match for argument|conflicting requests|nothing provides' <<<"${out}"; then
        echo "${out}"
        echo "::error::the XR packages do not resolve together for ${arch} on Fedora ${release}"
        failed=1
    elif ! grep -q 'Transaction Summary' <<<"${out}"; then
        echo "${out}"
        echo "::error::dnf gave no transaction for ${arch} (exit ${rc})"
        failed=1
    else
        echo "${arch}: resolved together:"
        grep -A3 'Transaction Summary' <<<"${out}" || true
    fi
    rm -rf "${root}"
done
exit "${failed}"
