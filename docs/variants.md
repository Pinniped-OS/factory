# Variants

Every Pinniped OS image is named for a pinniped. These names are final
(settled in [#6](https://github.com/Pinniped-OS/factory/issues/6)).

| Name | Image | What it is | Form factor | Arches | Login |
| --- | --- | --- | --- | --- | --- |
| Monk | `monk` | Terminal only, no desktop | servers, VMs, containers, droidc | x86_64, aarch64 | console |
| Harbor | `harbor` | GNOME desktop | desktop, laptop, tablet | x86_64, aarch64 | GDM |
| Ribbon | `ribbon` | GNOME Mobile (GNOME Shell for phones) | phone, tablet | x86_64, aarch64 | GDM |
| Ringed | `ringed` | KDE Plasma desktop | desktop, laptop | x86_64, aarch64 | Plasma Login Manager |
| Hooded | `hooded` | Phosh mobile shell | phone, tablet | x86_64, aarch64 | greetd + phrog |
| Harp | `harp` | Plasma Mobile | phone, tablet | x86_64, aarch64 | SDDM |
| Elephant | `elephant` | Plasma Bigscreen | TV | x86_64, aarch64 | SDDM |
| Leopard | `leopard` | Steam game mode on gamescope | handheld, TV | x86_64, aarch64 | GDM |
| Caspian | `caspian` | LuneOS card shell, the open webOS interface; experimental | phone, tablet | x86_64, aarch64 | none, the shell starts at boot |
| Weddell | `weddell` | Lomiri, on Debian; not published yet ([debian.md](debian.md)) | phone, tablet, desktop | x86_64, aarch64 | LightDM + Lomiri's greeter |
| Acrophoca | `acrophoca` | Mid-90s style desktop: Xfce on Wayland, with a theme of its own; experimental, not published yet | desktop, laptop, tablet | x86_64, aarch64 | greetd + our own login window |
| Enaliarctos | `enaliarctos` | Late-80s workstation style desktop: wlmaker, with a dock and a theme of its own; experimental, not published yet | desktop, laptop | x86_64, aarch64 | greetd + our own login window |

Every Fedora variant is built from the same shared base (`build_files/shared/`):
Homebrew, the dev tools and the update and signing setup. No variant ships
Claude Code; `build_files/checks.sh` fails the build if one does.

Each variant is one `[images.<name>]` entry in `images.toml`, one
`build_files/<name>/` directory and, where it needs files,
`system_files/<name>/`. Platform and device overlays (for example
`harbor:45-droidc`) go on top of a variant; see [droidc.md](droidc.md),
[sdm845.md](sdm845.md) and [surface.md](surface.md). [hardware.md](hardware.md)
says which overlay, if any, a device needs.

## Notes per variant

- **Ribbon** is Harbor with GNOME Shell's mobile (phone and tablet) shell. That
  shell isn't merged upstream. The Fedora Mobility SIG packages it in the Copr
  [`@mobility/gnome-mobile`](https://copr.fedorainfracloud.org/coprs/g/mobility/gnome-mobile/),
  the same one Pocketblue's gnome-mobile desktop uses. `build_files/ribbon/`
  runs Harbor's install script, so Ribbon gets Harbor's GNOME package set
  and GDM, then makes sure the Copr's `gnome-shell`, `gnome-shell-common`,
  `mutter`, `mutter-common` and `gnome-settings-daemon` replace Fedora's. Those five are the
  only packages the repository file
  (`system_files/ribbon/usr/share/dnf5/repos.d/gnome-mobile.repo`, kept in the
  image, signature checked) may provide, and its priority makes it win over
  Fedora's builds. GNOME Classic is removed, so GNOME is the only session. The
  on-screen keyboard is GNOME Shell's own, and the Copr's shell ships the phone
  policy (modal dialogs maximised, power button blanks the screen).
  **Risk:** the Copr tracks an out-of-tree fork, so a Fedora GNOME update can
  land before the Copr catches up, and the Copr can change or stop building.
  `build_files/ribbon/90-checks.sh` fails the build, so nothing publishes, if
  those five aren't the Copr's (vendor, signing key), aren't one build, or
  aren't the same GNOME major version as the Fedora `gnome-session`, `gdm`
  and `gnome-control-center`, or if `dnf check` finds a problem. Bootc images
  update as a whole image, so an installed Ribbon moves to a newer shell with
  the next image, not with `dnf`. The login screen is GDM, running the mobile
  shell as its greeter; how it behaves on a phone is not yet tested on a
  device. The Droidc and SDM845 overlays for Ribbon aren't built yet.
- **Harbor**, **Hooded**, **Ribbon**, **Acrophoca** and **Enaliarctos** use Bazaar, not GNOME Software, as their
  software center, and so do their droidc and device overlays. It is part
  of the image, so it works on first boot and under droidc (no systemd).
  `build_files/gtk-bazaar.sh` installs Fedora's `bazaar` if there is one;
  Fedora 45 has none, so it comes from the
  [ublue-os packages Copr](https://copr.fedorainfracloud.org/coprs/ublue-os/packages/)
  through `build_files/bazaar.repo`: GPG-checked, limited to `bazaar`, and
  removed again after the install. Ringed, Harp, Elephant, Leopard and
  Monk are unchanged.
  - Harbor (and so Ribbon, which runs Harbor's install) leaves `gnome-software` out of its `gnome-desktop` group
    install, where Fedora lists it as mandatory. If another package still
    pulls it in, the build log names the packages that require it and the
    launcher gets `NoDisplay=true`.
  - Bazaar is the default for `.flatpakref` files and `appstream:` links
    (`/usr/share/applications/mimeapps.list`). Its desktop file doesn't
    claim `.flatpakrepo`, so those have no default handler; add a remote
    with `flatpak remote-add`.
  - Bazaar is a favorite in the GNOME dash on Harbor and Ribbon (in GNOME
    Software's old place) and in Hooded's Phosh favorites (added to Phosh's defaults, and
    in droidc's own list). Launchers that aren't installed are dropped.
  - OS updates are unchanged: `bootc-fetch-apply-updates.timer` stays
    enabled (the build checks it). Bazaar only manages Flatpaks.
  - The build checks that Bazaar's desktop file exists, that GNOME Software
    has no visible launcher, that favorites are installed desktop files and
    that Bazaar handles the types above (`build_files/check-gtk-desktop.py`,
    tested by `tests/gtk-desktop.py`).
- **Ringed** installs Fedora's `kde-desktop` group and Discover with
  Flatpak, with Flathub as a system remote. Its login screen is Plasma
  Login Manager, as on Fedora KDE 45.
- **Hooded** uses greetd with phrog, a Phosh-styled login screen that
  supports multiple users without GDM's GNOME Shell greeter. Phosh is
  the only desktop session. gnome-keyring is the Secret Service, unlocked
  at login through PAM. The login screen is on tty1, in place of the
  kmscon console Fedora puts there; the other VTs keep it.
- **Acrophoca** and **Enaliarctos** are the retro seals, named for fossil
  pinnipeds. Each recalls a style and copies nothing: the icons, pointers,
  wallpapers and themes are our own work, drawn by scripts in
  `build_files/<name>/theme/` and under this repository's license, in
  Pinniped's colors. Keep other systems' names, artwork, fonts and sounds out
  of them.
  - **The login screen** is shared. greetd starts labwc with one small login
    window (`system_files/retro-greeter/`, installed by
    `build_files/retro-greeter.sh`), drawn in the seal's theme. It lists the
    people and sessions on the machine and remembers who logged in last. A
    seal says how it looks in
    `/usr/share/pinniped-os/retro-greeter/seal.conf`.
  - **The lock screen** is gtklock, in the seal's theme.
  - **They are tested at the screen.** An image with a `desktop` list in
    `images.toml` is booted in a VM in CI, where `tests/vm/boot.sh` types a
    password at the login screen, checks that each program in the list is
    still running a while later, then opens and closes a Flatpak. The
    pictures it takes are kept as an artifact of the run. This runs on
    x86_64, whose build machines can run a VM at full speed.
- **Acrophoca** is Xfce's own Wayland session on labwc, package by package
  rather than Fedora's `xfce-desktop` group, which brings LightDM and X11
  parts. Its labwc is Fedora's, rebuilt with one patch that draws the raised
  edges of its window frames (`build_files/acrophoca/labwc/`). If a labwc
  update stops the patch from fitting, the build warns and ships Fedora's
  labwc with flat frames. On a machine with a touch screen an on-screen
  keyboard (Squeekboard) runs too. It comes up by itself when there is no
  keyboard, and the On-Screen Keyboard entry in the menu shows or hides it.
  Xfce calls its Wayland session experimental.
- **Enaliarctos** is wlmaker, a Wayland window manager after Window Maker, with
  Xfce's file manager, terminal and editor, and waybar for the clock, network,
  volume and tray. wlmaker is young and has some gaps
  ([its list](https://github.com/phkaeser/wlmaker/blob/main/doc/FEATURES.md)):
  - It ignores touch screens, so there is no `-droidc` image and no tablet.
  - It has no place for minimized windows yet. Our build of it
    (`build_files/enaliarctos/wlmaker/`) rolls a window up into its title bar
    instead, and gives GTK 3 programs the same frame as the rest. If the patch
    stops fitting, the build warns and ships Fedora's wlmaker without these.
  - Its settings are text files: copy them from `/etc/xdg/wlmaker/` to
    `~/.config/wlmaker/` to change the dock, the menu or the keys.
- **Harp** installs `plasma-mobile`, the modem and sensor stack shared with
  Hooded, and the Kirigami phone apps Fedora packages. The build fails
  without an on-screen keyboard or a Plasma Mobile session. The Plasma
  desktop session is removed so SDDM always starts Plasma Mobile. Its
  plasma-nm is Fedora's, rebuilt with one fix
  (`build_files/harp/plasma-nm/`): without it the shell crashes under droidc
  whenever Android is on Wi-Fi
  ([#393](https://github.com/Pinniped-OS/factory/issues/393)). Drop it once
  Fedora's has the fix.
- **Elephant** installs `plasma-bigscreen` and, where Fedora has them, the
  remote control and media apps. The build fails without a Bigscreen
  session, and the Plasma desktop session is removed so SDDM always starts
  Bigscreen. Fedora 45 doesn't package the remote control service or the
  Aura browser and Plank player apps yet.
- **Caspian** runs the LuneOS card shell: webOS's cards, gestures, launcher,
  notifications and status bar, kept going by the webOS-ports project.
  Fedora ships none of it, so the shell (`luna-next-cardshell`), its Qt 6
  Wayland compositor (`luna-surfacemanager`) and the webOS services under
  them come from Pinniped-OS/packages ([packages.md](packages.md)). It is
  experimental, and differs from the other variants in several ways:
  - **No web apps.** LuneOS's apps, its launcher's contents and its
    first-use setup are web apps that need LuneOS's web app manager on a
    patched Chromium, which is not packaged (factory#101). The shell waits
    for that manager's bus name before it shows anything, so
    `webappmanager-stub` registers the name and runs nothing. What you get
    is the shell itself: status bar, search, card view, launcher and dock,
    with nothing to launch from them yet.
  - **No login.** There is no display manager and no session to choose.
    systemd starts the services and the compositor on tty1
    (`surface-manager.service`), as root, as LuneOS does. A console is on
    the other VTs.
  - **ConnMan and oFono**, not NetworkManager and ModemManager: the shell's
    network and signal indicators talk to those two. NetworkManager and
    systemd-resolved are masked, and `/etc/resolv.conf` points at ConnMan's
    DNS proxy. Wired networks come up by DHCP; `connmanctl` sets up Wi-Fi.
    `webos-telephonyd` gives the shell SIM, signal and mobile data state
    from the two; without a modem it reports no SIM.
  - **The display size is detected** at each start
    (`com.webos.surfacemanager.autoGeometry` in configd): the compositor
    takes the first connected display's preferred mode. Rotation and
    scale are per device and are not set. The compositor draws straight
    to the display with Qt's eglfs, opaque
    (`WEBOS_COMPOSITOR_ALPHA_BUFFER=0`), so it also works where the
    display only takes XRGB8888, such as a VM's virtio-gpu. Without a GPU
    driver it renders in software. Qt Quick's depth buffer is off
    (`QSG_NO_DEPTH_BUFFER=1`): with it on, the shell was black in a VM,
    for a reason not yet found (packages#112).
  - **It behaves like a phone when idle**: the display dims and turns
    off after two minutes, the lock screen comes up, and the machine
    suspends. That includes a VM, which then needs a wake-up from its
    host. A machine with no battery is left running; one whose battery
    runs flat is powered off.
  - **Hardware goes through Nyx**, webOS's portability layer
    (`nyx-modules`): battery, charger, keys, LEDs, suspend. Its modules
    look for their devices themselves; `/etc/nyx.conf` names them for a
    device where that guess is wrong.
  - **Qt.** The compositor uses Qt's private API and only runs on the Qt it
    was built with, so a Fedora Qt update stops Caspian's build until the
    packages are rebuilt ([packages.md](packages.md)).
  `build_files/checks.sh` fails the build if a service the shell waits for
  is not enabled or has no bus role, if NetworkManager is not masked, if
  the compositor would share tty1 with a console, or if the Nyx modules or
  the wallpaper are missing. The wallpaper is Pinniped's, under the path
  the shell's default preference names.
  Under droidc (`caspian:45-droidc`) none of the above about boot, the
  network and the display holds: the services and the shell are user
  units, and the compositor is a window in Selkie's
  ([droidc.md](droidc.md), "Caspian").
- **Leopard** is a scaffold. Steam starts in Big Picture under gamescope
  from `/usr/libexec/pinniped-os/gamescope-session`. On x86_64 it comes
  from Fedora's own `rpmfusion-nonfree-steam` repository. On aarch64 the
  Steam client is still x86, so it runs under FEX (Fedora's `fex-emu` and
  its x86 root filesystem) from Valve's own launcher package, the stack
  DroidDeck uses on Android handhelds. Games then run through Valve's
  arm64 Proton or FEX. The full gamescope session (return to
  desktop, Steam Deck tuning) is
  [packages#2](https://github.com/Pinniped-OS/packages/issues/2), and the
  handheld target is [#16](https://github.com/Pinniped-OS/factory/issues/16).
  Its handheld packages come from Terra and a Copr; see below.

## XR

XR (VR and AR) is not shipped yet. The research in
[#15](https://github.com/Pinniped-OS/factory/issues/15) found no need for a
separate XR image: the plan is an opt-in XR package set on Harbor. As the
first step, the `XR packages` workflow (`.github/workflows/xr-packages.yml`)
checks that the packages in `build_files/harbor/xr-packages.txt` (`monado`,
`wivrn`, `opencomposite`, `envision`, `openxr`) still resolve on the Fedora
release in `images.toml`, on x86_64 and aarch64, with `dnf install
--assumeno`. It runs weekly, by hand and on pull requests that touch the list.
It does not install or test anything on hardware. `xrizer` and ALVR are not
in Fedora and are not on the list.

## Leopard's third-party packages

Leopard takes the handheld packages Bazzite uses from two repositories
outside Fedora ([#117](https://github.com/Pinniped-OS/factory/issues/117)).
Fedora 45 packages none of them. Everything else, including Mesa, Xwayland,
WirePlumber, BlueZ, gamescope and MangoHud, comes from Fedora.

| Package | Source | License (RPM `License` tag) | x86_64 | aarch64 |
| --- | --- | --- | --- | --- |
| `inputplumber` | Terra | GPL-3.0-or-later | yes | yes |
| `powerstation` | Terra | GPL-3.0-or-later, with MIT, Apache-2.0 and other Rust crate licenses | yes | yes |
| `steamos-manager-powerstation` | Terra | MIT, with Apache-2.0 and other Rust crate licenses | yes | no: needs the `steam` RPM |
| `gamescope-session` | Terra | MIT | yes | yes |
| `gamescope-session-steam` | Terra | MIT | yes | no: needs the `steam` RPM |
| `gamescope-session-ogui-steam` | Terra | GPL-3.0-only | yes | no: needs the `steam` RPM |
| `opengamepadui` | Terra | GPL-3.0-or-later | yes | yes |
| `powerbuttond` | Terra | BSD-2-Clause | yes | yes |
| `jupiter-fan-control` | ublue-os/bazzite Copr | MIT | yes | no: no aarch64 chroot |
| `galileo-mura` | ublue-os/bazzite Copr | MIT | yes | no: no aarch64 chroot |
| `jupiter-hw-support` | ublue-os/bazzite Copr | | no: not published under this name | no |
| `steamdeck-dsp` | ublue-os/bazzite Copr | GPL-2.0 | no: needs `ladspa-noise-suppression-for-voice` | no |

The build enables none of their services itself. `powerstation` ships a
systemd preset that enables `powerstation.service`; the others stay
disabled. On x86_64 GDM also lists Terra's two Steam gamescope sessions next
to Pinniped's own.

On aarch64 Steam is Valve's launcher under FEX rather than an RPM, so the
Steam gamescope sessions can't install there. The build prints a
`Leopard: skipping <package> on <arch>: <reason>` line for every package it
leaves out.

- **Terra** (Fyra Labs, `https://repos.fyralabs.com/terra45`). RPMs are
  signed with the Terra 45 key, fingerprint
  `C2AC 0212 4AF1 14F0 8659 2E3C 8DDE 7D14 C1C2 3D8C`. The vendored key is
  byte for byte the one in Fedora's own `distribution-gpg-keys` package and in
  Terra's `terrapkg/packages` repository on GitHub. Terra's metadata isn't
  signed. Each Fedora release has its own Terra key, so moving to Fedora 46
  needs that key vendored and pinned, or the build stops.
- **ublue-os/bazzite Copr** (`https://copr.fedorainfracloud.org/coprs/ublue-os/bazzite/`).
  RPMs are signed with the project's Copr key, fingerprint
  `8560 F745 E51C A98A 2DBF 3221 545A B72F CAB8 B8EA`, which expires on
  2030-12-16. Copr generates one key per project and publishes it nowhere
  else, so the only thing vouching for it is the Copr backend's HTTPS
  certificate at the time it was vendored. The project builds Fedora 45 for
  x86_64 only.

How the build uses them (`build_files/leopard/20-handheld.sh`, with the
repositories, allowlists and pinned fingerprints in
`build_files/leopard/lib/third-party.sh` and the keys in
`build_files/leopard/keys/`):

- Each repository has an `includepkgs` allowlist of exactly the packages
  above, so dnf can't see anything else in it: not as a dependency, not as a
  replacement for a Fedora package. Dependencies come from Fedora.
- The repositories exist only in a scratch `reposdir` under `/tmp` during the
  build, never in `/etc/yum.repos.d`, and their metadata cache with them.
- The build checks each vendored key's fingerprint, downloads the packages,
  runs `rpm -K` on each against a keyring holding only that repository's
  pinned key, then installs those files.
- The keys are not imported into the image's RPM keyring, so the shipped
  image doesn't trust Terra or the Copr for anything installed later.

`build_files/leopard/90-checks.sh` fails the build unless every installed
package signed by either key is on that repository's allowlist and is the
exact file that passed `rpm -K`, and no repository file, key, release package
or dnf cache for them is left in the image. CI uploads each Leopard build's
package list (`packages.txt`, with each package's signing key in
`signers.txt`) as the `packages-leopard--<arch>` artifact.

## Names not yet used

New variants take the name of another pinniped species. Pick one that hints
at what the variant is for, and add it to this table in the same change.
