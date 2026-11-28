# shellcheck shell=sh
# Pinniped OS droidc overlay: login-shell settings for Selkie's terminal.

# Links from terminal programs open in Android's browser through droidc.
if [ -x /usr/bin/droidc ] && [ -z "${BROWSER:-}" ]; then
    export BROWSER=/usr/libexec/pinniped-os/droidc-browser
fi

# There's no systemd under droidc, so pinniped-brew-setup.service never
# runs. Set Homebrew up from the image's copy on the first login instead,
# and repair a prefix an older image set up without write permission.
if { [ ! -x /home/linuxbrew/.linuxbrew/bin/brew ] || [ ! -w /home/linuxbrew/.linuxbrew/var/homebrew ]; } \
    && [ -x /usr/libexec/pinniped-os/brew-setup ]; then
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
