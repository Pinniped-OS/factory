#!/usr/bin/env bash
# The droidc overlay on Debian: what an image running in Selkie on Android
# needs, as build_files/platforms/droidc/ does on Fedora. debian/build.sh
# runs it after the image's own packages.
set -euo pipefail
image="${IMAGE_NAME:?}"

# adb, xdg-open, dconf for the defaults below, and curl, which Homebrew
# fetches its Ruby and every bottle with (/usr is read-only under droidc, so
# nobody can add it later).
apt-get install -y --no-install-recommends \
    adb curl dconf-cli gsettings-desktop-schemas xdg-utils skopeo

# gh, where Debian doesn't carry it (testing dropped it): GitHub's own
# package, pinned by checksum. apt fetches it and checks the checksum itself.
if ! command -v gh >/dev/null; then
    gh_version=2.108.0
    case "$(dpkg --print-architecture)" in
        amd64) gh_sha256=76a64c047e63e296c7dc193ec56918dd852b6da8f1dbeeab5e60eb1faed01b7f ;;
        arm64) gh_sha256=dc79baf37de1cd59e48ea51176ab2e2f86822da14fc1f7aec7a9c5f6792843ac ;;
        *) gh_sha256= ;;
    esac
    if [[ -n "${gh_sha256}" ]]; then
        gh_deb="/tmp/gh_${gh_version}.deb"
        /usr/lib/apt/apt-helper download-file \
            "https://github.com/cli/cli/releases/download/v${gh_version}/gh_${gh_version}_linux_$(dpkg --print-architecture).deb" \
            "${gh_deb}" "SHA256:${gh_sha256}"
        apt-get install -y --no-install-recommends "${gh_deb}"
        rm -f "${gh_deb}"
        gh --version
    fi
fi

# The same login script, browser and home seeding as on Fedora.
cp -a /ctx/system_files/platforms/droidc/etc/profile.d/. /etc/profile.d/
mkdir -p /usr/libexec/pinniped-os /usr/share/user-tmpfiles.d
cp -a /ctx/system_files/platforms/droidc/usr/libexec/pinniped-os/. /usr/libexec/pinniped-os/
# Debian's skeleton home has .profile where Fedora's has .bash_profile.
sed 's/\.bash_profile/.profile/g' \
    /ctx/system_files/platforms/droidc/usr/share/user-tmpfiles.d/pinniped-skel.conf \
    > /usr/share/user-tmpfiles.d/pinniped-skel.conf
sed -i 's/\.bash_profile/.profile/g' /usr/libexec/pinniped-os/droidc-skel
chmod 0755 /usr/libexec/pinniped-os/droidc-browser /usr/libexec/pinniped-os/droidc-skel
for f in .bashrc .profile .bash_logout; do test -f "/etc/skel/${f}"; done

# Terminals in the session start shells that aren't login shells, which on
# Debian don't read /etc/profile.d.
cat >> /etc/bash.bashrc <<'RC'

# Pinniped OS: read /etc/profile.d in shells that aren't login shells too.
if ! shopt -q login_shell; then
    for pinniped_rc in /etc/profile.d/pinniped-*.sh; do
        [ -r "$pinniped_rc" ] && . "$pinniped_rc"
    done
    unset pinniped_rc
fi
RC

# Under droidc /usr is read-only, so apt can't add anything: Homebrew can.
# Homebrew has no 32-bit ARM build, so armhf gets a brew that says so
# instead of a seed that could never install anything (factory#397).
if [[ "$(dpkg --print-architecture)" == armhf ]]; then
    cat > /usr/bin/brew <<'BREW'
#!/bin/sh
echo "Homebrew has no build for 32-bit ARM, so this image can't add software with brew." >&2
exit 1
BREW
    chmod 0755 /usr/bin/brew
else
    cp -a /ctx/system_files/shared/etc/profile.d/pinniped-brew.sh /etc/profile.d/
    cp -a /ctx/system_files/shared/usr/libexec/pinniped-os/brew-setup /usr/libexec/pinniped-os/
    BREW_SEED_ONLY=1 bash /ctx/build_files/shared/30-homebrew.sh
fi

# Android owns locking and screen-off, and the guest has no password.
mkdir -p /etc/dconf/db/pinniped-droidc.d /etc/dconf/profile
cat > /etc/dconf/db/pinniped-droidc.d/00-droidc <<'KEYS'
[org/gnome/desktop/screensaver]
lock-enabled=false

[org/gnome/desktop/session]
idle-delay=uint32 0
KEYS
printf 'user-db:user\nsystem-db:pinniped-droidc\n' > /etc/dconf/profile/user
dconf update
test -f /etc/dconf/db/pinniped-droidc

if [[ "${image}" != monk ]]; then
    "/ctx/images/${image}/droidc.sh"
fi

# No systemd here, so the first login adds Flathub as a user remote. Run that
# part of the login script for a user with an empty home, and look for it.
if command -v flatpak; then
    first_login="$(mktemp -d)"
    sed -n '/^if command -v flatpak/,/^fi$/p' /etc/profile.d/pinniped-droidc.sh > "${first_login}/flathub.sh"
    HOME="${first_login}" sh "${first_login}/flathub.sh"
    remotes="$(HOME="${first_login}" flatpak remotes --user --columns=name,url)"
    echo "Flatpak remotes after the first login: ${remotes:-none}"
    grep -q '^flathub[[:space:]]' <<< "${remotes}"
    rm -rf "${first_login}"
elif [[ "$(dpkg --print-architecture)" != armhf ]]; then
    echo "flatpak is missing" >&2
    exit 1
fi

[[ ! -e /usr/bin/droidc ]] # Selkie binds its own there
for tool in adb skopeo xdg-open dbus-daemon; do command -v "${tool}"; done
echo "droidc overlay done"
