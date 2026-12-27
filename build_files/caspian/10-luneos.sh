#!/usr/bin/env bash
# Caspian: the LuneOS card shell, the open webOS interface, for phones and
# tablets (factory#101).
#
# Fedora ships none of it. The shell (luna-next-cardshell), its compositor
# (luna-surfacemanager) and the webOS services under them are
# Pinniped-OS/packages' RPMs, installed from the repository that the
# Containerfile mounts (docs/packages.md). This copies LuneOS's shell-only
# image (luneui-example-image in meta-webos-ports): no web runtime, so no web
# apps.
set -euo pipefail

# shellcheck source=build_files/pinniped-packages.sh
source "${CTX}/build_files/pinniped-packages.sh"

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support

# The shell, the compositor and what the shell needs on the bus before it
# shows anything. luna-appmanager's boot manager holds the shell at a blank
# screen until the compositor and the web app manager have registered.
# webappmanager-stub registers the web app manager's name and runs nothing;
# sam lists and launches the installed apps. nyx-modules is what sleepd, the
# battery service and the display manager reach the hardware through;
# nothing requires it, and sleepd aborts without it.
pinniped_dnf -y install \
    luna-next-cardshell \
    luneos-components \
    luna-surfacemanager \
    luna-surfacemanager-conf \
    luna-service2 \
    luna-service2-security-conf \
    luna-appmanager \
    luna-sysmgr-conf \
    sam \
    webappmanager-stub \
    luna-sysservice \
    luna-displaymanager \
    luna-authmanager \
    com.webos.service.battery \
    sleepd \
    db8 \
    configurator \
    configd \
    settingsservice \
    settingsservice-conf \
    nyx-modules \
    nyx-utils

# Network and phone. The shell's Wi-Fi and signal indicators talk to ConnMan
# and oFono (libconnman-qt, libqofono), so Caspian runs those and not
# NetworkManager and ModemManager. ConnMan is packages' RPM: Fedora retired
# it. oFono is Fedora's. webos-telephonyd answers the shell's SIM, signal
# and mobile data questions (com.palm.telephony, com.palm.wan) from the two.
pinniped_dnf -y install \
    connman \
    libconnman-qt6-declarative \
    libqofono-qt6-declarative \
    ofono \
    webos-telephonyd

# The wallpaper. The shell's default preference (luna-init) names
# /usr/share/wallpapers/LuneOS.jpg, LuneOS's own picture, which is not
# packaged; without a file there the card view is black. Point that path at
# Pinniped's portrait wallpaper. Qt reads the format from the file, not the
# name.
pinniped_dnf -y install pinniped-backgrounds
wallpaper=/usr/share/backgrounds/pinniped/kelp-forest-night-portrait.png
[[ -f "${wallpaper}" ]] || { echo "pinniped-backgrounds has no ${wallpaper}" >&2; exit 1; }
[[ ! -e /usr/share/wallpapers/LuneOS.jpg ]] || { echo "LuneOS.jpg is packaged now; drop this link" >&2; exit 1; }
ln -s "${wallpaper}" /usr/share/wallpapers/LuneOS.jpg

# Software rendering for a display with no GPU driver (a VM, a new board).
dnf -y install mesa-dri-drivers

# The shell is the only session, started by systemd on tty1; there is no
# login screen and no display manager to pick another.
systemctl enable \
    ls-hubd.service \
    configd.service \
    db8.service \
    configurator-db8.service \
    settings-service.service \
    luna-sysservice.service \
    luna-displaymanager.service \
    luna-authmanager.service \
    com.webos.service.battery.service \
    sleepd.service \
    webappmanager-stub.service \
    sam.service \
    luna-appmanager.service \
    surface-manager.service
systemctl set-default graphical.target

# sleepd suspends through systemd; this is the sleep.conf its package ships
# for an image to switch on.
install -D -m 0644 /usr/share/doc/sleepd/10-sleepd.conf \
    /usr/lib/systemd/sleep.conf.d/10-sleepd.conf

# One connection manager. Both would configure the same interfaces, and
# ConnMan's DNS proxy takes 127.0.0.1:53; /etc/resolv.conf points at it
# (tmpfiles.d/00-pinniped-caspian.conf), so systemd-resolved is off too.
systemctl enable connman.service ofono.service webos-telephonyd.service
systemctl mask NetworkManager.service NetworkManager-wait-online.service \
    NetworkManager-dispatcher.service systemd-resolved.service
if rpm -q ModemManager >/dev/null 2>&1; then
    systemctl mask ModemManager.service
fi

# ConnMan runs unconfined, so the resolv.conf it writes in /run/connman would
# be var_run_t, which confined services (chronyd is one) may not read: with
# SELinux enforcing they would have no DNS. Labelled net_conf_t, like
# NetworkManager's and systemd-resolved's own, they can. systemd-tmpfiles
# makes the directory with this label and ConnMan's files inherit it.
semanage fcontext -a -t net_conf_t '/run/connman(/.*)?'
