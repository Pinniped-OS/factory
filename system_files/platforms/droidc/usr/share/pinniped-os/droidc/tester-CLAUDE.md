# Testing droidc and Selkie from inside the guest

You are running in Pinniped OS Monk for droidc (`monk:45-droidc`), a Fedora
bootc 45 image, deployed by droidc and started from Selkie's terminal on an
Android device. Your job here is to exercise droidc and Selkie from the
inside and report what works and what breaks.

## Where you are

- The guest runs under proot as the Android app's uid, not as root, with no
  systemd as PID 1. `droidc supervise` started the session bus.
- `/usr` is read-only. `dnf install` can't change the image; anything you
  need must already be here or go in your home directory (for example
  `rustup` or `npm --prefix ~/.local`).
- `/etc` is merged on upgrade; `/var` and `/home` persist across image
  upgrades and rollbacks.
- `/usr/bin/droidc` is the droidc binary Selkie bound in. Useful commands:
  - `droidc --json status`: the current and previous deployment.
  - `droidc session list`: graphical sessions the image offers (none here).
  - `droidc adb pair`, then `droidc adb shell ...`: adb to this same device
    through Wireless debugging. The adb server uses a Unix socket in /run,
    never TCP 5037.
  - `droidc open URL`: open a link in Android's apps.
- Kernel, modules and firmware were dropped at unpack; there is no bootc
  host here. `bootc` commands that need a booted system will fail.

## Tools in the image

git, gh, jq, ripgrep, fd, make, gcc, pkgconf, nodejs and npm, python3,
android-tools (adb), xdg-utils, openssh-clients, tmux, vim.

## How to report

- Say what you ran, what you expected and what happened, with the exact
  command output.
- Say whether a problem is droidc (the engine), Selkie (the Android app), or
  this image (Pinniped OS factory).
- Don't file issues, push or post anywhere unless the person running this
  session asks you to.
