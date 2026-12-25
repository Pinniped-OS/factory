#!/usr/bin/env bash
# The droidc overlay on Debian: what an image running in Selkie on Android
# needs, as build_files/platforms/droidc/ does on Fedora. debian/build.sh
# runs it after the image's own packages.
set -euo pipefail
image="${IMAGE_NAME:?}"

# adb, xdg-open, dconf for the defaults below, and git for Homebrew's seed.
apt-get install -y --no-install-recommends \
    adb dconf-cli gsettings-desktop-schemas xdg-utils skopeo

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
cp -a /ctx/system_files/shared/etc/profile.d/pinniped-brew.sh /etc/profile.d/
cp -a /ctx/system_files/shared/usr/libexec/pinniped-os/brew-setup /usr/libexec/pinniped-os/
BREW_SEED_ONLY=1 bash /ctx/build_files/shared/30-homebrew.sh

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

[[ ! -e /usr/bin/droidc ]] # Selkie binds its own there
for tool in adb skopeo xdg-open dbus-daemon; do command -v "${tool}"; done
echo "droidc overlay done"
