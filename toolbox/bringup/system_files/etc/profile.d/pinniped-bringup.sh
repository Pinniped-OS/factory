# shellcheck shell=sh
# Pinniped OS bring-up toolbox: login-shell settings.

# Homebrew, as on every Pinniped OS image. On a Universal Blue host such as
# Bluefin, distrobox shares the host's /home/linuxbrew and that one is used.
# Otherwise the image's seed is copied into the container on the first
# login. Never write to a /home/linuxbrew that already exists: it may be
# the host's.
if [ ! -e /home/linuxbrew ] && [ -x /usr/libexec/pinniped-os/brew-setup ] \
    && [ "$(id -u)" -ne 0 ]; then
    sudo -n env BREW_UID="$(id -u)" BREW_GID="$(id -g)" \
        /usr/libexec/pinniped-os/brew-setup >/dev/null 2>&1 || true
fi
if [ -x /home/linuxbrew/.linuxbrew/bin/brew ] && ! command -v brew >/dev/null 2>&1; then
    case "$-" in
        *i*) eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)" ;;
    esac
fi

# Kernel builds keep their ccache in the home directory, which the host
# shares, so it survives recreating the container.
export CCACHE_DIR="${CCACHE_DIR:-${HOME}/.cache/ccache}"

# Claude Code and other per-user tools install to ~/.local/bin.
case ":${PATH}:" in
    *":${HOME}/.local/bin:"*) ;;
    *) PATH="${HOME}/.local/bin:${PATH}" ;;
esac
export PATH
