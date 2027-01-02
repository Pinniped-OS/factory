# The Debian lane (Debian forky)

The factory builds on two bases: Fedora, the default, and Debian, added for
bootc targets Fedora doesn't build (32-bit ARM first, and Lomiri for
Weddell, factory#179). Seals stay the same on either base: Monk is Monk.
The tag carries the base's release word, `monk:forky`, with the alias
`monk:debian` ([tags.md](tags.md)).

Status: `monk:forky` is published for armhf only, signed with the factory
key. amd64 and arm64 are built, installed and booted on every pull request
but not published yet (see "Publishing" below). It is not in the image
catalog yet. `weddell:forky` (Lomiri, amd64 and arm64) is built, installed
and booted the same way, and published from main once both have booted (see
"Publishing" below). The tags for Selkie on Android, `weddell:forky-droidc`
and `monk:forky-droidc`, are published.

## Why Debian

Fedora dropped ARMv7 in Fedora 37, and freedesktop-sdk (the BuildStream
base looked at in factory#2) no longer builds an armv7 target. Debian still
builds armhf, ships systemd, ostree, composefs and EFI systemd-boot for
every arch the lane builds, and bootcrew already builds bootc images on
Debian.

## Where it is set up

- `images.toml`: `[bases.debian]` holds the release word (`forky`), the
  pinned digest of `docker.io/library/debian:forky`, the arches the base
  builds (`x86_64`, `aarch64`, `armv7`) and the Containerfile. An entry
  opts in with `base = "debian"`, as `[images.monk-debian]` does, and takes
  every base setting from that table, never from Fedora's `[defaults]`.
  `apt_snapshot = "20261203T000000Z"` on a Debian entry (or the base)
  installs from that snapshot.debian.org date instead of the live suite.
- `matrix.py` puts Debian entries on their own `debian=` line, so the
  Fedora jobs never see them. `test_bases.py` checks that the Fedora
  entries' matrix, tags and catalog don't change because of them.
- `debian/`: the image. `Containerfile`, `build.sh` (packages, kernel,
  dracut initramfs with bootc's composefs root setup, signature policy,
  os-release, bootc filesystem layout), `bootc/` (bootc's source build and
  patch), and the per-arch kernel console arguments in `kargs/`.
- `build_files/<image>/install.sh`: what an image other than Monk adds to
  the shared build. `debian/build.sh` runs it.
- `tests/debian/`: the install and boot gate.

## What it builds

1. bootc from a pinned release (`BOOTC_VERSION`), built on the build
   machine's own arch: natively for amd64 and arm64, cross for armhf
   (`armv7-unknown-linux-gnueabihf`). `bootc/arm32-efi.patch` adds two
   lines that let `bootc install` lay out an EFI disk on 32-bit ARM
   (factory#142); it changes nothing on the other arches.
   `bootc/arm32-ino.patch` converts an inode number to libc's `ino_t`,
   which is 32 bits on armv7, so v1.17.6 builds there; on the other arches
   it is a no-op. Its toolchain and source build are separate layers,
   cached per arch.
2. The image: Debian's kernel for the arch (`linux-image-amd64`, `-arm64`
   or `-armmp`), systemd, systemd-boot, a dracut initramfs with bootc's
   composefs root setup, Monk's shared CLI tools as far as Debian has them
   for the arch, the `ghcr.io/pinniped-os` signature policy, and the bootc
   filesystem layout.
3. `bootc container lint` runs last.

Flatpak and [Flathub](../README.md#flathub) are on amd64 and arm64, set up
as on the Fedora images, and not on armhf, because Flathub has no apps for
32-bit ARM.

Left out on purpose for now: Homebrew (no 32-bit ARM support; the `-droidc`
images have it), distrobox, fwupd and podman. bootc v1.17.6 and
later run podman only for logically bound images and unified storage, which
these images don't use, so updates work without it. bootc v1.17.5 ran it on
every `bootc upgrade` and `bootc switch`, so a disk installed from a v1.17.5
image can't update and needs a reinstall (factory#329).

## Weddell

`[images.weddell]` adds Lomiri to the shared build (factory#179): the shell,
its login screen under LightDM, the on-screen keyboard, NetworkManager,
PipeWire and the core apps.

Lomiri is due to leave forky on 10 January 2027, so Weddell installs from the
snapshot.debian.org date in its `apt_snapshot`, and the base image's packages
are moved to that date first. The build stops unless `lomiri` is the expected
version and comes from that snapshot. The cost: a snapshot gets no security
updates until the date moves. Move it, or drop it, once Lomiri is off
Debian's autoremoval list.

`boot_unit` names the unit the boot test waits for besides the console login,
`lightdm.service` here. A graphical image's boot also gets a display
(virtio-gpu, no acceleration), and once that unit has started the screen must
show more colours than a text console has (`tests/debian/screen.py`, through
QEMU's `screendump`): Lomiri's greeter drew on a KMS display with software
rendering. The frame is in the job's artifact as `boot.ppm`. It doesn't show
that a login works.

The screen is only checked with KVM, which CI's x86_64 runners have and its
arm64 runners don't: Lomiri gives Mir ten seconds to start and aborts
otherwise, and under emulation that is too few. The boot test says when it
skipped the check.

A second boot goes past the login screen (`WANT_SESSION=1`). A user is added
to that boot only, through systemd credentials, and LightDM logs them in.
The test passes when Lomiri's unit in that user's session is active, is still
active a minute later with no restart, has a `lomiri` process, and the screen
has drawn. The job's log has the session's units and its warnings, counted.
It needs KVM too, so it runs for amd64 only. It shows the shell starts and
stays up; it doesn't press a key, open an app or unlock anything.

Weddell's qtmir also carries two commits from qtmir's merge request 197, so
Lomiri draws on a display with no hardware GL. Without them it runs and the
screen stays empty, which is what the boot test's VM has: a display with no
3D. Drop the patch once Debian's qtmir has the fix.

### In Selkie

`weddell:forky-droidc` is built by the Containerfile's `droidc` stage, from
the same scripts without a kernel or bootc. `debian/droidc.sh` adds what the
Fedora overlay does ([droidc.md](droidc.md)): the login script, Homebrew,
`adb` and no locking. `build_files/weddell/droidc.sh` then makes Lomiri work
in a window of Selkie's compositor:

- Mir draws through its Wayland platform, and Lomiri's own display is
  `lomiri-0`, since Selkie's is `wayland-0`.
- Lomiri's size follows Android's display scale (`GRID_UNIT_PX`).
- Android turns the window, so a device profile, `selkie`, stops Lomiri from
  turning itself as well.
- Weddell's own qtmir (`build_files/weddell/qtmir/`, in both images) has a
  patch so Lomiri redraws at the new size when the window turns, folds or
  splits. Without it half the screen stays black. Drop it once Debian's
  qtmir has the fix.
- Mir's Wayland platform is Weddell's own build too
  (`build_files/weddell/mir/`, in this image only). Debian's crashes Lomiri
  when the window changes size twice in quick succession, which it does each
  time Selkie's control bar or the keyboard comes and goes
  ([#403](https://github.com/Pinniped-OS/factory/issues/403)). Only that
  module is rebuilt, and put in Debian's package. Drop it once Debian's Mir
  has the fix.

Its rows are in `matrix.py`'s `build` list with the other `-droidc` images,
so the droidc gate blocks merging for it as it does for them.

## Monk in Selkie

`[images.monk-debian-droidc]` is `monk:forky-droidc` (alias
`monk:debian-droidc`): the shared build with `debian/droidc.sh` and nothing
else, no kernel and no bootc, terminal only. It is for devices Fedora has no
build for. Selkie's watch app runs on 32-bit ARM, which most Wear OS watches
are, and the watch image (Baikal, factory#300) will be built on this.

It is published for armhf, arm64 and amd64, through the droidc gate
([32-bit ARM under droidc](#32-bit-arm-under-droidc)).

## Baikal, the watch image

`[images.baikal-droidc]` is `baikal:forky-droidc` (factory#398): the shared
build, `debian/droidc.sh`, and AsteroidOS's watch shell, `asteroid-launcher`,
for Selkie on Wear OS. There is no bootable Baikal yet
([factory#400](https://github.com/Pinniped-OS/factory/issues/400)).

Debian packages neither the shell nor the Nemo libraries under it, so the
Containerfile's `baikal-shell` stage, which only a Baikal build runs
(`packages-baikal`), builds them from source
(`build_files/baikal/shell/`): 25 components at the commits AsteroidOS pins
in meta-asteroid, with the patches its recipes list. `components.tsv` is the
list; to move a pin, change the commit there. The stage strips the result and
leaves out headers and tests. `spikes/baikal/` runs the same stage and has
what was learned getting it to draw.

`build_files/baikal/install.sh` adds Qt's QML modules and Mesa, and
`build_files/baikal/droidc.sh` makes the shell work in a window of Selkie's
compositor:

- The session is `/usr/libexec/pinniped-os/baikal-session`, named in
  `/usr/share/wayland-sessions/asteroid.desktop`.
- The shell is a compositor for its own apps. Its display is `baikal-0`,
  since Selkie's is `wayland-0`.
- The shell shows its window only once mce, Nemo's hardware daemon, says the
  display is on. Android owns the display, so a stand-in
  (`baikal-mce`, from `shell/mce-stand-in.c`) answers "on" on the system bus.
  The session starts it, since droidc's system bus doesn't start services on
  demand.
- `/etc/asteroid/machine.conf` says the screen is round.
- The shell's first-run setup is marked done: Android has the language, the
  time and pairing.

It is built for armhf (32-bit ARM, which most Wear OS watches are), arm64
and amd64. Selkie's watch app shows only a terminal until it has a graphical
session.

### 32-bit ARM under droidc

A Debian `platform = "droidc"` entry may list `armv7`
([factory#397](https://github.com/Pinniped-OS/factory/issues/397)). What
differs on armhf:

- Homebrew has no 32-bit ARM build, so the image has no seed and `brew`
  only says so. Nothing can be added to the image on the device.
- GitHub's `gh` has no armhf package and Debian testing dropped its own, so
  there is no `gh`.
- CI builds the image and runs the droidc gate on GitHub's arm64 runners.
  Most of their CPUs still run 32-bit ARM programs; on one that doesn't, the
  job does both under qemu-user, which is slower. droidc and its shims are
  built for armv7; Selkie's compositor, the gate's host, stays arm64.
- Baikal's shell took 96 minutes to compile under qemu-user, too long for the
  job. So its stage hands each compile to Debian's armhf cross compiler, which
  runs without emulation; the objects come out the same
  (`build_files/baikal/shell/fast-cc.sh`).

## The CI gates

`build.yml`, on every pull request, merge queue batch and push:

- "Check the Debian bootc stack" (`debian_packages.py`) looks up ostree,
  composefs, systemd-boot-efi and dracut in Debian's Packages index for
  every arch `[bases.debian]` lists. Adding an arch without them fails here.
- The `debian` job builds each Debian entry natively on amd64 and arm64
  runners, installs it to a disk with
  `bootc install to-disk --composefs-backend --bootloader systemd` inside a
  VM of that arch (`vm-install.sh`, which boots the image's own kernel and
  initramfs with the image as its root), then boots the disk under EDK2
  (OVMF on q35, AAVMF on aarch64 `virt`) with `boot-test.sh`. It passes at
  a login prompt as `pinniped`, under the image's own name, with `composefs.digest=` on the kernel
  command line and the image's own kernel. KVM when the runner has it,
  TCG otherwise.

For now the lane reports but doesn't block. Both jobs finish green even
when a step fails; the failed step shows in a warning and in the job's
summary table, and neither job is part of "CI passed". So the daily
build-failure issues don't cover the Debian lane yet: read the warnings.
Once the lane has proven itself, drop the `continue-on-error` lines and the
report steps in `build.yml` and add `debian-packages` and `debian` back to
"CI passed".

`arm32-spike.yml`, weekly, by hand, and on changes to these files or to the
Debian parts of `images.toml` (`debian_changed.py` decides, so Fedora digest
bumps don't start it), does the same for armhf on an x86_64 runner under QEMU, the
32-bit `virt` machine (Cortex-A15, 1 GB). It boots twice, once under EDK2
(AAVMF32, from `qemu-efi-arm`) and once under U-Boot's EFI
(`qemu_arm/u-boot.bin` from `u-boot-qemu`). EDK2 upstream is winding down
32-bit ARM and Debian may drop `qemu-efi-arm`; when the package is gone
the EDK2 boot is skipped with a warning and the U-Boot boot is the gate.
Then it boots the disk once more with 1 GB and runs `bootc switch` to the
same image with one label added, served from the runner's registry
(`mem-floor.sh` with `UPGRADE_CMD`). A disk that can't take an update fails
the job, so that image is never published (factory#329).
QEMU user emulation can't run the install: it lacks syscalls bootc needs
(setns from a multithreaded process, the new mount API, the fs-verity
ioctl). `boot-test-firmware.sh` tests the boot test's firmware and arch
choice with a fake QEMU, in seconds, in both workflows.

## Publishing

Only `arm32-spike.yml` publishes, and only on main, once the gate passes:
it pushes the armhf image by digest, tags it `forky`, `forky-YYYYMMDD` and
`debian`, signs it with the factory key, checks it with
`cosign verify --key keys/cosign.pub`, and pulls it back through the
image's own signature policy the way bootc will.

`build.yml` publishes a bootable image of the lane that has `publish = true`
in `images.toml`, which today is `weddell:forky` (amd64 and arm64), marked
`experimental` in the catalog. On main, the `debian` job exports each
architecture's image once it has installed and booted, and pushes it by
digest with no tag. `publish-debian` then signs each digest, tags the index
`forky`, `forky-YYYYMMDD` and `debian`, signs the index and checks every
signature. If either architecture didn't boot, nothing is tagged and the tags
stay on the last image that did. On pull requests and in the merge queue the
export runs and nothing is pushed.

Not yet done for these images: an SBOM and build provenance (the `sbom` and
`index-provenance` jobs read the Fedora lists), the vulnerability scan and
the release notes. What "booted" proves is what the boot test checks, no
more. No Weddell image has run on a physical device.

`matrix.py` still refuses `publish = true` for Monk: two workflows tagging
the same `monk:forky` would overwrite each other's index, so that moves in
one step, a job that puts the armhf, amd64 and arm64 digests into one index.

## Building locally

```bash
docker buildx build --platform linux/arm/v7 -f debian/Containerfile \
    --build-arg IMAGE_VERSION=forky.local -t localhost/monk:forky --load .
```
