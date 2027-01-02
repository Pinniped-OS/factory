#!/usr/bin/env bash
# Weddell: Lomiri, the convergent phone, tablet and desktop shell that Ubuntu
# Touch uses, on Debian (factory#179). debian/build.sh runs this after the
# parts every Debian image shares.
#
# Lomiri leaves forky's archive on 10 January 2027, so images.toml pins
# Weddell to the snapshot.debian.org date Kepler chose. A missing or replaced
# lomiri has to stop the build, not shrink the image.
set -euo pipefail

want=0.6.2-3
: "${APT_SNAPSHOT:?Weddell installs only from a pinned snapshot (images.toml apt_snapshot)}"

policy="$(apt-cache policy lomiri)"
echo "${policy}"
candidate="$(awk '/Candidate:/ {print $2}' <<< "${policy}")"
if [[ "${candidate}" != "${want}" ]]; then
    echo "lomiri's candidate is '${candidate:-none}', want ${want}" >&2
    exit 1
fi
if ! grep -q "snapshot.debian.org/archive/debian/${APT_SNAPSHOT} " <<< "${policy}"; then
    echo "lomiri doesn't come from the ${APT_SNAPSHOT} snapshot" >&2
    exit 1
fi

# By name: the desktop task only recommends these, and a recommendation that
# can't be met is dropped without an error.
lomiri=(lomiri lomiri-greeter lomiri-desktop-session lomiri-desktop)

# What those recommend and a phone or laptop needs: Mir's drivers for real
# displays, the on-screen keyboard with its layouts (it crashes in a loop
# without at least one) and the Qt 6 Wayland plugins its server draws with
# (only recommended, and it aborts without xdg-shell), sound, networking and
# the core apps. Every glibc locale too: the first-run wizard offers only the
# languages `locale -a` lists, and with Debian's lone C.utf8 its list is
# empty and its Next button never enables, so nobody gets past it.
extra=(
    locales-all
    lomiri-polkit-agent
    mir-platform-graphics-gbm-kms
    mir-platform-rendering-egl-generic
    mir-platform-input-evdev10
    libgl1-mesa-dri
    lomiri-keyboard
    qt6-wayland
    lomiri-keyboard-dutch
    lomiri-keyboard-emoji
    lomiri-keyboard-english
    lomiri-keyboard-french
    lomiri-keyboard-german
    lomiri-keyboard-italian
    lomiri-keyboard-portuguese
    lomiri-keyboard-russian
    lomiri-keyboard-spanish
    lomiri-keyboard-swedish
    pipewire-pulse
    wireplumber
    rtkit
    network-manager
    modemmanager
    bluez
    upower
    iio-sensor-proxy
    polkitd
    libpam-systemd
    dbus-user-session
    xwayland
    fonts-noto-core
    fonts-noto-color-emoji
    lomiri-calculator-app
    lomiri-calendar-app
    lomiri-camera-app
    lomiri-clock-app
    lomiri-docviewer-app
    # The document viewer brings LibreOffice, with only its X11 backend, and
    # Lomiri offers no X display, so it can't open a window (factory#372).
    # On Wayland it picks its GTK backend by itself; it would try the X11 one
    # before its Qt one. GTK is in the image already.
    libreoffice-gtk3
    lomiri-filemanager-app
    lomiri-gallery-app
    lomiri-mediaplayer-app
    lomiri-music-app
    lomiri-terminal-app
    lomiri-weather-app
    morph-browser
    # The terminal and the browser import it, but Debian's packages don't
    # depend on it, and without it neither opens a window (factory#402).
    qml6-module-qt5compat-graphicaleffects
    # Qt's SQLite driver, which Debian only suggests: the browser keeps its
    # data in SQLite, and so does Qt's LocalStorage module.
    libqt6sql6-sqlite
)
apt-get install -y --no-install-recommends "${lomiri[@]}" "${extra[@]}"

for package in "${lomiri[@]}"; do
    version="$(dpkg-query -W -f='${Version}' "${package}")"
    echo "${package} ${version}"
    case "${package}" in
        lomiri | lomiri-greeter) [[ "${version}" == "${want}" ]] ;;
        *) [[ -n "${version}" ]] ;;
    esac
done

# Weddell's own qtmir (qtmir/build.sh), over Debian's: it follows a window
# that changes size, and draws on displays without hardware GL.
apt-get install -y --no-install-recommends /pkgs/qtmir/*.deb
[[ "$(dpkg-query -W -f='${Version}' qtmir)" == *+pinniped2 ]]

# The keyboard's server is a Qt 6 Wayland client of Lomiri: without this
# plugin it aborts at start, over and over (factory#179).
if ! find /usr/lib -path '*/qt6/plugins/wayland-shell-integration/*xdg-shell*.so' | grep -q .; then
    echo "Qt 6 has no xdg-shell integration plugin; the on-screen keyboard can't start" >&2
    find /usr/lib -path '*/qt6/plugins/wayland*' >&2 || true
    apt-cache search --names-only 'qt6.*wayland|wayland.*qt6' >&2 || true
    exit 1
fi

# LibreOffice's GTK backend, where LibreOffice looks for it (factory#372).
if [[ ! -e /usr/lib/libreoffice/program/libvclplug_gtk3lo.so ]]; then
    echo "LibreOffice has no GTK backend, so it can't open on Wayland" >&2
    find /usr/lib/libreoffice/program -name 'libvclplug_*' >&2 || true
    exit 1
fi

# NetworkManager, which Lomiri's network indicator talks to, has the wired
# ports as well as Wi-Fi, so systemd-networkd stays off.
rm -f /usr/lib/systemd/network/80-pinniped-wired.network
systemctl disable systemd-networkd.service systemd-networkd.socket
systemctl enable NetworkManager.service

# The login screen is Lomiri's own, under LightDM.
systemctl set-default graphical.target
ln -sf /usr/lib/systemd/system/lightdm.service /etc/systemd/system/display-manager.service
[[ "$(readlink -f /etc/systemd/system/display-manager.service)" == */lightdm.service ]]
lightdm --show-config 2>&1 | tee /tmp/lightdm.conf
grep -q 'greeter-session=lomiri-greeter' /tmp/lightdm.conf
grep -q 'user-session=lomiri' /tmp/lightdm.conf
test -f /usr/share/wayland-sessions/lomiri.desktop

# The wizard always offers en_US and en_CA; the others are a sample of the
# languages Lomiri is translated into and Android users run.
# Listed once, not piped, as in build_files/checks.sh.
locales="$(locale -a)"
for loc in en_US.utf8 en_CA.utf8 de_DE.utf8 es_ES.utf8 ja_JP.utf8 pt_BR.utf8 zh_CN.utf8; do
    if ! grep -qx "${loc}" <<< "${locales}"; then
        echo "locale ${loc} is missing; the first-run wizard's language list would be short or empty" >&2
        exit 1
    fi
done
echo "Locales: $(locale -a | wc -l)"

# Debian's base image has no locale set, and Qt wants UTF-8.
echo 'LANG=C.UTF-8' > /etc/default/locale
