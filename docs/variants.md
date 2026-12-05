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

Every variant is built from the same shared base (`build_files/shared/`):
Homebrew, the dev tools and the update and signing setup. No variant ships
Claude Code; `build_files/checks.sh` fails the build if one does.

Each variant is one `[images.<name>]` entry in `images.toml`, one
`build_files/<name>/` directory and, where it needs files,
`system_files/<name>/`. Platform and device overlays (for example
`harbor:45-droidc`) go on top of a variant; see [droidc.md](droidc.md) and
[sdm845.md](sdm845.md).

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
- **Harbor**, **Hooded** and **Ribbon** use Bazaar, not GNOME Software, as their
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
  at login through PAM.
- **Harp** installs `plasma-mobile`, the modem and sensor stack shared with
  Hooded, and the Kirigami phone apps Fedora packages. The build fails
  without an on-screen keyboard or a Plasma Mobile session. The Plasma
  desktop session is removed so SDDM always starts Plasma Mobile.
- **Elephant** installs `plasma-bigscreen` and, where Fedora has them, the
  remote control and media apps. The build fails without a Bigscreen
  session, and the Plasma desktop session is removed so SDDM always starts
  Bigscreen. Fedora 45 doesn't package the remote control service or the
  Aura browser and Plank player apps yet.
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

## Names not yet used

New variants take the name of another pinniped species. Pick one that hints
at what the variant is for, and add it to this table in the same change.
