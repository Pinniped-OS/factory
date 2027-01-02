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
| `ghcr.io/pinniped-os/ribbon:45-droidc` | Ribbon (GNOME Mobile) | GNOME Mobile's Shell, headless, through droidc's ScreenCast bridge | phone, tablet |
| `ghcr.io/pinniped-os/harp:45-droidc` | Harp (Plasma Mobile) | Plasma Mobile, its KWin nested in Selkie's compositor | phone, tablet |
| `ghcr.io/pinniped-os/ringed:45-droidc` | Ringed (KDE Plasma) | Plasma, its KWin nested in Selkie's compositor | tablet, desktop |
| `ghcr.io/pinniped-os/elephant:45-droidc` | Elephant (Plasma Bigscreen) | Plasma Bigscreen, its KWin nested in Selkie's compositor | TV |
| `ghcr.io/pinniped-os/leopard:45-droidc` | Leopard (Steam game mode; experimental) | gamescope, nested in Selkie's compositor, running Steam | TV, desktop |
| `ghcr.io/pinniped-os/monk:forky-droidc` | Monk (on Debian; experimental) | none, terminal only | any |
| `ghcr.io/pinniped-os/weddell:forky-droidc` | Weddell (Lomiri, on Debian; experimental) | Lomiri, its Mir nested in Selkie's compositor | phone, tablet, desktop |
| `ghcr.io/pinniped-os/baikal:forky-droidc` | Baikal (AsteroidOS's shell, on Debian; experimental) | asteroid-launcher, nested in Selkie's compositor | watch |
| `ghcr.io/pinniped-os/caspian:45-droidc` | Caspian (LuneOS card shell; experimental) | the card shell, its compositor nested in Selkie's compositor | phone, tablet |
| `ghcr.io/pinniped-os/acrophoca:45-droidc` | Acrophoca (Xfce on labwc; experimental, not published yet) | Xfce, its labwc nested in Selkie's compositor | tablet, desktop |
| `ghcr.io/pinniped-os/enaliarctos:45-droidc` | Enaliarctos (wlmaker; experimental, not published yet) | wlmaker, nested in Selkie's compositor | tablet, desktop |
| `ghcr.io/pinniped-os/nanophoca:45-droidc` | Nanophoca (NugDesk; experimental, not published yet) | NugDesk, its labwc nested in Selkie's compositor | tablet, desktop |

Adding another base is one entry in `images.toml` with `platform = "droidc"`.

Weddell is on Debian, so its overlay is `debian/droidc.sh` and
`build_files/weddell/droidc.sh`; see [debian.md](debian.md). It goes through
the same droidc gate, signing and publishing as the others. So does
`monk:forky-droidc`, Monk on Debian, with `debian/droidc.sh` alone.

Caspian's session is not a desktop's: see "Caspian" below.

Baikal, the watch image, is on Debian too and has no bootable image yet:
`build_files/baikal/`; see [debian.md](debian.md#baikal-the-watch-image).

## What droidc already does, so the image doesn't

| droidc behaviour | What it means for the image |
| --- | --- |
| Drops `/boot`, `/usr/lib/modules`, `/usr/lib/firmware`, kernel and UKI files at unpack | They're only download size, so `-droidc` tags leave them out (see "Kernel and firmware" below). |
| Runs the guest under proot as the app uid, `/usr` read-only, no systemd as PID 1 (`supervise` starts D-Bus; `--systemd=on` runs `systemd --user` through its cgroup shim) | No systemd units to add or mask. Everything a tester needs has to be in the image or in Homebrew, because `dnf install` can't change `/usr` there. |
| Binds its own binary at `/usr/bin/droidc` | The image must not ship one. The build fails if anything puts a file there. |
| Pulls by platform from the multi-arch index (`uname` machine) | One tag, `aarch64` and `x86_64` (the Android emulator) in one index. |
| Keeps `/var` and `/home` outside the deployment, merges `/etc` 3-way | Sign-ins and work in `~` survive image upgrades and rollbacks. Settings go in `/etc/profile.d` so local edits survive too. |
| `droidc open` hands a link to Android's browser; `droidc adb` reaches this device through Wireless debugging | The image adds `BROWSER`, `xdg-utils` and `android-tools` so both work from the terminal. |

## What the overlay adds

- **A session droidc can start.** droidc reads `/usr/share/wayland-sessions`
  and its `X-Droidc-*` keys (droidc's docs/design-mvp.md, "Graphical
  session"). Phosh runs nested as shipped, so Hooded needs nothing. GNOME
  Shell has no nested mode, so on Harbor and Ribbon the overlay adds
  `X-Droidc-Renderer=screencast`, `X-Droidc-Exec=gnome-shell --headless`
  and `X-Droidc-Services=pipewire;wireplumber;pipewire-pulse` to
  `gnome.desktop`, and installs what the bridge needs: PipeWire,
  WirePlumber, `gst-launch-1.0` with the PipeWire plugin, and `pw-link`.
  `pipewire-pulse` serves the PulseAudio socket, so apps that speak
  PulseAudio have somewhere to play.
  Plasma starts as it does anywhere (`startplasmamobile` on Harp,
  `startplasma-wayland` on Ringed, `plasma-bigscreen-wayland` on Elephant), and KWin
  nests in Selkie's compositor when it sees `WAYLAND_DISPLAY`. KWin 6.8 has
  no renderer without dma-bufs, so with no GPU it draws with llvmpipe
  through `/dev/udmabuf`, which droidc's bufshim stands in for. That needs
  droidc 0.22.1 and Selkie with dma-buf feedback (droidc-dev/Selkie#376).
  Leopard's session is `gamescope-session --backend wayland -W {width} -H {height}`:
  gamescope nests the same way, on lavapipe through the same stand-in, and
  runs Steam (under FEX on aarch64). It is an experiment. What the build's
  gate checks is that gamescope starts in Selkie's compositor and shows what
  it runs, with `vkcube` in Steam's place (`PINNIPED_GAMESCOPE_CLIENT`), so
  the gate doesn't depend on Valve's servers. Steam itself is not gated: on
  an Android tablet its updater has run but its interface has not stayed up
  (droidc-dev/Selkie `docs/architecture.md`, "GPU"), and everything is drawn
  on the CPU unless a program is pointed at Selkie's Venus socket. Leopard's
  GNOME session, which is there for GDM, gets no keys and isn't offered.
  Hooded also carries session OCI labels for older Selkie releases whose
  bundled droidc does not yet read these desktop-entry keys. Labels take
  precedence; remove the shim when Selkie ships droidc with
  droidc-dev/droidc#127.
- **A scale and touch for the retro seals.** Acrophoca, Enaliarctos and
  Nanophoca are wlroots desktops, which nest as they are. Selkie's compositor gives a
  tablet's session real pixels and no scale, so `droidc-nested-session` takes
  Android's (`{scale}`), and `droidc-nested-start` sets it on the window's
  output, to the nearest half and never leaving less than 960x600. It also
  points programs that D-Bus starts at the desktop: in Selkie's own compositor
  their window would cover it. One tap opens an icon, nothing locks or blanks
  the screen, and the menus have no suspend or shut down. wlmaker knows
  nothing of touch, so `build_files/enaliarctos/wlmaker/touch.patch` teaches
  it: a tap is a click, holding still a right click, and two fingers scroll.
  The keyboard is Android's, from Selkie's button. They need Selkie
  0.38.0 or newer: an older one doesn't answer a commit that has no picture
  (droidc-dev/Selkie#425), and they freeze as the scale is set.
- **adb and xdg-utils**, for `droidc adb` and for links opened from the
  terminal. The dev tools (git, gh, ripgrep, fd, jq, make, gcc, pkgconf,
  nodejs and npm, python3, openssh-clients) are not part of the overlay:
  they're in the shared base, so every Pinniped OS image has them.
- **Homebrew setup on first login.** Homebrew is in the shared base too,
  but there's no systemd here to run `pinniped-brew-setup.service`, so the
  first login shell copies the image's Homebrew into
  `/home/linuxbrew/.linuxbrew` instead. It lives in
  `/home`, so `brew install` works even though `/usr` is read-only.
  droidc marks `/usr` read-only by clearing its write bits, so the copy
  gets them back (`chmod -R u+w`), and a login repairs a prefix that an
  older image set up read-only. The droidc gate checks the prefix is
  writable and that Selkie's user, logged in with the shell spec's
  environment, has a writable HOME.
- **A home for `HOME=/root`.** droidc's shell spec sets `HOME=/root`, and
  Selkie gives its guest user that home. `/root` links to `/var/roothome`,
  which `systemd-tmpfiles` makes on a normal boot but never makes here, so
  the first login shell makes it.
  Nothing runs `useradd` for that user either, so the first login shell
  also copies `/etc/skel`'s `.bashrc`, `.bash_profile` and `.bash_logout`
  into it (`droidc-skel`, only when the home has neither `.bashrc` nor
  `.bash_profile`), and `/usr/share/user-tmpfiles.d/pinniped-skel.conf` does
  the same under `--systemd=on`. Ptyxis starts non-login shells, which read
  only `~/.bashrc`; that file sources `/etc/bashrc`, which sources
  `/etc/profile.d`, so Ptyxis gets the prompt, Homebrew's `PATH` and
  `BROWSER` like Selkie's terminal does. The build and the droidc gate check
  this.
- **Flathub as a user remote on first login.** Flatpak and Flathub are in
  the shared base, but the system remote the generic images get from
  `pinniped-flathub-setup.service` needs systemd and
  `flatpak-system-helper`, and neither runs under droidc. Apps still won't start until droidc's bwrap fixes land
  (droidc-dev/droidc#46, droidc-dev/droidc#86).
- **`BROWSER=/usr/libexec/pinniped-os/droidc-browser`** when `/usr/bin/droidc`
  is there, so sign-in links from terminal programs open in Android's
  browser.
- **GNOME defaults on Harbor-droidc and Ribbon-droidc**, in the `pinniped-droidc` dconf
  database. GNOME's touch keyboard stays hidden (the
  `pinniped-droidc-no-osk@pinniped-os` extension, with
  `screen-keyboard-enabled` off), because Android shows its own keyboard
  and GNOME's is cut off at scale 2 in split screen. Animations are off
  (`org.gnome.desktop.interface enable-animations`, which gsettings-desktop-schemas
  documents as global for the window manager and panel), because the desktop
  renders on llvmpipe. Both are defaults, so a user setting overrides them,
  and the build checks both are present in the built image.
  Nothing else is set for software rendering yet: no `GSK_RENDERER`,
  `LIBGL_ALWAYS_SOFTWARE` or llvmpipe thread limits, because nobody has
  measured that any of them helps on Harbor-droidc. To measure, start the
  session in Selkie, leave the desktop idle, and read
  `top -b -n 1 -p "$(pgrep -x gnome-shell)"` over a minute with animations on
  and off (`gsettings set org.gnome.desktop.interface enable-animations true`),
  then post the numbers on droidc-dev/droidc#67. GTK 4 documents
  `GSK_RENDERER=cairo` as selecting the fallback Cairo renderer; try it per
  app first.
- **A note on containers.** podman and distrobox are in the shared base,
  but droidc can't create user namespaces, so both fail with
  `cannot clone: Invalid argument`. The first time either runs in a login
  shell, it says so and points to `skopeo`, which the overlay adds and
  which works.

No account, token, API key or setting is baked in.

## Kernel and firmware

`-droidc` tags carry no kernel, modules or firmware. The Containerfile
builds and lints the full bootable image first (target `bootc`), then the
`droidc` target removes the kernel and firmware packages, empties `/boot`,
drops the ostree repo under `/sysroot` (droidc never reads it, and its
objects are the other half of every hardlinked file in `/usr`), and
flattens the result. Flattening is what saves the
download: deleting files in a later layer would leave them in the base
image's layers. Starting from scratch also discards inherited image labels:
the flattened image restores `containers.bootc=1`, but not the `ostree.*`
labels, since its ostree repository and boot files have been removed.

What that costs: a `-droidc` tag can't be booted on hardware or switched
to with `bootc switch`. Use the tag without the suffix for that.

## Layers and updates

A flat image is one layer, and one changed byte makes an update download all
of it. So CI rechunks a `-droidc` image like the ones that boot
(`.github/scripts/rechunk.sh`): up to 100 layers, grouped by package, that
come out the same when their files did. droidc keeps the layers of the
version it runs and the one before it, by digest, and downloads only those it
lacks.

The gate starts the rechunked image, and the digest it started is the one
that is pushed. To see what an update costs, read the build job's summary:
"an update downloads" compares the new image with the published one.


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
- **Download size on a phone.** The kernel and firmware are gone from
  `-droidc` tags, but nobody has measured a pull on the OnePlus 6 yet.
- **Selkie's catalog.** Selkie lists Monk as a tuned variant with no address
  yet. Pointing it at `ghcr.io/pinniped-os/monk:45-droidc` is a Selkie change.
- **Untested on a device.** The session keys follow droidc's docs, and the
  build checks they're there, but no session has been started in Selkie on
  a phone yet. `android-emulator.yml` installs Caspian and Hooded in
  Selkie's app on an x86_64 phone emulator (Android 14), where both come up.

## Caspian

On the bootable image Caspian's shell and the webOS services under it are
system units, started at boot as root ([variants.md](variants.md)). droidc
runs no system unit, so `build_files/caspian/droidc/install.sh` makes the session
out of user units instead:

- **The services become user units.** `droidc/user-units.py` rewrites the
  packaged system units (the bus hub, configd, the three db8 databases,
  the settings, system, authentication, display and application managers)
  into `/usr/lib/systemd/user`, all part of `caspian-session.target`. It
  keeps their ordering among themselves, drops what the guest's one user
  can't have (`Nice=`, `OOMScoreAdjust=`), turns `StateDirectory=` and
  `RuntimeDirectory=` into a `mkdir`, and fails the build on a directive it
  hasn't been told about, so a package update can't change a unit unseen.
  sleepd, the battery and telephony services, ConnMan and oFono are left
  out: Android owns power, the network and the modem.
- **The compositor is a window.** `luna-surfacemanager` is a Wayland
  compositor that names its own socket from `WAYLAND_DISPLAY`, and Qt
  finds the compositor to draw in from the same variable. `caspian-nest`
  connects to Selkie's compositor and passes the connection in
  `WAYLAND_SOCKET`, so the shell draws in Selkie's window while its own
  socket stays `/tmp/luna-session/wayland-0`, where LuneOS's applications
  look for it. `/etc/surface-manager.d/product.env` is replaced with one
  that sets Qt's `wayland` platform and takes the output's size from the
  session, and the compositor follows the window when Android turns or
  resizes it (luna-surfacemanager 2.0.0^20261124git57fc6e4-5). On a phone
  Selkie asks its clients to draw at Android's display scale; the shell's
  sizes have that scale in them already, so `caspian-nest` asks Selkie for
  the scale and gives Qt the inverse (`QT_SCALE_FACTOR`).
- **The session entry** is `caspian.desktop`: `X-Droidc-Renderer=wayland`
  and `caspian-droidc-session {width} {height} {scale}`. The script writes
  the window's size, the host's display and the shell's grid unit (8
  pixels times Android's scale) to `/tmp/luna-session/session.env`, starts
  `caspian-session.target`, and lasts as long as the compositor's unit.
  Each unit starts its command through `caspian-env`, which reads that
  file; an `EnvironmentFile=%t/...` would need droidc's stand-in for
  `systemd --user` to expand `%t`, which it does from droidc-dev/droidc#386.
- **The databases trust their own user.** db8 loads a system file only if
  it and the directories above it are root's alone. Every file in the
  guest belongs to the one user that also runs the databases, so db8
  3.2.0^20261101git2c062bb-2 trusts that user as well; without it
  SettingsService can't load its defaults and exits.

It runs under the image's own `systemd --user` (`--systemd=auto`, what
Selkie uses) and, from droidc-dev/droidc#386, under droidc's stand-in
(`--systemd=off`): the bus hub is a `Type=notify` service, which the
stand-in couldn't see become ready before that. The gate starts the session
both ways, and fails the second if the stand-in could not start one of the
session's units.

Not there yet: the launcher is empty, as on the bootable image (no web app
manager, so no LuneOS apps); there is no sound; and nobody has tried it on a
phone. In Selkie's app on the emulator the shell comes up and answers a tap
(`tests/android/emulator.sh`). That needs a Selkie whose droidc has
droidc-dev/droidc#391: before it, Android 14 to 16 stop the image's
`systemd --user` from starting, and on x86_64 the stand-in's units too.
