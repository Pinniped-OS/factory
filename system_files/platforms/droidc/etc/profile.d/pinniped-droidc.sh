# shellcheck shell=sh
# Pinniped OS droidc overlay: login-shell settings for Selkie's terminal.

# Links from terminal programs open in Android's browser through droidc.
if [ -x /usr/bin/droidc ] && [ -z "${BROWSER:-}" ]; then
    export BROWSER=/usr/libexec/pinniped-os/droidc-browser
fi

# There's no systemd under droidc, so pinniped-brew-setup.service never
# runs. Set Homebrew up from the image's copy on the first login instead.
if [ ! -x /home/linuxbrew/.linuxbrew/bin/brew ] && [ -x /usr/libexec/pinniped-os/brew-setup ]; then
    /usr/libexec/pinniped-os/brew-setup >/dev/null 2>&1 || true
    if [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then
        case "$-" in
            *i*) eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)" ;;
        esac
    fi
fi

# Every image ships Flathub, and pinniped-flathub-setup.service adds it
# as a system remote on first boot. Neither systemd nor
# flatpak-system-helper runs here, so add it as a user remote on the first
# login instead, so app stores and `flatpak install` have something to show.
if command -v flatpak >/dev/null 2>&1 \
    && [ -r /usr/share/flatpak/remotes.d/flathub.flatpakrepo ] \
    && ! grep -qs '^\[remote "flathub"\]' "${HOME}/.local/share/flatpak/repo/config"; then
    flatpak remote-add --user --if-not-exists flathub \
        /usr/share/flatpak/remotes.d/flathub.flatpakrepo >/dev/null 2>&1 || true
fi

# podman and distrobox can't create user namespaces under droidc, so they
# fail with "cannot clone: Invalid argument". Say why the first time either
# runs in a shell, then run it anyway, in case a later droidc allows it.
if [ -x /usr/bin/droidc ]; then
    _pinniped_droidc_containers_notice() {
        if [ -z "${PINNIPED_DROIDC_CONTAINERS_NOTICE:-}" ]; then
            PINNIPED_DROIDC_CONTAINERS_NOTICE=1
            echo "Note: containers can't run inside Selkie, because droidc can't create user namespaces. skopeo works for copying and inspecting images." >&2
        fi
    }
    podman() { _pinniped_droidc_containers_notice; command podman "$@"; }
    distrobox() { _pinniped_droidc_containers_notice; command distrobox "$@"; }
fi
