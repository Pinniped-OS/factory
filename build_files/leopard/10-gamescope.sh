#!/usr/bin/env bash
# Leopard: a Steam game mode session on gamescope, for handhelds and TVs.
#
# Scaffold. Steam runs in Big Picture under gamescope. The full
# gamescope-session port, with return-to-desktop and Steam Deck tuning, is
# Pinniped-OS/packages#2.
#
# x86_64: Steam comes from Fedora's own third-party repository
# (rpmfusion-nonfree-steam, shipped disabled by fedora-workstation-repositories).
#
# aarch64: Steam's client is x86, so it runs under FEX, Fedora's x86
# emulator (fex-emu, with the Fedora x86 root filesystem it needs). The
# launcher is Valve's own architecture-independent package, the same one
# Ubuntu's arm64 FEX guide installs, because RPM Fusion builds Steam for
# x86 only. This is the stack DroidDeck uses on Android handhelds.
set -euo pipefail

arch="$(uname -m)"

dnf -y group install \
    base-graphical \
    fonts \
    hardware-support \
    multimedia

dnf -y install \
    gamescope \
    gdm \
    flatpak \
    mesa-dri-drivers \
    mesa-vulkan-drivers \
    vulkan-loader

case "${arch}" in
x86_64)
    dnf -y install fedora-workstation-repositories
    dnf -y --enablerepo=rpmfusion-nonfree-steam install steam

    # Best-effort extras for handhelds.
    optional=(mangohud steam-devices)
    dnf -y --enablerepo=rpmfusion-nonfree-steam install --skip-unavailable "${optional[@]}"

    # Leave the Steam repository off at runtime, as Fedora ships it; bootc
    # images update by image, not by dnf.
    dnf config-manager setopt rpmfusion-nonfree-steam.enabled=0 || true
    ;;
aarch64)
    dnf -y install fex-emu fex-emu-rootfs-fedora
    dnf -y install --skip-unavailable mangohud

    # Valve's launcher package: /usr/bin/steam, the bootstrap and the
    # controller udev rules. Unpacked with python3 (in the shared base)
    # because the image has no dpkg.
    work="$(mktemp -d)"
    curl -fsSL --retry 5 --retry-all-errors -o "${work}/steam-launcher.deb" \
        https://repo.steampowered.com/steam/archive/stable/steam-launcher_latest_all.deb
    python3 - "${work}" <<'PY'
import os, sys, tarfile
work = sys.argv[1]
with open(os.path.join(work, "steam-launcher.deb"), "rb") as f:
    if f.read(8) != b"!<arch>\n":
        sys.exit("steam-launcher.deb is not a Debian package")
    while header := f.read(60):
        name = header[:16].decode().strip().rstrip("/")
        size = int(header[48:58].decode().strip())
        body = f.read(size)
        if size % 2:
            f.read(1)
        if name.startswith("data.tar"):
            path = os.path.join(work, name)
            with open(path, "wb") as out:
                out.write(body)
            with tarfile.open(path) as tar:
                tar.extractall(os.path.join(work, "root"), filter="tar")
            break
    else:
        sys.exit("steam-launcher.deb has no data archive")
PY
    cp -a "${work}/root/usr/." /usr/
    if [[ -d "${work}/root/lib/udev" ]]; then
        cp -a "${work}/root/lib/udev/." /usr/lib/udev/
    fi
    rm -rf "${work}"

    command -v FEXInterpreter >/dev/null || { echo "FEX is missing" >&2; exit 1; }
    command -v FEXBash >/dev/null || { echo "FEXBash is missing" >&2; exit 1; }
    ;;
*)
    echo "Leopard does not support ${arch}" >&2
    exit 1
    ;;
esac

[[ -x /usr/bin/gamescope ]] || { echo "gamescope is missing" >&2; exit 1; }
[[ -x /usr/bin/steam ]] || { echo "steam is missing" >&2; exit 1; }

systemctl enable gdm.service
systemctl set-default graphical.target
