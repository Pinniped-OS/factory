#!/usr/bin/env bash
# shellcheck disable=SC2034 # The variables are for the scripts that source this.
# The Surface overlay's package source (factory#86), shared by the install
# scripts and 90-checks.sh. Sourced, not run: build.sh only runs
# build_files/platforms/surface/*.sh.

# The Fedora Mobility SIG's Surface Copr, as the repository file in
# system_files/platforms/surface/usr/share/dnf5/repos.d/mobility-surface.repo
# names it.
SURFACE_REPO='copr:copr.fedorainfracloud.org:group_mobility:surface'

# Its signing key, vendored in the image and pinned here. Copr makes one key
# per project; it is trusted because it came from the Copr backend over HTTPS
# (2026-12-06). Expires 2031-08-15: a new key needs vendoring and pinning here.
SURFACE_KEY=/usr/share/pinniped-os/rpm-gpg/RPM-GPG-KEY-copr-mobility-surface
SURFACE_FINGERPRINT=45B9AD5D4867592C83052413FB977AEDE96D56F5
# The key ID rpm prints for a signature: the fingerprint's last 16 digits.
SURFACE_KEYID=fb977aede96d56f5

# What the overlay takes from the Copr. Must match the repository's
# includepkgs (90-checks.sh compares them).
SURFACE_KERNEL_PACKAGES=(kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra)
SURFACE_PACKAGES=("${SURFACE_KERNEL_PACKAGES[@]}" iptsd libwacom libwacom-data libwacom-utils)

# The Copr builds for x86_64 only; every Arm Surface is out of linux-surface's
# scope (docs/hardware.md).
SURFACE_ARCHES=(x86_64)

surface_arch_supported() {
    local arch a
    arch="$(uname -m)"
    for a in "${SURFACE_ARCHES[@]}"; do
        [[ "${a}" == "${arch}" ]] && return 0
    done
    echo "The Surface overlay is x86_64 only; this build is ${arch}. Fix images.toml." >&2
    return 1
}
