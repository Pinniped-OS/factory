#!/usr/bin/env bash
# Ribbon: GNOME Mobile, step two. Swap Fedora's gnome-shell, mutter and
# gnome-settings-daemon for the Mobility SIG's GNOME Mobile builds, GNOME
# Shell's phone and tablet shell. The repository file is in
# system_files/ribbon/ (copied before this script runs) and lists the five
# packages the Copr may provide. 90-checks.sh verifies the swap.
set -euo pipefail

repo='copr:copr.fedorainfracloud.org:group_mobility:gnome-mobile'
pkgs=(gnome-shell gnome-shell-common mutter mutter-common gnome-settings-daemon)

# The mobile shell is the only session on a phone: no Classic session, no
# second desktop to log into.
dnf -y remove gnome-classic-session || true

# The Copr publishes the packages one at a time, so in the middle of a release
# it can have a new settings daemon but not yet the shell that goes with it.
# Take the newest version it has all five of, not the newest of each.
version=$(
    for pkg in "${pkgs[@]}"; do
        dnf -q repoquery --repo="${repo}" --qf '%{version}\n' "${pkg}" | sort -u
    done | sort -V | uniq -c \
        | awk -v n="${#pkgs[@]}" '$1 == n { v = $2 } END { print v }'
)
[[ -n "${version}" ]] || { echo "no version of ${pkgs[*]} is complete in ${repo}" >&2; exit 1; }
echo "Ribbon: GNOME Mobile ${version}"

# One transaction, so the shell, its compositor and the settings daemon
# (which require each other's exact version) change together. The Copr's
# priority makes it win even when Fedora's build has a newer version number,
# and naming the version downgrades in that case. build.sh copies the
# repository file before any Ribbon script runs, so Harbor's install can pull
# some or all of the Copr's builds already; this makes the result the same
# whichever way the first step resolved.
dnf -y install --allow-downgrade --repo="${repo}" --repo=fedora --repo=updates \
    "${pkgs[@]/%/-${version}}"

glib-compile-schemas --strict /usr/share/glib-2.0/schemas
