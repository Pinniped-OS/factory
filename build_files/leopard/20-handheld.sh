#!/usr/bin/env bash
# Leopard: the handheld packages Bazzite takes from Terra and the
# ublue-os/bazzite Copr (factory#117): InputPlumber, PowerStation,
# steamos-manager, the gamescope sessions, OpenGamepadUI, powerbuttond and the
# Steam Deck fan, display and audio packages.
#
# Runs after 10-gamescope.sh, so the Steam the gamescope sessions need is
# already installed on x86_64. The repositories and their allowlists are in
# lib/third-party.sh. The repositories live only in a scratch reposdir, every
# package is checked against its pinned key before it is installed, and the
# keys never enter the image's keyring. 90-checks.sh checks the result.
#
# A package that isn't published for this release and arch, or that
# lib/third-party.sh says can't install here, is skipped with a log line.
set -euo pipefail

# shellcheck source=build_files/leopard/lib/third-party.sh
source "${CTX:-/ctx}/build_files/leopard/lib/third-party.sh"

arch="$(uname -m)"
work="${THIRD_PARTY_WORK}"
rm -rf "${work}"
mkdir -p "${work}/repos.d" "${work}/cache" "${work}/download" "${work}/verified"

terra_fpr="$(terra_fingerprint)"
make_keyring "${THIRD_PARTY_KEYS}/RPM-GPG-KEY-terra${RELEASE}" "${terra_fpr}" "${work}/keyring-terra"
make_keyring "${THIRD_PARTY_KEYS}/RPM-GPG-KEY-copr-ublue-os-bazzite" "${BAZZITE_FINGERPRINT}" "${work}/keyring-bazzite"

join() { local IFS=,; echo "$*"; }

# Terra's own terra.repo uses a metalink over its mirror network; this is the
# origin it names, over HTTPS. RPMs are signed, metadata isn't (as Terra and
# Copr publish them), so the pinned keys are what we trust.
cat > "${work}/repos.d/pinniped-leopard-terra.repo" <<EOF
[pinniped-leopard-terra]
name=Terra ${RELEASE} (Leopard allowlist)
baseurl=https://repos.fyralabs.com/terra${RELEASE}
type=rpm-md
gpgcheck=1
gpgkey=file://${THIRD_PARTY_KEYS}/RPM-GPG-KEY-terra${RELEASE}
repo_gpgcheck=0
enabled=1
skip_if_unavailable=False
includepkgs=$(join "${TERRA_PACKAGES[@]}")
EOF

bazzite_here=false
for a in "${BAZZITE_ARCHES[@]}"; do
    [[ "${a}" == "${arch}" ]] && bazzite_here=true
done
if [[ "${bazzite_here}" == true ]]; then
    cat > "${work}/repos.d/pinniped-leopard-bazzite.repo" <<EOF
[pinniped-leopard-bazzite]
name=ublue-os/bazzite Copr (Leopard allowlist)
baseurl=https://download.copr.fedorainfracloud.org/results/ublue-os/bazzite/fedora-${RELEASE}-${arch}/
type=rpm-md
gpgcheck=1
gpgkey=file://${THIRD_PARTY_KEYS}/RPM-GPG-KEY-copr-ublue-os-bazzite
repo_gpgcheck=0
enabled=1
skip_if_unavailable=False
includepkgs=$(join "${BAZZITE_PACKAGES[@]}")
EOF
else
    for pkg in "${BAZZITE_PACKAGES[@]}"; do
        echo "Leopard: skipping ${pkg} on ${arch}: the ublue-os/bazzite Copr has no fedora-${RELEASE}-${arch} chroot"
    done
fi

# Only these repositories, with their own cache, so neither touches the
# image's dnf configuration or the shared dnf cache.
dnf_3p=(dnf -q --setopt=reposdir="${work}/repos.d" --setopt=cachedir="${work}/cache")

# Which packages to take from one repository, and from where.
pick() {
    local repo="$1"; shift
    local published pkg reason
    published="$("${dnf_3p[@]}" repoquery --repo="${repo}" --arch="${arch}" --arch=noarch \
        --qf '%{name}\n' "$@" | sort -u)"
    for pkg in "$@"; do
        if ! grep -qx "${pkg}" <<< "${published}"; then
            echo "Leopard: skipping ${pkg} on ${arch}: not published in ${repo} for Fedora ${RELEASE}" >&2
        elif reason="$(skip_reason "${arch}" "${pkg}")" && [[ -n "${reason}" ]]; then
            echo "Leopard: skipping ${pkg} on ${arch}: ${reason}" >&2
        else
            echo "${pkg}"
        fi
    done
}

# Download, then check each package against its repository's key alone.
fetch() {
    local repo="$1" keyring="$2" fpr="$3"; shift 3
    local dest="${work}/download/${repo}" rpm
    mkdir -p "${dest}"
    "${dnf_3p[@]}" download --repo="${repo}" --arch="${arch}" --arch=noarch \
        --destdir="${dest}" "$@"
    for rpm in "${dest}"/*.rpm; do
        check_rpm "${rpm}" "${keyring}" "${fpr}" \
            || { echo "${rpm##*/}: signature check against the pinned ${repo} key failed" >&2; exit 1; }
        mv "${rpm}" "${work}/verified/"
    done
}

# Through a file, so a failed repoquery fails the build instead of looking
# like an empty repository.
pick pinniped-leopard-terra "${TERRA_PACKAGES[@]}" > "${work}/terra.list"
mapfile -t terra < "${work}/terra.list"
bazzite=()
if [[ "${bazzite_here}" == true ]]; then
    pick pinniped-leopard-bazzite "${BAZZITE_PACKAGES[@]}" > "${work}/bazzite.list"
    mapfile -t bazzite < "${work}/bazzite.list"
fi

if (( ${#terra[@]} )); then
    fetch pinniped-leopard-terra "${work}/keyring-terra" "${terra_fpr}" "${terra[@]}"
fi
if (( ${#bazzite[@]} )); then
    fetch pinniped-leopard-bazzite "${work}/keyring-bazzite" "${BAZZITE_FINGERPRINT}" "${bazzite[@]}"
fi

# Install the checked files. dnf finds their dependencies in Fedora's
# repositories only: the third-party ones aren't in its reposdir.
shopt -s nullglob
verified=("${work}/verified"/*.rpm)
shopt -u nullglob
if (( ${#verified[@]} )); then
    dnf -y install "${verified[@]}"
fi

for pkg in "${terra[@]}" "${bazzite[@]}"; do
    rpm -q "${pkg}" >/dev/null || { echo "${pkg} did not install" >&2; exit 1; }
done
echo "Leopard: installed from Terra on ${arch}: ${terra[*]:-none}"
echo "Leopard: installed from ublue-os/bazzite on ${arch}: ${bazzite[*]:-none}"

# The repositories, their metadata and the keyrings go; the verified files
# stay in /tmp for 90-checks.sh.
rm -rf "${work}/repos.d" "${work}/cache" "${work}/download" "${work}"/keyring-* "${work}"/*.list
