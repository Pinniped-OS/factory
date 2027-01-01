# The droidc gate

Every `-droidc` tag is built into a registry on the runner and started under
droidc by `tests/droidc-gate.sh` before it is pushed to ghcr.io (factory#45).
The gate does what Selkie does with the image and checks what a tester would
see. The droidc it uses is built from the commit in `tests/droidc.ref`; the
Selkie it follows, and whose compositor it builds, is the commit in
`tests/selkie.ref`.

Every check runs, even after one fails, and the job fails at the end with the
whole list. The job's `droidc-gate-<image>--<arch>` artifact holds droidc's and
the guest's logs, the screenshots (`*.png`) and what droidc listed
(`sessions.json`, `apps.json`).

## What it checks

1. **The tag.** `droidc switch` unpacks it; it is Pinniped OS and doesn't ship
   its own droidc.
2. **The catalog and Selkie's choice of session.** The image's catalog entry
   (`.github/scripts/catalog.py`) names this tag and its session. For every
   device the catalog recommends the image for, the session Selkie would start
   there (`SessionChoice.choose`, ported in `tests/selkie.py`) has the
   catalog's renderer and is the image's default or one made for that device,
   not a fallback.
3. **The guest, as Selkie sets it up** (its proot mode, the one most phones
   use): the app uid named `selkie` with the shell spec's `HOME`, Selkie's
   writable `/tmp`, `/run` and `/dev/shm`, its `resolv.conf`, `/etc/hostname`,
   `/etc/hosts` and `/etc/timezone`, an `/etc/localtime` link in the image
   (America/Denver here), a `locale.conf` with the device's language where the
   image has it, the shell spec's environment plus `TZ`, `LANG` and the adb
   socket, and droidc's shims.
4. **The user-services keeper** (`droidc user-services --systemd auto --stay`)
   brings up the session bus, as Selkie's keeper does.
5. **A terminal** (`droidc supervise -- bash -l`): the user is `selkie`, not
   root, with a writable home, the device's time zone (from `$TZ` and from
   `/etc/localtime`), its hostname resolving, a runtime dir, a
   session bus and DNS. Homebrew's prefix is writable and a real
   `brew install hello` works and runs. `$BROWSER` hands links on, the dev
   tools and Flatpak are there, and Flathub is a remote. On 32-bit ARM
   (Debian armhf), which Homebrew and gh don't build for and Flathub has no
   apps for, brew must say so, and gh and Flatpak aren't wanted.
6. **Apps on their own**, as Selkie's Apps tab opens them
   (`supervise --systemd auto -- argv`, with Selkie's environment), each in a
   compositor of its own in app mode, as Selkie shows one: up to three of the
   desktop's own apps (Text Editor, Files and the terminal on GNOME and Phosh;
   Konsole, Dolphin or Discover on Plasma; Lomiri's calculator, clock and
   calendar on Weddell). An app that needs its desktop is tried only in the
   session; where fewer than two of the desktop's own apps open on their own
   (Lomiri's all need it), the first other apps that do are tried too. droidc
   must list each as available, and at least two must open on their own with
   an icon, open a window, and show a frame that isn't blank. Baikal skips
   this step, as Selkie's watch app has no Apps tab, and so do Leopard,
   whose game mode runs one client in gamescope, and Caspian, whose apps are
   web apps and whose web app manager isn't packaged.
   Before them, xdg-desktop-portal must answer on the session bus, and no app
   may give up on a portal call as it starts: GTK waits 25 seconds for each
   one, so an unanswered portal makes every app slow to open. A portal that
   can't start at all is reported on its own: apps then open at once, but
   without the portal's settings, file chooser or link opening. When an app or
   the session shows nothing, the gate prints the guest's processes, the
   session bus names, the session compositor's own log lines and the
   keeper's log, and for an app launched in the session what the bus and
   systemd said about activating it.
7. **The session Selkie starts** on the image's first recommended device
   (`supervise --session --session-id … --width … --height … --scale 1`):
   Harbor's and Ribbon's GNOME through droidc's screencast bridge; Hooded's
   Phosh, Harp's, Ringed's and Elephant's Plasma, Weddell's Lomiri,
   Leopard's gamescope (drawing vkcube on X11 in place of Steam, which would fetch
   itself from Valve), Baikal's AsteroidOS launcher and Caspian's LuneOS
   card shell nested in Selkie's compositor. It must show a frame that isn't blank, keep its
   shell running with the desktop's own `XDG_CURRENT_DESKTOP`, and show each
   app launched in it the way the shell's launcher does: a D-Bus `Activate`
   call for apps that are DBusActivatable, `gio launch` on the session's own
   display for the rest (the app's command where the image has no `gio`).
   Each app must own its app id on the session bus or run a process of its
   own. Phosh must not start on its lock screen (the
   guest user has no password to unlock it) or turn its screen off when idle
   (Android owns the screen, and Selkie loses the window); the gate reads
   both from the clients' Wayland calls.
   On Lomiri, its terminal and browser must also start and keep running
   without a QML load error, since a missing module shows only then
   (factory#402).
   The shell must stay up, as the same process, once droidc's link to
   Android runs beside it with a phone on Wi-Fi with a SIM, as in Selkie,
   since droidc's NetworkManager, ModemManager and UPower answer only with
   it (factory#393).
   The shell must also live through bursts of resizes a few milliseconds
   apart, as Selkie's control bar and Android's keyboard cause, as the same
   process (factory#403).
   A session made to run under droidc's own user manager too, where Selkie
   can't run the image's systemd --user (Caspian's, `DesktopNames=LuneOS`),
   is then started again on its own with `--systemd off`: it must show a
   frame that isn't blank, keep its shell running, and the user manager must
   start every one of its units.

Monk has no session, so it stops after the terminal.

## Selkie's compositor

Selkie's own compositor, built for Linux from `tests/selkie.ref`
(`selkie-compositor-headless`, beside droidc), listens at the guest's
`/run/user/<uid>/wayland-0`, as it does in Selkie. As in Selkie, a fresh one
starts for each app on its own, in app mode at Android's density, and one in
session mode for the session; the Linux build has no phone mode, which Selkie
gives a nested phone shell. Its stats count its windows, and its frames are
read back as PPM. The output is the screen of the image's first device in the
catalog: 1080x2340 at 2.625x for a phone, 1920x1080 at 2x for a TV, 1596x996
at 1.5x for a desktop window and at 2x for a tablet (rounded as Selkie rounds
a session's size), and 454x454 for a round watch, unrounded and with
`SELKIE_SCREEN=round`, as Selkie's watch app starts one.

A frame is blank when one colour covers more than 99% of it or it has fewer
than 16 colours (`tests/frame.py`). An app's window must also cover the
screen, and each app opened in the session must change at least 3% of it.

## Not covered

- The guest's `sudo`, which Selkie serves with `droidc spawn-server`.
- What Android hides: some `/proc` entries and SELinux.
- Sound, input and the GPU.
- Selkie's root mode (`droidc enter` as root).

## Selkie's picker

Selkie reads the signed `catalog.json` (`PinnipedCatalog`), and when it can't
fetch or verify it, or any signed droidc entry breaks one of its rules, it
drops the whole catalog and uses a list of its own (`ImageCatalog.tuned`).
`tests/selkie.py accepts` ports those rules. The signing job's "Catalog
matches Selkie's picker" step runs it on the catalog, and checks that every
Pinniped OS image Selkie's own list offers is a signed `-droidc` entry in the
catalog, by its tag or an alias such as `fedora-droidc`, with the same name
and devices. A catalog image Selkie's list doesn't offer yet, or lists for
other devices, is a warning. The catalog job runs `accepts --published`, which
also wants every entry's digest, before it publishes, so a catalog Selkie
would drop never goes out.

Moving `tests/selkie.ref` is how the factory follows Selkie: port any change to
`SessionChoice`, `appOpen`, `PinnipedCatalog` or the guest setup into
`tests/selkie.py` and the gate at the same time.

## Running it elsewhere

From a factory checkout, with `selkie-compositor` next to `droidc` for the
graphical images:

```sh
tests/droidc-gate.sh ./droidc ghcr.io/pinniped-os/harbor:45-droidc screencast harbor-droidc
```
