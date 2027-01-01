#!/usr/bin/env bash
# Acrophoca's look: icons, pointers, wallpaper and themes, and Xfce's defaults
# to go with them. build.sh copied system_files/acrophoca before the packages
# were installed, and some of its files replace theirs, so copy it again.
set -euo pipefail

: "${CTX:?CTX must be set}"
cp -a "${CTX}/system_files/acrophoca/." /
PYTHONDONTWRITEBYTECODE=1 python3 "${CTX}/build_files/acrophoca/theme/make.py" /
gtk-update-icon-cache --force /usr/share/icons/Acrophoca
glib-compile-schemas --strict /usr/share/glib-2.0/schemas

# xfdesktop's wallpaper, until someone picks one, is a path compiled into it.
mapfile -t backdrops < <(grep -aoE '/usr/share/(backgrounds|xfce4/backdrops)/[ -~]+\.(png|jpe?g|svg|jxl|webp)' /usr/bin/xfdesktop |
    grep -v '/xfce-\(stripes\|teal\|verticals\)\.' | sort -u)
echo "xfdesktop's default wallpaper: ${backdrops[*]:-none found}"
[[ ${#backdrops[@]} == 1 ]] || { echo "Want one default wallpaper in xfdesktop" >&2; exit 1; }
mkdir -p "$(dirname "${backdrops[0]}")"
ln -sfn /usr/share/backgrounds/acrophoca/strata.png "${backdrops[0]}"

# The network menu only shows in a Wayland task bar as an indicator.
applet=/etc/xdg/autostart/nm-applet.desktop
if [[ -f "${applet}" ]]; then
    sed -i 's/^Exec=nm-applet$/Exec=nm-applet --indicator/' "${applet}"
    grep '^Exec=' "${applet}"
fi

# xfce4-screensaver needs X11; gtklock locks a Wayland session.
python3 "${CTX}/build_files/acrophoca/session-defaults.py" \
    /etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml "gtklock --daemonize"
