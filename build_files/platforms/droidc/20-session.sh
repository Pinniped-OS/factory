#!/usr/bin/env bash
# droidc overlay: make the base image's graphical session start in Selkie.
#
# droidc reads sessions from /usr/share/wayland-sessions, plus its own
# X-Droidc-* keys that say how to show each one (droidc docs/design-mvp.md,
# "Graphical session").
#
# - Monk has no session: nothing to do.
# - Hooded's Phosh runs nested in Selkie's compositor. droidc knows Phosh and
#   expects wlroots to pick its Wayland backend from WAYLAND_DISPLAY, but
#   phosh-session (0.57) sets WLR_BACKENDS=drm,libinput when it is unset, and
#   phoc then finds no GPU and exits. So droidc's command for it sets
#   WLR_BACKENDS=wayland.
# - GNOME Shell (Harbor, and Ribbon's mobile build of it) has no nested mode,
#   so it runs headless and droidc's bridge shows it through Mutter's
#   ScreenCast API. That needs PipeWire, WirePlumber, gst-launch-1.0 with the
#   PipeWire plugin, and pw-link.
# - Plasma (Harp, Ringed, Elephant) starts as it does anywhere: startplasma has
#   systemd --user start KWin, which sees WAYLAND_DISPLAY and runs nested in
#   Selkie's compositor. KWin 6.8 has no renderer without OpenGL and dma-bufs;
#   with no GPU it draws with llvmpipe through /dev/udmabuf, which droidc's
#   bufshim stands in for.
# - Leopard's gamescope nests the same way with `--backend wayland`, drawing on
#   lavapipe through the same stand-in. Its GNOME (there for GDM) gets no keys:
#   the image is for game mode. vkcube is what the gate draws with.
# - The others bring their own build_files/<image>/droidc/install.sh. Acrophoca
#   (Xfce on labwc), Enaliarctos (wlmaker) and Nanophoca (NugDesk) are wlroots desktops, which nest
#   when they see WAYLAND_DISPLAY: droidc-nested-session starts them, with
#   Android's scale.
set -euo pipefail

sessions=/usr/share/wayland-sessions

if [[ "${IMAGE_NAME}" == leopard ]]; then
    dnf -y install vulkan-tools
    entry="${sessions}/pinniped-gamescope.desktop"
    if [[ ! -f "${entry}" ]]; then
        echo "No ${entry} to give droidc keys to. Sessions here:" >&2
        ls "${sessions}" >&2 || true
        exit 1
    fi
    sed -i '/^X-Droidc-/d' "${entry}"
    cat >>"${entry}" <<'KEYS'
X-Droidc-Renderer=wayland
X-Droidc-Exec=/usr/libexec/pinniped-os/gamescope-session --backend wayland -W {width} -H {height}
X-Droidc-Services=pipewire;wireplumber;pipewire-pulse
X-Droidc-FormFactors=tv;desktop
KEYS
    echo "gamescope session for droidc:"
    cat "${entry}"
elif rpm -q phosh >/dev/null 2>&1; then
    if [[ "${IMAGE_NAME}" == hooded ]]; then
        # Fedora 45 Phosh supports --unlocked; idle locking settings don't
        # affect startup. Keep the packaged session and override only its shell.
        mkdir -p /etc/systemd/user/mobi.phosh.Shell.service.d
        cat >/etc/systemd/user/mobi.phosh.Shell.service.d/10-droidc-unlocked.conf <<'UNIT'
[Service]
ExecStart=
ExecStart=/usr/libexec/phosh --unlocked
UNIT
    fi
    entry=$(grep -lis '^DesktopNames=.*phosh' "${sessions}"/*.desktop | head -n 1 || true)
    if [[ -z "${entry}" ]]; then
        echo "No Phosh entry in ${sessions} to give droidc keys to. Sessions here:" >&2
        ls "${sessions}" >&2 || true
        exit 1
    fi
    sed -i '/^X-Droidc-/d' "${entry}"
    cat >>"${entry}" <<'KEYS'
X-Droidc-Renderer=wayland
X-Droidc-Exec=env WLR_BACKENDS=wayland phosh-session
X-Droidc-FormFactors=phone
KEYS
    echo "Phosh session for droidc:"
    cat "${entry}"
elif rpm -q gnome-shell >/dev/null 2>&1; then
    dnf -y install \
        gstreamer1 \
        pipewire \
        pipewire-gstreamer \
        pipewire-pulseaudio \
        pipewire-utils \
        wireplumber

    entry="${sessions}/gnome.desktop"
    if [[ ! -f "${entry}" ]]; then
        echo "No ${entry} to give droidc keys to. Sessions here:" >&2
        ls "${sessions}" >&2 || true
        exit 1
    fi
    form_factors='tablet;desktop'
    [[ "${IMAGE_NAME}" != ribbon ]] || form_factors='phone;tablet'
    sed -i '/^X-Droidc-/d' "${entry}"
    cat >>"${entry}" <<KEYS
X-Droidc-Renderer=screencast
X-Droidc-Exec=gnome-shell --headless
X-Droidc-Services=pipewire;wireplumber;pipewire-pulse
X-Droidc-FormFactors=${form_factors}
KEYS
    echo "GNOME session for droidc:"
    cat "${entry}"
elif rpm -q kwin >/dev/null 2>&1; then
    entry="${sessions}/plasma.desktop" start=startplasma-wayland form_factors='tablet;desktop'
    if [[ "${IMAGE_NAME}" == harp ]]; then
        entry="${sessions}/plasma-mobile.desktop" start=startplasmamobile form_factors='phone;tablet'
    elif [[ "${IMAGE_NAME}" == elephant ]]; then
        entry="${sessions}/plasma-bigscreen-wayland.desktop" start=plasma-bigscreen-wayland form_factors='tv'
    fi
    if [[ ! -f "${entry}" ]]; then
        echo "No ${entry} to give droidc keys to. Sessions here:" >&2
        ls "${sessions}" >&2 || true
        exit 1
    fi
    sed -i '/^X-Droidc-/d' "${entry}"
    cat >>"${entry}" <<KEYS
X-Droidc-Renderer=wayland
X-Droidc-Exec=${start}
X-Droidc-FormFactors=${form_factors}
KEYS
    echo "Plasma session for droidc:"
    cat "${entry}"
elif [[ -f "${CTX}/build_files/${IMAGE_NAME}/droidc/install.sh" ]]; then
    bash "${CTX}/build_files/${IMAGE_NAME}/droidc/install.sh"
else
    echo "No graphical session in this image"
fi
