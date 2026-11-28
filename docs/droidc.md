# The droidc overlay: `monk:45-droidc`

`ghcr.io/pinniped-os/monk:45-droidc` is Monk tuned to run under
[droidc](https://github.com/droidc-dev/droidc) in
[Selkie](https://github.com/droidc-dev/Selkie) on Android. Its first job is
testing: load it in Selkie, open the terminal, run `claude-tester`, and a
Claude Code session starts inside the guest, able to poke at droidc and
Selkie from the inside.

## What droidc already does, so the image doesn't

| droidc behaviour | What it means for the image |
| --- | --- |
| Drops `/boot`, `/usr/lib/modules`, `/usr/lib/firmware`, kernel and UKI files at unpack | Nothing to strip for correctness. The kernel stays so the image is still a valid bootc image and `bootc container lint` passes; it only costs download size. |
| Runs the guest under proot as the app uid, `/usr` read-only, no systemd as PID 1 (`supervise` starts D-Bus; `--systemd=on` runs `systemd --user` through its cgroup shim) | No systemd units to add or mask. Everything a tester needs has to be in the image, because `dnf install` can't change `/usr` there. |
| Binds its own binary at `/usr/bin/droidc` | The image must not ship one. The build fails if anything puts a file there. |
| Pulls by platform from the multi-arch index (`uname` machine) | One tag, `aarch64` and `x86_64` (the Android emulator) in one index. |
| Keeps `/var` and `/home` outside the deployment, merges `/etc` 3-way | Sign-ins and work in `~` survive image upgrades and rollbacks. Settings go in `/etc/profile.d` so local edits survive too. |
| `droidc open` hands a link to Android's browser; `droidc adb` reaches this device through Wireless debugging | The image adds `BROWSER`, `xdg-utils` and `android-tools` so both work from the terminal. |

## What the overlay adds

- **Claude Code**, from the official npm package `@anthropic-ai/claude-code`
  (dist-tag `stable`), installed at build time into `/usr`. The package
  installs the native binary for the architecture. The auto-updater is off
  (`DISABLE_AUTOUPDATER=1`): Claude Code updates with the image, which
  rebuilds daily.
- **Dev tools**: git, gh, jq, ripgrep, fd, make, gcc, pkgconf, nodejs and
  npm, python3, android-tools, xdg-utils, openssh-clients, on top of Monk's
  git-core, tmux, vim, htop and distrobox.
- **`claude-tester [DIR] [-- CLAUDE_ARGS...]`**: makes `~/tester` (or DIR),
  drops in a `CLAUDE.md` that tells the session where it is running (proot,
  app uid, read-only `/usr`, which droidc commands exist, how to report), and
  starts `claude`. An existing `CLAUDE.md` is never overwritten.
- **`BROWSER=/usr/libexec/pinniped-os/droidc-browser`** when `/usr/bin/droidc`
  is there, so Claude Code's sign-in link opens in Android's browser.
- A `Terminal=true` desktop entry, *Claude Tester*, so Selkie's Apps tab
  lists it.

No account, token, API key or setting is baked in. The tester signs in
inside the session; the sign-in is stored in the container's home directory.

## Loading it in Selkie

1. In Selkie, create a container (or change the image of one) and choose a
   custom image: `ghcr.io/pinniped-os/monk:45-droidc`.
2. Selkie checks the signature first. Until droidc trusts Pinniped OS (see
   below), the check fails and Selkie offers to install it unchecked; the
   container is then marked Unsigned.
3. Open the terminal and run `claude-tester`. Sign in when asked.

The ghcr.io package has to be public before Selkie can pull it anonymously
(factory#20).

## Open questions

- **Trust.** droidc's default policy trusts only Bluefin LTS. Pinniped OS
  needs either a cosign key (factory#20) and a `keys` entry for
  `ghcr.io/pinniped-os/*`, or keyless signing from this repo's workflow and a
  `keyless` entry with this repo's subject, added to droidc's default policy.
- **Download size.** Keeping the kernel and firmware keeps the image a valid
  bootc image. Dropping them for `-droidc` tags would cut the download but
  needs `bootc container lint` relaxed for those tags.
- **Selkie's catalog.** Selkie lists Monk as a tuned variant with no address
  yet. Pointing it at `ghcr.io/pinniped-os/monk:45-droidc` is a Selkie change.
- **Terminal apps.** Selkie's Apps tab lists `Terminal=true` entries but
  can't open them yet, so *Claude Tester* starts from the terminal for now.
- **Harbor.** `harbor:45-droidc` (GNOME with droidc's session labels) comes
  after this, once Monk's overlay is settled.
