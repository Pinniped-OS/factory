# The droidc overlay

The droidc overlay tunes Pinniped OS images to run under
[droidc](https://github.com/droidc-dev/droidc) in
[Selkie](https://github.com/droidc-dev/Selkie) on Android. One overlay,
`build_files/platforms/droidc/`, goes on top of each base, so every
`-droidc` tag gets the same tools and checks:

| Tag | Base | Session in Selkie | Suits |
| --- | --- | --- | --- |
| `ghcr.io/pinniped-os/monk:45-droidc` | Monk | none, terminal only | any |
| `ghcr.io/pinniped-os/harbor:45-droidc` | Harbor (GNOME) | GNOME Shell, headless, through droidc's ScreenCast bridge | tablet, desktop |
| `ghcr.io/pinniped-os/hooded:45-droidc` | Hooded (Phosh) | Phosh, nested in Selkie's compositor | phone |

Adding another base is one entry in `images.toml` with `platform = "droidc"`.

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

- **A session droidc can start.** droidc reads `/usr/share/wayland-sessions`
  and its `X-Droidc-*` keys (droidc's docs/design-mvp.md, "Graphical
  session"). Phosh runs nested as shipped, so Hooded needs nothing. GNOME
  Shell has no nested mode, so on Harbor the overlay adds
  `X-Droidc-Renderer=screencast`, `X-Droidc-Exec=gnome-shell --headless`
  and `X-Droidc-Services=pipewire;wireplumber` to `gnome.desktop`, and
  installs what the bridge needs: PipeWire, WirePlumber, `gst-launch-1.0`
  with the PipeWire plugin, and `pw-link`.
- **adb and xdg-utils**, for `droidc adb` and for links opened from the
  terminal. The dev tools (git, gh, ripgrep, fd, jq, make, gcc, pkgconf,
  nodejs and npm, python3, openssh-clients) are not part of the overlay:
  they're in the shared base, so every Pinniped OS image has them.
- **Homebrew setup on first login.** Homebrew is in the shared base too,
  but there's no systemd here to run `pinniped-brew-setup.service`, so the
  first login shell copies the image's Homebrew into
  `/home/linuxbrew/.linuxbrew` instead. It lives in
  `/home`, so `brew install` works even though `/usr` is read-only.
- **Flathub as a user remote on first login.** Flatpak and Flathub are in
  the shared base, but the system remote the generic images get from
  `pinniped-flathub-setup.service` needs systemd and
  `flatpak-system-helper`, and neither runs under droidc. Apps still won't start until droidc's bwrap fixes land
  (droidc-dev/droidc#46, droidc-dev/droidc#86).
- **`BROWSER=/usr/libexec/pinniped-os/droidc-browser`** when `/usr/bin/droidc`
  is there, so sign-in links from terminal programs open in Android's
  browser.

No account, token, API key or setting is baked in.

## Loading it in Selkie

1. In Selkie, create a container (or change the image of one) and choose a
   custom image, one of the `-droidc` tags above.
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
- **Untested on a device.** The session keys follow droidc's docs, and the
  build checks they're there, but neither session has been started in
  Selkie on a phone yet.
