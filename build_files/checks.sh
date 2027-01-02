#!/usr/bin/env bash
# Last step of every build: check shared requirements and image-specific ones.
set -euo pipefail

fail() { echo "check failed: $*" >&2; exit 1; }

[[ -x /usr/share/homebrew/.linuxbrew/Homebrew/bin/brew ]] || fail "no Homebrew seed"
[[ -L /usr/share/homebrew/.linuxbrew/bin/brew ]] || fail "no brew link in the Homebrew seed"
[[ -x /usr/libexec/pinniped-os/brew-setup ]] || fail "no brew-setup"
# What would make the seed, or the dnf history, differ between two builds.
brew_git=/usr/share/homebrew/.linuxbrew/Homebrew/.git
packs=("${brew_git}"/objects/pack/*.pack)
[[ ${#packs[@]} == 1 && -f "${packs[0]}" ]] || fail "the Homebrew seed should have exactly one git pack"
for path in logs FETCH_HEAD objects/info/commit-graph objects/info/commit-graphs; do
    [[ ! -e "${brew_git}/${path}" ]] || fail "the Homebrew seed has .git/${path}"
done
history=/usr/lib/sysimage/libdnf5/transaction_history.sqlite
[[ -f "${history}" ]] || fail "no dnf history database, so dnf history would fail"
[[ ! -e "${history}-wal" && ! -e "${history}-shm" ]] || fail "the dnf history wasn't reset"
# Secrets and IDs of the build machine, which every install would share.
[[ -f /etc/machine-id && ! -s /etc/machine-id ]] || fail "/etc/machine-id should be there and empty"
for path in /var/lib/systemd/random-seed /var/lib/dbus/machine-id /etc/brlapi.key; do
    [[ ! -e "${path}" ]] || fail "the build left ${path}"
done
if rpm -q brlapi > /dev/null; then
    systemctl is-enabled --quiet pinniped-brlapi-key.service || fail "nothing makes /etc/brlapi.key at boot"
fi
systemctl is-enabled --quiet pinniped-brew-setup.service || fail "pinniped-brew-setup.service is not enabled"
command -v flatpak >/dev/null || fail "flatpak is missing from the shared base"
[[ -r /usr/share/flatpak/remotes.d/flathub.flatpakrepo ]] || fail "no Flathub remote file"
[[ -x /usr/libexec/pinniped-os/flathub-setup ]] || fail "no flathub-setup"
systemctl is-enabled --quiet pinniped-flathub-setup.service || fail "pinniped-flathub-setup.service is not enabled"

# Once images are signed, the image must check their signatures in a way
# bootc switch --enforce-container-sigpolicy accepts.
if [[ -f "${CTX:-/ctx}/keys/cosign.pub" ]]; then
    python3 "${CTX:-/ctx}/build_files/check-signing.py"
    cmp -s "${CTX:-/ctx}/keys/cosign.pub" /etc/pki/containers/pinniped-os.pub \
        || fail "/etc/pki/containers/pinniped-os.pub is not keys/cosign.pub"
fi

# After a bootc rollback, automatic updates must not stage the image the
# user rolled back from (#235, docs/updates.md).
guard=/usr/libexec/pinniped-os/update-guard
[[ -x "${guard}" ]] || fail "no ${guard}"
python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "${guard}" \
    || fail "${guard} is not valid Python"
command -v skopeo >/dev/null || fail "skopeo is missing; ${guard} asks the registry with it"
systemctl is-enabled --quiet pinniped-update-guard.service \
    || fail "pinniped-update-guard.service is not enabled"
grep -qx "ExecCondition=${guard} check" \
    /usr/lib/systemd/system/bootc-fetch-apply-updates.service.d/20-pinniped-rollback-pause.conf \
    || fail "bootc-fetch-apply-updates.service does not run ${guard} check as its ExecCondition"

# A staged update is announced: login message and desktop notification
# (#234, docs/updates.md).
notify=/usr/libexec/pinniped-os/update-notify
[[ -x "${notify}" ]] || fail "no ${notify}"
python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "${notify}" \
    || fail "${notify} is not valid Python"
command -v notify-send >/dev/null || fail "notify-send is missing; ${notify} notifies with it"
systemctl is-enabled --quiet pinniped-update-staged.path \
    || fail "pinniped-update-staged.path is not enabled"
for unit in pinniped-update-notify.path pinniped-update-notify.service; do
    systemctl --global is-enabled --quiet "${unit}" || fail "user unit ${unit} is not enabled"
done
grep -qx "ExecStartPost=-/usr/bin/systemctl start --no-block pinniped-update-staged.service" \
    /usr/lib/systemd/system/bootc-fetch-apply-updates.service.d/30-pinniped-staged-notice.conf \
    || fail "bootc-fetch-apply-updates.service does not record the staged update"

# The fastfetch preset shows the Pinniped mark (#238). fastfetch is in the shared
# package list; these are the files it reads.
preset=/usr/share/fastfetch/presets/pinniped.jsonc
logo=/usr/share/pinniped-os/fastfetch-logo.txt
command -v fastfetch >/dev/null || fail "fastfetch is missing from the shared base"
[[ -r "${preset}" ]] || fail "no ${preset}"
[[ -r "${logo}" ]] || fail "no ${logo}"
grep -q "\"source\": \"${logo}\"" "${preset}" || fail "${preset} does not use ${logo}"
[[ "$(readlink -f /etc/xdg/fastfetch/config.jsonc)" == "${preset}" ]] \
    || fail "/etc/xdg/fastfetch/config.jsonc is not the Pinniped preset"
grep -q '^PRETTY_NAME="Pinniped OS ' /usr/lib/os-release || fail "PRETTY_NAME does not start with Pinniped OS"

for tool in fd file gcc gh git jq make node npm python3 rg ssh unzip zstd; do
    command -v "${tool}" >/dev/null || fail "${tool} is missing from the shared base"
done

for path in /usr/bin/claude /usr/bin/claude-tester /usr/lib/node_modules/@anthropic-ai; do
    [[ ! -e "${path}" ]] || fail "${path} must not ship in the image"
done

# A few of the languages Android users run, as a sample of glibc-all-langpacks.
for loc in de_DE.utf8 es_ES.utf8 ja_JP.utf8 pt_BR.utf8 zh_CN.utf8; do
    locale -a | grep -qx "${loc}" || fail "locale ${loc} is missing"
done

if [[ "${IMAGE_NAME}" =~ ^(harbor|hooded|ribbon|acrophoca|enaliarctos)$ ]]; then
    systemctl is-enabled --quiet bootc-fetch-apply-updates.timer \
        || fail "bootc-fetch-apply-updates.timer is not enabled"
    rpm -q bazaar >/dev/null || fail "bazaar is not installed"
    [[ ! -e /etc/yum.repos.d/pinniped-bazaar.repo ]] || fail "the Bazaar Copr repo file was left in the image"
    python3 "${CTX:-/ctx}/build_files/check-gtk-desktop.py" "${IMAGE_NAME}"
fi

if [[ "${IMAGE_NAME}" == hooded ]]; then
    python3 "${CTX:-/ctx}/build_files/check-wallpapers.py"
    [[ "$(readlink -f /etc/systemd/system/display-manager.service)" == /usr/lib/systemd/system/phrog.service ]] \
        || fail "display-manager.service does not resolve to phrog.service"
    for service in gdm.service greetd.service; do
        if systemctl is-enabled --quiet "${service}"; then
            fail "${service} must not be enabled"
        fi
    done
    # greetd takes tty1. A console started there too holds the display, and
    # phoc fails with "Device or resource busy". Fedora enables kmsconvt@tty1
    # by preset, so phrog.service must replace it and any other console enabled
    # on that VT.
    phrog_unit="$(systemctl cat phrog.service)" || fail "systemctl cat phrog.service failed"
    consoles="$(find /etc/systemd/system /usr/lib/systemd/system \
        -path '*.wants/*@tty1.service' -printf '%f\n')"
    for unit in kmsconvt@tty1.service ${consoles}; do
        for key in Conflicts After; do
            grep -qE "^${key}=(.*[[:space:]])?${unit}([[:space:]]|$)" <<< "${phrog_unit}" \
                || fail "phrog.service lacks ${key}=${unit}, which would share tty1 with it"
        done
    done
    for pkg in gdm gnome-shell; do
        if rpm -q "${pkg}" >/dev/null 2>&1; then
            echo "Installed packages requiring ${pkg}:" >&2
            rpm -q --whatrequires "${pkg}" >&2 || true
            fail "${pkg} must not be installed"
        fi
    done
    python3 - <<'PY' || fail "phrog service, greetd config, or desktop entry is invalid"
import configparser
from pathlib import Path
import shlex
import sys
import tomllib

try:
    unit = configparser.ConfigParser(interpolation=None, strict=False)
    with open("/usr/lib/systemd/system/phrog.service") as f:
        unit.read_file(f)
    command = shlex.split(unit["Service"]["ExecStart"])
    if Path(command[0]).name != "greetd":
        raise ValueError("phrog.service must start greetd")
    configs = [
        arg.removeprefix("--config=")
        for arg in command[1:]
        if arg.startswith("--config=")
    ]
    for i, arg in enumerate(command[1:], 1):
        if arg == "--config" and i + 1 < len(command):
            configs.append(command[i + 1])
    if len(configs) != 1:
        raise ValueError("phrog.service must specify one greetd config")
    with open(configs[0], "rb") as f:
        config = tomllib.load(f)
    if config["terminal"]["vt"] != 1:
        raise ValueError("greetd must use tty1, the VT phrog.service takes from the console")
    greeter = shlex.split(config["default_session"]["command"])
    if not greeter or Path(greeter[0]).name != "phrog-greetd-session":
        raise ValueError("greetd must start phrog-greetd-session")
    desktop = configparser.ConfigParser(interpolation=None)
    with open("/usr/share/applications/mobi.phosh.Phrog.desktop") as f:
        desktop.read_file(f)
    if not desktop.getboolean("Desktop Entry", "NoDisplay", fallback=False):
        raise ValueError("phrog must be hidden from the app grid")
except (OSError, KeyError, ValueError, IndexError, configparser.Error) as e:
    print(f"check failed: {e}", file=sys.stderr)
    raise SystemExit(1)
PY
    sessions=$(find /usr/share/wayland-sessions /usr/share/xsessions -name '*.desktop' 2>/dev/null || true)
    [[ "${sessions}" == /usr/share/wayland-sessions/phosh.desktop ]] \
        || fail "Phosh must be the only session, found: ${sessions:-none}"
    config=/etc/xdg-desktop-portal/phosh-portals.conf
    portals=/usr/share/xdg-desktop-portal/portals
    [[ -r "${config}" ]] || fail "missing ${config}"

    backends="$(awk '
        /^[[:space:]]*\[/ { preferred = ($0 ~ /^[[:space:]]*\[preferred\][[:space:]]*$/) }
        preferred && /^[[:space:]]*[^#;[:space:]=][^=]*=/ {
            sub(/^[^=]*=/, "")
            count = split($0, names, ";")
            for (i = 1; i <= count; i++) {
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", names[i])
                if (names[i] != "") print names[i]
            }
        }
    ' "${config}")" || fail "could not read portal preferences from ${config}"
    [[ -n "${backends}" ]] || fail "no preferred portal backends in ${config}"
    while IFS= read -r backend; do
        # Fedora does not package phrosh or phosh; the default falls back to gtk.
        case "${backend}" in phrosh|phosh) continue ;; esac
        [[ -f "${portals}/${backend}.portal" ]] \
            || fail "${config} names ${backend}, but ${portals}/${backend}.portal is missing"
    done <<< "${backends}"
fi

# The retro seals: a theme of their own, one Wayland session, and greetd with
# our login window (build_files/retro-greeter.sh).
if [[ "${IMAGE_NAME}" =~ ^(acrophoca|enaliarctos)$ ]]; then
    python3 "${CTX:-/ctx}/build_files/check-retro-theme.py" "${IMAGE_NAME^}"
    session=/usr/share/wayland-sessions/enaliarctos.desktop
    [[ "${IMAGE_NAME}" == enaliarctos ]] || session=/usr/share/wayland-sessions/xfce-wayland.desktop
    sessions=$(find /usr/share/wayland-sessions /usr/share/xsessions -name '*.desktop' 2>/dev/null || true)
    [[ "${sessions}" == "${session}" ]] || fail "${session} must be the only session, found: ${sessions:-none}"
    for service in gdm.service lightdm.service sddm.service; do
        ! systemctl is-enabled --quiet "${service}" 2>/dev/null || fail "${service} must not be enabled"
    done
    [[ "$(systemctl get-default)" == graphical.target ]] || fail "the default target is not graphical.target"
    # Under droidc there is no login screen: Selkie starts the session.
    if [[ "${IMAGE_PLATFORM:-}" != droidc ]]; then
        [[ "$(readlink -f /etc/systemd/system/display-manager.service)" == /usr/lib/systemd/system/greetd.service ]] \
            || fail "display-manager.service does not resolve to greetd.service"
        greetd_unit="$(systemctl cat greetd.service)" || fail "systemctl cat greetd.service failed"
        consoles="$(find /etc/systemd/system /usr/lib/systemd/system \
            -path '*.wants/*@tty1.service' -printf '%f\n')"
        for unit in kmsconvt@tty1.service ${consoles}; do
            for key in Conflicts After; do
                grep -qE "^${key}=(.*[[:space:]])?${unit}([[:space:]]|$)" <<< "${greetd_unit}" \
                    || fail "greetd.service lacks ${key}=${unit}, which would share tty1 with it"
            done
        done
    fi
    for program in labwc swaybg Xwayland thunar wpctl gtklock dbus-update-activation-environment; do
        command -v "${program}" > /dev/null || fail "${program} is missing"
    done
fi
if [[ "${IMAGE_NAME}" == acrophoca ]]; then
    for program in startxfce4 xfce4-panel xfdesktop; do
        command -v "${program}" > /dev/null || fail "${program} is missing"
    done
    # Under droidc Android locks the screen (build_files/acrophoca/droidc).
    lock="gtklock --daemonize"
    [[ "${IMAGE_PLATFORM:-}" != droidc ]] || lock=/usr/bin/true
    grep -q "name=\"LockCommand\" type=\"string\" value=\"${lock}\"" \
        /etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml || fail "Xfce's lock command isn't ${lock}"
    # Without it, xfdesktop has no Wayland support and exits at once.
    rpm -q --requires xfdesktop | grep -q '^libgtk-layer-shell\.so' || fail "xfdesktop isn't built for Wayland"
fi
if [[ "${IMAGE_NAME}" == enaliarctos ]]; then
    for program in wlmaker wlmtool waybar xfce4-appfinder xfce4-terminal mousepad pavucontrol nm-connection-editor brightnessctl; do
        command -v "${program}" > /dev/null || fail "${program} is missing"
    done
    # wlmaker starts with its own defaults, and says so only in its log, when
    # it can't read one of these.
    python3 "${CTX:-/ctx}/build_files/check-wlmaker.py"
fi

# Fedora's plasma-nm crashes Plasma Mobile's shell on a Wi-Fi connection with
# no profile, which is all droidc has (#393, build_files/harp/plasma-nm).
if [[ "${IMAGE_NAME}" == harp ]]; then
    [[ "$(rpm -q --qf '%{RELEASE}' plasma-nm)" == *.pinniped1 ]] || fail "plasma-nm isn't Harp's rebuild"
    owner=$(rpm -qf --qf '%{RELEASE}' /usr/lib64/libplasmanm_internal.so) || fail "libplasmanm_internal.so is missing"
    [[ "${owner}" == *.pinniped1 ]] || fail "libplasmanm_internal.so isn't from Harp's rebuild"
fi

if [[ "${IMAGE_NAME}" == caspian ]]; then
    # The shell and what it waits for on the bus. Without the boot manager
    # (luna-appmanager), the compositor's name or the web app manager's the
    # screen stays blank, and nothing in the build says so.
    for unit in ls-hubd configd luna-appmanager webappmanager-stub sam surface-manager \
        luna-sysservice settings-service sleepd connman ofono webos-telephonyd; do
        systemctl is-enabled --quiet "${unit}.service" || fail "${unit}.service is not enabled"
    done
    [[ "$(systemctl get-default)" == graphical.target ]] || fail "the default target is not graphical.target"
    for unit in NetworkManager systemd-resolved; do
        [[ "$(systemctl is-enabled "${unit}.service" 2>/dev/null || true)" == masked ]] \
            || fail "${unit}.service must be masked: ConnMan runs the network and DNS"
    done
    # Every name the boot manager waits for must have a service file on the
    # bus, or it never leaves its startup state.
    for name in com.webos.surfacemanager.cardshell com.palm.webappmanager \
        com.webos.service.applicationManager org.webosports.bootmgr; do
        grep -rqsF "\"${name}\"" /usr/share/luna-service2/roles.d \
            || fail "no luna-service2 role for ${name}"
    done
    # The compositor takes the display on tty1 from the console.
    daemon="$(systemctl cat surface-manager-daemon.service)" \
        || fail "systemctl cat surface-manager-daemon.service failed"
    consoles="$(find /etc/systemd/system /usr/lib/systemd/system \
        -path '*.wants/*@tty1.service' -printf '%f\n')"
    for unit in kmsconvt@tty1.service ${consoles}; do
        for key in Conflicts After; do
            grep -qE "^${key}=(.*[[:space:]])?${unit}([[:space:]]|$)" <<< "${daemon}" \
                || fail "surface-manager-daemon.service lacks ${key}=${unit}, which would share tty1 with it"
        done
    done
    [[ -e /usr/lib64/nyx/modules/nyxSystemMain.module ]] \
        || fail "no nyx system module: sleepd aborts at start without it"
    grep -qx 'Environment=WEBOS_COMPOSITOR_ALPHA_BUFFER=0' <<< "${daemon}" \
        || fail "the compositor's output is not opaque, so an XRGB-only display stays blank"
    grep -qx 'Environment=QSG_NO_DEPTH_BUFFER=1' <<< "${daemon}" \
        || fail "the shell paints with the depth buffer, which left it black in a VM"
    [[ -f "$(readlink -f /usr/share/wallpapers/LuneOS.jpg)" ]] || fail "the shell's wallpaper is missing"
    # Qt private API: the compositor is built against one Qt and must run on
    # the same one (packages#77). rpm's dependencies say so; this names it.
    grep -q 'Qt_6.*PRIVATE_API' <<< "$(rpm -q --requires luna-surfacemanager)" \
        || fail "luna-surfacemanager no longer pins Qt's private API"
    [[ "$(matchpathcon -n /run/connman/resolv.conf)" == *:net_conf_t:* ]] \
        || fail "/run/connman/resolv.conf is not labelled net_conf_t: confined services lose DNS under SELinux"
    sessions=$(find /usr/share/wayland-sessions /usr/share/xsessions -name '*.desktop' 2>/dev/null || true)
    # Under droidc the session is the overlay's entry, started by Selkie.
    expected=
    [[ "${IMAGE_PLATFORM:-}" != droidc ]] || expected=/usr/share/wayland-sessions/caspian.desktop
    [[ "${sessions}" == "${expected}" ]] \
        || fail "Caspian has no login screen, but sessions are installed: ${sessions}"
fi

echo "Image checks passed"
