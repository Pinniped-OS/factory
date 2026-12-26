# shellcheck shell=sh
# Pinniped OS droidc overlay: shell settings for Selkie's terminal and, through
# ~/.bashrc and /etc/bashrc, for non-login shells such as Ptyxis.

# Links from terminal programs open in Android's browser through droidc.
if [ -x /usr/bin/droidc ] && [ -z "${BROWSER:-}" ]; then
    export BROWSER=/usr/libexec/pinniped-os/droidc-browser
fi

# droidc's shell spec gives every login HOME=/root, and Selkie's guest user
# gets that home too. In a bootc image /root is a link to /var/roothome,
# which systemd-tmpfiles makes on boot, and tmpfiles never runs under
# droidc, so the link dangles and nothing can write to ~ (brew's cache,
# shell history). Make the directory the link points to.
if [ -n "${HOME:-}" ] && [ -L "$HOME" ] && [ ! -e "$HOME" ]; then
    mkdir -p -m 0700 "$(readlink -f "$HOME")" 2>/dev/null || true
elif [ -n "${HOME:-}" ] && [ ! -e "$HOME" ]; then
    mkdir -p -m 0700 "$HOME" 2>/dev/null || true
fi

# Nothing runs useradd for that user either, so ~ has no .bashrc. Ptyxis and
# other non-login shells read only ~/.bashrc, which sources /etc/bashrc, which
# sources this file and the rest of /etc/profile.d, so seed it from /etc/skel.
if [ -x /usr/libexec/pinniped-os/droidc-skel ]; then
    /usr/libexec/pinniped-os/droidc-skel || true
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

# dnf can't change /usr under droidc, but unlike a booted bootc host it
# doesn't know that: dnf resolves and downloads the transaction, then fails
# on its history database with "attempt to write a readonly database" (#343).
# Say why the first time a package-changing command runs in a shell, point to
# where packages go instead, then run dnf anyway, in case a later droidc
# allows it.
if [ -x /usr/bin/droidc ]; then
    _pinniped_droidc_packages_notice() {
        if [ -z "${PINNIPED_DROIDC_PACKAGES_NOTICE:-}" ]; then
            PINNIPED_DROIDC_PACKAGES_NOTICE=1
            echo "Note: dnf can't change /usr inside Selkie, because /usr is read-only under droidc. Use brew install for command-line tools and Flatpak for apps instead." >&2
        fi
    }
    dnf() {
        case " $* " in
            *" install "*|*" upgrade "*|*" remove "*|*" swap "*|*" reinstall "*)
                _pinniped_droidc_packages_notice ;;
        esac
        command dnf "$@"
    }
    dnf5() { dnf "$@"; }
fi
