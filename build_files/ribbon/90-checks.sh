#!/usr/bin/env bash
# Ribbon: fail the build unless the shell really is GNOME Mobile, and it fits
# the rest of GNOME in the image. The Copr tracks an out-of-tree fork, so a
# Fedora GNOME update can land before it catches up; this must fail loudly
# rather than publish a mixed shell (factory#83).
set -euo pipefail

fail() { echo "ribbon check failed: $*" >&2; exit 1; }

# The Mobility SIG GNOME Mobile Copr: its packages' vendor and the key that
# signs them (https://download.copr.fedorainfracloud.org/results/@mobility/gnome-mobile/pubkey.gpg).
copr_vendor='Fedora Copr - group @mobility'
copr_keyid='7ac27d6652e2a97b'
copr_pkgs=(gnome-shell gnome-shell-common mutter mutter-common gnome-settings-daemon)

for pkg in "${copr_pkgs[@]}"; do
    rpm -q "${pkg}" >/dev/null || fail "${pkg} is not installed"
    [[ "$(rpm -q --qf '%{VENDOR}' "${pkg}")" == "${copr_vendor}" ]] \
        || fail "${pkg} isn't from the GNOME Mobile Copr (vendor: $(rpm -q --qf '%{VENDOR}' "${pkg}"))"
    sig=$(rpm -q --qf '%{RSAHEADER:pgpsig}' "${pkg}")
    [[ "${sig,,}" == *"key id ${copr_keyid}"* ]] \
        || fail "${pkg} isn't signed by the GNOME Mobile Copr key ${copr_keyid} (${sig})"
    [[ "$(rpm -q --qf '%{VERSION}' "${pkg}")" == *.mobile.* ]] \
        || fail "${pkg} isn't a mobile build ($(rpm -q "${pkg}"))"
done

# The Copr may only provide those five. Anything else from it means the
# repository's includepkgs was lost.
extra=$(rpm -qa --qf '%{NAME}\t%{VENDOR}\n' \
    | awk -F'\t' -v v="${copr_vendor}" '$2 == v { print $1 }' | sort -u \
    | grep -vxF -f <(printf '%s\n' "${copr_pkgs[@]}") || true)
[[ -z "${extra}" ]] || fail "other packages came from the GNOME Mobile Copr: ${extra//$'\n'/ }"

# The five are one build of one fork. gnome-shell requires the exact mutter
# and gnome-settings-daemon version, so a mix can't resolve; check anyway so a
# changed packaging fails here with a clear message.
shell=$(rpm -q --qf '%{VERSION}' gnome-shell)
for pkg in gnome-shell-common mutter mutter-common gnome-settings-daemon; do
    [[ "$(rpm -q --qf '%{VERSION}' "${pkg}")" == "${shell}" ]] \
        || fail "${pkg} is $(rpm -q --qf '%{VERSION}' "${pkg}"), gnome-shell is ${shell}"
done

# The rest of GNOME in the image comes from Fedora and must be the same
# major release as the shell. A Fedora GNOME 52 update with a Copr still on
# 51 (or the other way round) is the mixed shell this check exists to stop.
major="${shell%%.*}"
for pkg in gnome-session gnome-control-center gdm; do
    rpm -q "${pkg}" >/dev/null || fail "${pkg} is not installed"
    v=$(rpm -q --qf '%{VERSION}' "${pkg}")
    [[ "${v%%.*}" == "${major}" ]] \
        || fail "${pkg} is GNOME ${v%%.*} but the mobile shell is GNOME ${major} (${shell}): the Copr is behind or ahead of Fedora"
done

# The shell's dependencies must hold with these builds in place (dependency
# problems, duplicate packages, obsoleted packages).
dnf check || fail "dnf check found problems with the installed packages"

# The mobile session policy is installed and compiled: it is what turns off
# attached modal dialogs and makes the power button blank the screen.
glib-compile-schemas --strict --dry-run /usr/share/glib-2.0/schemas \
    || fail "the GSettings schemas don't compile"
[[ -r /usr/share/glib-2.0/schemas/10_org.gnome.shell.mobile.gschema.override ]] \
    || fail "gnome-shell has no mobile GSettings override"
export GSETTINGS_BACKEND=memory XDG_CURRENT_DESKTOP=GNOME
[[ "$(gsettings get org.gnome.mutter attach-modal-dialogs)" == false ]] \
    || fail "the mobile GSettings override isn't in effect"
[[ -r /usr/share/gnome-shell/gnome-shell-osk-layouts.gresource ]] \
    || fail "gnome-shell has no on-screen keyboard layouts"

# GNOME Mobile is the only session, started by GDM.
sessions=$(find /usr/share/wayland-sessions /usr/share/xsessions -name '*.desktop' 2>/dev/null | sort || true)
[[ "${sessions}" == /usr/share/wayland-sessions/gnome.desktop ]] \
    || fail "GNOME must be the only session, found: ${sessions:-none}"
systemctl is-enabled --quiet gdm.service || fail "gdm.service is not enabled"

echo "Ribbon: GNOME Mobile ${shell} (mutter and gnome-settings-daemon the same build), GNOME ${major} across the image"
