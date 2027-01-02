#!/usr/bin/env bash
# droidc overlay: fail the build if the image can't run under droidc.
set -euo pipefail

fail() { echo "droidc check failed: $*" >&2; exit 1; }

[[ ! -e /usr/bin/droidc ]] || fail "/usr/bin/droidc must stay free for Selkie's bind"
for tool in adb skopeo xdg-open dbus-daemon; do
    command -v "${tool}" >/dev/null || fail "${tool} is missing"
done
[[ -x /usr/libexec/pinniped-os/droidc-browser ]] || fail "droidc-browser is missing"
grep -q 'create user namespaces' /etc/profile.d/pinniped-droidc.sh \
    || fail "the login script doesn't explain why containers fail"

# Nothing runs useradd for Selkie's guest user, so its home needs seeding from
# /etc/skel, or non-login shells (Ptyxis) get no PS1, no /etc/profile.d and
# no Homebrew PATH (#347).
for f in .bashrc .bash_profile .bash_logout; do
    [[ -f /etc/skel/${f} ]] || fail "/etc/skel/${f} is missing, so the droidc user's home can't be seeded"
done
[[ -x /usr/libexec/pinniped-os/droidc-skel ]] || fail "droidc-skel is missing or not executable"
for f in .bashrc .bash_profile .bash_logout; do
    grep -Eq "^C[[:space:]]+%h/${f//./\\.}[[:space:]]+-[[:space:]]+-[[:space:]]+-[[:space:]]+-[[:space:]]+/etc/skel/${f//./\\.}\$" \
        /usr/share/user-tmpfiles.d/pinniped-skel.conf \
        || fail "pinniped-skel.conf doesn't copy ${f} into the user's home"
done
grep -q 'droidc-skel' /etc/profile.d/pinniped-droidc.sh \
    || fail "the droidc login script doesn't seed the home from /etc/skel"
skel_home=$(mktemp -d)
/usr/libexec/pinniped-os/droidc-skel "${skel_home}"
for f in .bashrc .bash_profile .bash_logout; do
    cmp -s "/etc/skel/${f}" "${skel_home}/${f}" || fail "droidc-skel didn't copy ${f} into an empty home"
done
echo 'mine' >"${skel_home}/.bashrc"
rm "${skel_home}/.bash_profile"
/usr/libexec/pinniped-os/droidc-skel "${skel_home}"
[[ "$(cat "${skel_home}/.bashrc")" == mine && ! -e "${skel_home}/.bash_profile" ]] \
    || fail "droidc-skel overwrote a home the user had already set up"
# Fedora's ~/.bashrc must reach /etc/bashrc, which sources /etc/profile.d in non-login shells.
grep -q '/etc/bashrc' /etc/skel/.bashrc || fail "/etc/skel/.bashrc doesn't source /etc/bashrc"
grep -q 'profile.d' /etc/bashrc || fail "/etc/bashrc doesn't source /etc/profile.d in non-login shells"

if [[ "${IMAGE_NAME}" == leopard ]]; then
    entry=/usr/share/wayland-sessions/pinniped-gamescope.desktop
    for line in 'X-Droidc-Renderer=wayland' \
        'X-Droidc-Exec=/usr/libexec/pinniped-os/gamescope-session --backend wayland -W {width} -H {height}' \
        'X-Droidc-FormFactors=tv;desktop'; do
        grep -Fxq "${line}" "${entry}" || fail "the gamescope session has no ${line}"
    done
    if grep -qs '^X-Droidc-' /usr/share/wayland-sessions/gnome*.desktop; then
        fail "Leopard's GNOME session must not be offered under droidc"
    fi
    for tool in gamescope steam vkcube pipewire wireplumber pipewire-pulse; do
        command -v "${tool}" >/dev/null || fail "${tool} is missing"
    done
    grep -q 'PINNIPED_GAMESCOPE_CLIENT' /usr/libexec/pinniped-os/gamescope-session \
        || fail "gamescope-session can't run a client other than Steam"
    compgen -G '/usr/share/vulkan/icd.d/lvp_icd.*.json' >/dev/null \
        || fail "lavapipe is missing: gamescope has no Vulkan device under Selkie"
elif rpm -q phosh >/dev/null 2>&1; then
    grep -qs '^DesktopNames=.*Phosh' /usr/share/wayland-sessions/*.desktop \
        || fail "no Phosh session entry"
    grep -qs '^X-Droidc-Exec=.*WLR_BACKENDS=wayland' /usr/share/wayland-sessions/*.desktop \
        || fail "Phosh session doesn't nest phoc in Selkie's compositor"
    [[ -f /etc/phosh/phoc.ini ]] || fail "the nested phoc configuration is missing"
    awk '
        /^[[:space:]]*\[/ {
            wl1 = ($0 ~ /^[[:space:]]*\[output:WL-1\][[:space:]]*$/)
        }
        wl1 && /^[[:space:]]*mode[[:space:]]*=/ { exit 1 }
    ' /etc/phosh/phoc.ini || fail "the nested phoc configuration fixes the WL-1 mode"
elif rpm -q gnome-shell >/dev/null 2>&1; then
    grep -qs '^X-Droidc-Renderer=screencast' /usr/share/wayland-sessions/gnome.desktop \
        || fail "GNOME session has no droidc keys"
    grep -qs '^X-Droidc-Services=.*pipewire-pulse' /usr/share/wayland-sessions/gnome.desktop \
        || fail "GNOME session doesn't start pipewire-pulse"
    if [[ "${IMAGE_NAME}" == ribbon ]]; then
        grep -qx 'X-Droidc-FormFactors=phone;tablet' /usr/share/wayland-sessions/gnome.desktop \
            || fail "GNOME Mobile isn't offered on phones"
    fi
    for tool in gst-launch-1.0 pw-link pipewire pipewire-pulse wireplumber; do
        command -v "${tool}" >/dev/null || fail "${tool} is missing (droidc's screencast bridge needs it)"
    done
    gst-inspect-1.0 pipewiresrc >/dev/null 2>&1 || fail "GStreamer has no pipewiresrc"
    ext=/usr/share/gnome-shell/extensions/pinniped-droidc-no-osk@pinniped-os
    [[ -f "${ext}/extension.js" && -f "${ext}/metadata.json" ]] || fail "the no-touch-keyboard extension is missing"
    grep -qx 'system-db:pinniped-droidc' /etc/dconf/profile/user || fail "the dconf profile doesn't read the droidc defaults"
    [[ -f /etc/dconf/db/pinniped-droidc ]] || fail "the droidc dconf database isn't compiled"
elif rpm -q kwin >/dev/null 2>&1; then
    entry=/usr/share/wayland-sessions/plasma.desktop start=startplasma-wayland form_factors='tablet;desktop'
    if [[ "${IMAGE_NAME}" == harp ]]; then
        entry=/usr/share/wayland-sessions/plasma-mobile.desktop start=startplasmamobile form_factors='phone;tablet'
    elif [[ "${IMAGE_NAME}" == elephant ]]; then
        entry=/usr/share/wayland-sessions/plasma-bigscreen-wayland.desktop start=plasma-bigscreen-wayland form_factors='tv'
    fi
    for line in 'X-Droidc-Renderer=wayland' "X-Droidc-Exec=${start}" "X-Droidc-FormFactors=${form_factors}"; do
        grep -Fxq "${line}" "${entry}" || fail "the Plasma session has no ${line}"
    done
    for tool in "${start}" kwin_wayland plasmashell Xwayland; do
        command -v "${tool}" >/dev/null || fail "${tool} is missing"
    done
    # Read as Plasma does, without anyone's own settings.
    plasma_default() {
        [[ "$(env XDG_CONFIG_HOME=/nonexistent XDG_CONFIG_DIRS=/etc/xdg kreadconfig6 "${@:2}")" == "$1" ]] \
            || fail "Plasma's default for ${*:2} must be $1"
    }
    plasma_default false --file kscreenlockerrc --group Daemon --key Autolock
    plasma_default false --file kscreenlockerrc --group Daemon --key LockOnResume
    for profile in AC Battery LowBattery; do
        plasma_default false --file powerdevilrc --group "${profile}" --group Display --key TurnOffDisplayWhenIdle
        plasma_default 0 --file powerdevilrc --group "${profile}" --group SuspendAndShutdown --key AutoSuspendAction
    done
    plasma_default 0 --file kdeglobals --group KDE --key AnimationDurationFactor
    if [[ "${IMAGE_NAME}" == elephant ]]; then
        [[ -f /usr/lib64/qt6/plugins/kf6/kded/kded_plasma_welcome.so ]] \
            || fail "Plasma's welcome module moved, so turning it off may do nothing"
        plasma_default false --file kded5rc --group Module-kded_plasma_welcome --key autoload
    fi
    [[ "$(readlink /etc/systemd/user/plasma-polkit-agent.service)" == /dev/null ]] \
        || fail "Plasma's polkit agent isn't masked"
elif rpm -q luna-surfacemanager >/dev/null 2>&1; then
    entry=/usr/share/wayland-sessions/caspian.desktop
    session=/usr/libexec/pinniped-os/caspian-droidc-session
    for line in 'DesktopNames=LuneOS' 'X-Droidc-Renderer=wayland' \
        "X-Droidc-Exec=${session} {width} {height} {scale}" 'X-Droidc-FormFactors=phone;tablet'; do
        grep -Fxq "${line}" "${entry}" || fail "the Caspian session has no ${line}"
    done
    for tool in "${session}" /usr/libexec/pinniped-os/caspian-env /usr/libexec/pinniped-os/caspian-nest \
        /usr/bin/surface-manager.sh /usr/bin/surface-manager /usr/bin/ls-hubd; do
        [[ -x "${tool}" ]] || fail "${tool} is missing"
    done
    # The session is user units: no system unit runs under droidc.
    units=/usr/lib/systemd/user
    target="${units}/caspian-session.target"
    [[ -f "${target}" ]] || fail "caspian-session.target is missing"
    # shellcheck disable=SC2013  # unit names have no spaces
    for unit in $(sed -n 's/^Wants=//p' "${target}"); do
        [[ -f "${units}/${unit}" ]] || fail "caspian-session.target wants ${unit}, which is not a user unit"
        # droidc's stand-in for systemd --user (--systemd=off) expands no
        # specifier in a path before droidc-dev/droidc#386, and it and the
        # guest's one user can't do what these ask for.
        if grep -En '^(EnvironmentFile|ExecStart|ExecStartPre|WorkingDirectory)=.*%[a-zA-Z]' "${units}/${unit}"; then
            fail "${unit} has a specifier in a path or command line"
        fi
        if grep -En '^(User|Group|Nice|OOMScoreAdjust|StateDirectory|RuntimeDirectory)=' "${units}/${unit}"; then
            fail "${unit} asks for what a user unit under droidc can't have"
        fi
    done
    grep -qw surface-manager-daemon.service "${target}" || fail "the session doesn't start the compositor"
    grep -qw ls-hubd.service "${target}" || fail "the session doesn't start the webOS bus hub"
    for unit in ls-hubd db8-maindb settings-service luna-appmanager; do
        grep -q "^ExecStart=/usr/libexec/pinniped-os/caspian-env /" "${units}/${unit}.service" \
            || fail "${unit}.service doesn't start with the session's settings"
    done
    # Every unit gets the desktop's name, which a user unit doesn't take from
    # the session (factory#417). Run the session with no user manager to start
    # the units with, then read what it left for them.
    (
        stub=$(mktemp -d)
        printf '#!/bin/sh\nexit 1\n' > "${stub}/systemctl"
        chmod 0755 "${stub}/systemctl"
        rm -rf /tmp/luna-session
        env -u XDG_CURRENT_DESKTOP -u XDG_SESSION_DESKTOP PATH="${stub}:${PATH}" \
            XDG_RUNTIME_DIR="${stub}" "${session}" 1080 2340 2.625 || true
        for name in XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP; do
            value=$(env -u "${name}" /usr/libexec/pinniped-os/caspian-env printenv "${name}" || true)
            [[ "${value}" == LuneOS ]] || fail "the session's units get ${name}=${value:-unset}, want LuneOS"
        done
        rm -rf "${stub}" /tmp/luna-session
    )
    # The compositor draws in Selkie's window and takes its size from it.
    grep -Eq "^(export )?WEBOS_COMPOSITOR_PLATFORM=\"?wayland\"?$" /etc/surface-manager.d/product.env \
        || fail "the compositor isn't set to draw in another compositor"
    grep -q 'CASPIAN_GEOMETRY' /etc/surface-manager.d/product.env \
        || fail "the compositor doesn't take its size from the session"
    grep -q 'resized by the host compositor' /usr/lib64/libWebOSCoreCompositor.so.* \
        || fail "luna-surfacemanager doesn't follow the host window's size (needs 2.0.0^20261124git57fc6e4-5)"
    # The databases run as the guest's user, which owns /etc too (db8 -2).
    grep -q geteuid /usr/lib64/libmojodb.so.3 \
        || fail "db8 only trusts root's system files, so SettingsService can't load its defaults"
fi

# Read the effective defaults without a user database or a session bus.
grep -qx 'system-db:pinniped-droidc' /etc/dconf/profile/user || fail "the dconf profile doesn't read the droidc defaults"
[[ -f /etc/dconf/db/pinniped-droidc ]] || fail "the droidc dconf database isn't compiled"
config=$(mktemp -d)
trap 'rm -rf "${config}" "${skel_home}"' EXIT
[[ "$(env GSETTINGS_BACKEND=dconf DCONF_PROFILE=user XDG_CONFIG_HOME="${config}" \
    gsettings get org.gnome.desktop.screensaver lock-enabled)" == false ]] \
    || fail "lock-enabled must default to false (the guest has no unlock password)"
[[ "$(env GSETTINGS_BACKEND=dconf DCONF_PROFILE=user XDG_CONFIG_HOME="${config}" \
    gsettings get org.gnome.desktop.session idle-delay)" == 'uint32 0' ]] \
    || fail "idle-delay must default to zero (Android owns screen-off)"

# Software rendering (#49): Harbor's desktop renders on llvmpipe, so animations default to off.
if rpm -q gnome-shell >/dev/null 2>&1; then
    [[ "$(env GSETTINGS_BACKEND=dconf DCONF_PROFILE=user XDG_CONFIG_HOME="${config}" \
        gsettings get org.gnome.desktop.interface enable-animations)" == false ]] \
        || fail "enable-animations must default to false (the desktop renders on llvmpipe)"
fi

if rpm -q phosh >/dev/null 2>&1; then
    favorites=$(env GSETTINGS_BACKEND=dconf DCONF_PROFILE=user XDG_CONFIG_HOME="${config}" \
        gsettings get sm.puri.phosh favorites) || fail "cannot read Phosh favorites"
    python3 - "${favorites}" <<'PY' || fail "Phosh favorites must resolve to installed desktop files"
import ast
import pathlib
import sys

favorites = ast.literal_eval(sys.argv[1])
if not isinstance(favorites, list) or not favorites:
    sys.exit("Phosh favorites must be a non-empty list")
for favorite in favorites:
    if not isinstance(favorite, str) or "/" in favorite or not favorite.endswith(".desktop"):
        sys.exit(f"Invalid Phosh favorite: {favorite!r}")
    if not (pathlib.Path("/usr/share/applications") / favorite).is_file():
        sys.exit(f"Missing Phosh favorite: {favorite}")
PY
fi

# No systemd here, so the first login adds Flathub as a user remote.
grep -q 'remote-add --user' /etc/profile.d/pinniped-droidc.sh \
    || fail "the droidc login script doesn't add Flathub"

if [[ "${IMAGE_NAME}" == hooded ]]; then
    [[ "${DROIDC_SESSION_COMPAT:-none}" == phosh ]] \
        || fail "Hooded needs the Phosh session label compatibility shim"
    dropin=/etc/systemd/user/mobi.phosh.Shell.service.d/10-droidc-unlocked.conf
    [[ -f /usr/lib/systemd/user/mobi.phosh.Shell.service ]] \
        || fail "the Phosh shell service is missing"
    [[ -f "${dropin}" ]] || fail "the Phosh unlocked-start drop-in is missing"
    for line in '[Service]' 'ExecStart=' 'ExecStart=/usr/libexec/phosh --unlocked'; do
        grep -Fxq "${line}" "${dropin}" \
            || fail "the Phosh shell service must start unlocked (the guest has no unlock password)"
    done
    /usr/libexec/phosh --help | grep -q -- '--unlocked' \
        || fail "Phosh no longer supports --unlocked"
fi

echo "droidc checks passed"
