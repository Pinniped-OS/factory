# shellcheck shell=sh
# Pinniped OS: put Homebrew on PATH in interactive shells.
if [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then
    case "$-" in
        *i*) eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)" ;;
    esac
fi
