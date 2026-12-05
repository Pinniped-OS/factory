# Variants

Every Pinniped OS image is named for a pinniped. These names are final
(settled in [#6](https://github.com/Pinniped-OS/factory/issues/6)).

| Name | Image | What it is | Form factor | Arches | Login |
| --- | --- | --- | --- | --- | --- |
| Monk | `monk` | Terminal only, no desktop | servers, VMs, containers, droidc | x86_64, aarch64 | console |
| Harbor | `harbor` | GNOME desktop | desktop, laptop, tablet | x86_64, aarch64 | GDM |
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

- **Harbor** and **Hooded** bake in Bazaar as their Flatpak app store,
  including on droidc and device overlays. Fedora's package is preferred;
  otherwise Bazaar comes from the ublue-os packages Copr, restricted to
  `bazaar`. GNOME Software is hidden if another package requires it;
  the build log lists installed packages requiring it. OS updates still
  use the enabled bootc update timer (droidc has no systemd).
  Bazaar handles `.flatpakref` files and `appstream:` links. It does not
  currently support opening `.flatpakrepo` files, so they are not assigned
  to it; add those remotes with `flatpak remote-add` instead.
- **Ringed** installs Fedora's `kde-desktop` group and Discover with
  Flatpak, with Flathub as a system remote. Its login screen is Plasma
  Login Manager, as on Fedora KDE 45.
- **Hooded** uses greetd with phrog, a Phosh-styled login screen that
  supports multiple users without GDM's GNOME Shell greeter. Phosh is
  the only desktop session.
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
