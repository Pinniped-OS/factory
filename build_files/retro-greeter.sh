#!/usr/bin/env bash
# The login screen of the retro seals: greetd with a small login window of our
# own (system_files/retro-greeter), drawn with the seal's GTK theme in labwc.
# Run by a seal's own script, which brings the theme, the wallpaper and
# /usr/share/pinniped-os/retro-greeter/seal.conf.
set -euo pipefail

: "${CTX:?CTX must be set}"
dnf -y install greetd labwc swaybg gtk3 python3-gobject
cp -a "${CTX}/system_files/retro-greeter/." /
id greetd > /dev/null || { echo "Fedora's greetd has no greetd user; fix /etc/greetd/config.toml" >&2; exit 1; }
# Where the login window keeps the last user's name.
echo 'd /var/lib/greetd 0750 greetd greetd -' > /usr/lib/tmpfiles.d/pinniped-retro-greeter.conf
systemctl enable greetd.service
systemctl set-default graphical.target
