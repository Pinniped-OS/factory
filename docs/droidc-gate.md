# The droidc gate

Every `-droidc` tag is built into a registry on the runner and started under
droidc by `tests/droidc-gate.sh` before it is pushed to ghcr.io (factory#45).
The gate does what Selkie does with the image and checks what a tester would
see. The droidc it uses is built from the commit in `tests/droidc.ref`; the
Selkie it follows is the commit in `tests/selkie.ref`.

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
   writable `/tmp`, `/run` and `/dev/shm`, its `resolv.conf`, `/etc/hostname`
   and `/etc/localtime` (America/Denver here), the shell spec's environment
   plus `TZ` and the adb socket, and droidc's shims.
4. **The user-services keeper** (`droidc user-services --systemd auto --stay`)
   brings up the session bus, as Selkie's keeper does.
5. **A terminal** (`droidc supervise -- bash -l`): the user is `selkie`, not
   root, with a writable home, the device's time zone, a runtime dir, a
   session bus and DNS. Homebrew's prefix is writable and a real
   `brew install hello` works and runs. `$BROWSER` hands links on, the dev
   tools and Flatpak are there, and Flathub is a remote.
6. **Apps on their own**, as Selkie's Apps tab opens them
   (`supervise --systemd auto -- argv`, with Selkie's environment): Text
   Editor, Files and the image's terminal (Ptyxis on Harbor, Console on
   Hooded). droidc must list each as openable on its own with an icon; each
   must open a window with the right app id, and its frame must not be blank.
   Before them, xdg-desktop-portal must answer on the session bus, and no app
   may give up on a portal call as it starts: GTK waits 25 seconds for each
   one, so an unanswered portal makes every app slow to open. When an app or
   the session shows nothing, the gate prints the guest's processes, the
   session bus names, the session compositor's own log lines and the
   keeper's log, and for an app launched in the session what the bus and
   systemd said about activating it.
7. **The session Selkie starts** on the image's first recommended device
   (`supervise --session --session-id … --width … --height … --scale 1`):
   Harbor's GNOME through droidc's screencast bridge, Hooded's Phosh nested in
   Selkie's compositor. It must show a frame that isn't blank, keep its shell
   running, and show each app launched in it the way the shell's launcher
   does: a D-Bus `Activate` call for apps that are DBusActivatable, `gio
   launch` on the session's own display for the rest. Each app must own its
   app id on the session bus. Phosh must not start on its lock screen (the
   guest user has no password to unlock it) or turn its screen off when idle
   (Android owns the screen, and Selkie loses the window); the gate reads
   both from the clients' Wayland calls.

Monk has no session, so it stops after the terminal.

## Selkie's compositor

A headless sway on the host listens at the guest's `/run/user/<uid>/wayland-0`,
where Selkie's compositor listens. Like Selkie's, it offers shared-memory
buffers only (pixman), so clients get no GPU path. `grim` reads its frames and
`swaymsg` lists its windows. The output is 1600x1000 for Harbor (a tablet) and
1080x2340 for Hooded (a phone).

A frame is blank when one colour covers more than 99% of it or it has fewer
than 16 colours (`tests/frame.py`). An app's window must also cover the
screen, and each app opened in the session must change at least 3% of it.

## Not covered

- The guest's `sudo`, which Selkie serves with `droidc spawn-server`.
- What Android hides: some `/proc` entries and SELinux.
- Sound, input and the GPU.
- Selkie's root mode (`droidc enter` as root).

## Selkie's picker

Until Selkie reads `catalog.json`, its picker uses a list of its own
(`ImageCatalog.tuned`). The signing job's "Catalog matches Selkie's picker"
step reads that list at `tests/selkie.ref` and checks that every Pinniped OS
image it offers is a signed `-droidc` entry in the catalog with the same name,
release and devices. A catalog image Selkie doesn't offer yet is a warning.

Moving `tests/selkie.ref` is how the factory follows Selkie: port any change to
`SessionChoice`, `appOpen` or the guest setup into `tests/selkie.py` and the
gate at the same time.

## Running it elsewhere

From a factory checkout, with sway and grim on the host for Harbor and Hooded:

```sh
tests/droidc-gate.sh ./droidc ghcr.io/pinniped-os/harbor:45-droidc screencast harbor-droidc
```
