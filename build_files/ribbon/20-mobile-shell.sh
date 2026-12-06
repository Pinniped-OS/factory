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

# One transaction, so the shell, its compositor and the settings daemon
# (which require each other's exact version) change together. The Copr's
# priority makes it win even when Fedora's build has a newer version number,
# and distro-sync downgrades in that case. build.sh copies the repository
# file before any Ribbon script runs, so Harbor's install usually pulls the
# Copr's builds already and this finds nothing to do; it makes the result
# the same whichever way the first step resolved.
dnf -y distro-sync --repo="${repo}" --repo=fedora --repo=updates "${pkgs[@]}"

glib-compile-schemas --strict /usr/share/glib-2.0/schemas
