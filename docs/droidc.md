# The droidc overlay: `monk:45-droidc`

`ghcr.io/pinniped-os/monk:45-droidc` is Monk tuned to run under
[droidc](https://github.com/droidc-dev/droidc) in
[Selkie](https://github.com/droidc-dev/Selkie) on Android. Its first job is
testing: load it in Selkie, open the terminal, and test droidc and Selkie
from the inside with the tools below.

## What droidc already does, so the image doesn't

| droidc behaviour | What it means for the image |
| --- | --- |
| Drops `/boot`, `/usr/lib/modules`, `/usr/lib/firmware`, kernel and UKI files at unpack | Nothing to strip for correctness. The kernel stays so the image is still a valid bootc image and `bootc container lint` passes; it only costs download size. |
| Runs the guest under proot as the app uid, `/usr` read-only, no systemd as PID 1 (`supervise` starts D-Bus; `--systemd=on` runs `systemd --user` through its cgroup shim) | No systemd units to add or mask. Everything a tester needs has to be in the image or in Homebrew, because `dnf install` can't change `/usr` there. |
| Binds its own binary at `/usr/bin/droidc` | The image must not ship one. The build fails if anything puts a file there. |
| Pulls by platform from the multi-arch index (`uname` machine) | One tag, `aarch64` and `x86_64` (the Android emulator) in one index. |
| Keeps `/var` and `/home` outside the deployment, merges `/etc` 3-way | Sign-ins and work in `~` survive image upgrades and rollbacks. Settings go in `/etc/profile.d` so local edits survive too. |
| `droidc open` hands a link to Android's browser; `droidc adb` reaches this device through Wireless debugging | The image adds `BROWSER`, `xdg-utils` and `android-tools` so both work from the terminal. |

## What the overlay adds

- **Dev tools**: git, gh, jq, ripgrep, fd, make, gcc, pkgconf, nodejs and
  npm, python3, android-tools, xdg-utils, openssh-clients, on top of Monk's
  git-core, tmux, vim, htop and distrobox.
- **Homebrew**, as on every Pinniped OS image. There's no systemd here to
  run `pinniped-brew-setup.service`, so the first login shell copies the
  image's Homebrew into `/home/linuxbrew/.linuxbrew` instead. It lives in
  `/home`, so `brew install` works even though `/usr` is read-only.
- **`BROWSER=/usr/libexec/pinniped-os/droidc-browser`** when `/usr/bin/droidc`
  is there, so sign-in links from terminal programs open in Android's
  browser.

No account, token, API key or setting is baked in.

## Loading it in Selkie

1. In Selkie, create a container (or change the image of one) and choose a
   custom image: `ghcr.io/pinniped-os/monk:45-droidc`.
2. Selkie checks the signature first. Until droidc trusts Pinniped OS (see
   below), the check fails and Selkie offers to install it unchecked; the
   container is then marked Unsigned.
3. Open the terminal.

## Open questions

- **Trust.** droidc's default policy trusts only Bluefin LTS. Pinniped OS
  needs its cosign key (factory#20) and a `keys` entry for
  `ghcr.io/pinniped-os/*` added to droidc's default policy.
- **Download size.** Keeping the kernel and firmware keeps the image a valid
  bootc image. Dropping them for `-droidc` tags would cut the download but
  needs `bootc container lint` relaxed for those tags.
- **Selkie's catalog.** Selkie lists Monk as a tuned variant with no address
  yet. Pointing it at `ghcr.io/pinniped-os/monk:45-droidc` is a Selkie change.
- **Harbor.** `harbor:45-droidc` (GNOME with droidc's session labels) comes
  after this, once Monk's overlay is settled.
