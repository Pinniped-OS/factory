#!/usr/bin/env bash
# Nanophoca: a classic Mac style desktop, for desktops and laptops
# (factory#442).
#
# The desktop is NugDesk, from Sean Malseed's (Action Retro's) Nugget Linux,
# which runs on vintage Macs. Pinniped-OS/packages ports it to Wayland
# (docs/packages.md). labwc is the compositor: NugDesk is the desktop behind
# every window, its menu bar is in front, and other programs' windows are
# labwc's.
set -euo pipefail

# shellcheck source=build_files/pinniped-packages.sh
source "${CTX}/build_files/pinniped-packages.sh"

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

pinniped_dnf -y install nugdesk

# The login screen, and what NugDesk leaves to other programs: passwords
# (gnome-keyring), permission questions (mate-polkit), notifications (mako),
# the screen lock, the network (nmtui), and the portals Flatpak apps use.
dnf -y install \
    brightnessctl \
    gnome-keyring \
    gnome-keyring-pam \
    greetd \
    greetd-selinux \
    gtkgreet \
    mako \
    mate-polkit \
    mesa-dri-drivers \
    NetworkManager-tui \
    NetworkManager-wifi \
    swayidle \
    swaylock \
    wlr-randr \
    xdg-desktop-portal-gtk \
    xdg-desktop-portal-wlr \
    xdg-user-dirs

# Programs NugDesk has none of its own for: a browser, Bluetooth, a mixer, a
# picture viewer, and where the screens are.
dnf -y install firefox
optional=(blueman loupe pavucontrol wdisplays)
dnf -y install --skip-unavailable "${optional[@]}"

# greetd on tty1, as its package sets it, with gtkgreet in labwc as the
# greeter. Only the command changes, so the greeter's user stays Fedora's.
config=/etc/greetd/config.toml
grep -q '^command = ' "${config}" || { echo "no command in ${config}:" >&2; cat "${config}" >&2; exit 1; }
sed -i 's|^command = .*|command = "/usr/libexec/pinniped-os/nanophoca-greeter"|' "${config}"
cat "${config}"
# What gtkgreet offers to start: the first is what a login gets.
echo /usr/libexec/nugdesk/nugdesk-session > /etc/greetd/environments

# NugDesk is the only session. labwc ships one of its own, without a desktop.
find /usr/share/wayland-sessions /usr/share/xsessions -name '*.desktop' ! -name nugdesk.desktop \
    -print -delete 2>/dev/null || true

# Programs that are parts of something else, and would only be clutter in the
# Apps menu.
apps=/usr/share/applications
for entry in mate-polkit blueman-adapters org.freedesktop.Xwayland footclient foot-server; do
    [[ -f "${apps}/${entry}.desktop" ]] || continue
    sed -i '/^NoDisplay=/d; /^\[Desktop Entry\]$/a NoDisplay=true' "${apps}/${entry}.desktop"
done

systemctl enable greetd.service
systemctl set-default graphical.target
