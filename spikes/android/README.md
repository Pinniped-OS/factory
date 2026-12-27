# Android (AOSP) bootc spike

An AOSP userspace as the payload of a bootc image, to find out whether
Android can be delivered, installed and updated the way the other seals are.
This is Android as the operating system the image boots, not Android running
as a guest on a Linux seal (Waydroid, redroid) and not a Linux seal running
on Android ([droidc](../../docs/droidc.md)).

Two AOSP userspaces have been tried, and a third is written for, chosen
with the `PAYLOAD` build argument:

- **redroid** (the default): redroid's AOSP 14 build. Needs no device
  emulation, but its SELinux userspace is stubbed out. Most of this page was
  written against it.
- **cuttlefish**: an unmodified Android 17 build of AOSP's own Cuttlefish
  virtual device, from AOSP's CI, SELinux intact. See
  [Stock AOSP](#stock-aosp-cuttlefish).
- **steller**: the product in
  [Pinniped-OS/aosp](https://github.com/Pinniped-OS/aosp), the seal the
  proposal describes, for QEMU and for real machines. Nothing has built it
  yet, so nothing here has run with it. [steller.md](steller.md) is how to
  build, boot and test it.

What a seal built on this would look like is proposed in
[docs/android-seal.md](../../docs/android-seal.md).

Nothing here is published. `images.toml`, `build.yml` and the catalog are
untouched, and there is no workflow yet: the results below are from a local
run.

## What it proves

On QEMU's x86_64 q35 machine under OVMF, without KVM:

- `bootc install to-disk --composefs-backend --bootloader systemd` installs
  the image: a GPT disk with an ESP and one ext4 root, the image in bootc's
  composefs repository with fs-verity on every object.
- systemd-boot starts Fedora's kernel with bootc's
  `composefs.digest=v1-sha512-12:<digest>` argument and the image's own
  `kargs.d` arguments.
- The image's initramfs runs bootc's own root setup
  (`/usr/lib/bootc/initramfs-setup`), which mounts the sealed composefs image
  read-only, then starts Android's `init` as PID 1. No systemd runs at any
  point.
- Android 14 boots to `sys.boot_completed=1` with `system_server`,
  SurfaceFlinger, SystemUI and the launcher running, on binder from Fedora's
  stock kernel.
- `bootc status`, run inside Android, reports the booted image, its digest
  and its fs-verity hash.

- `bootc switch` to a second image, run inside Android, pulls it from a
  registry and stages it. Android's init finishes the update at shutdown. The
  next boot runs the new image, keeps the first as the rollback, and still
  has a file written to `/data` before the switch.
- `bootc rollback` and a reboot bring the first image back, with `/data`
  intact.

With the Cuttlefish payload, by hand:

- Android 17 (userdebug) boots to the launcher with **SELinux enforcing**,
  the policy loaded by Android's own init, on the composefs root.
- `bootc switch` pulls and stages a new image while enforcing, Android's
  shutdown finishes it, and the next boot runs the new image, still
  enforcing, with `/data` intact.

`boot-test.sh` checks the redroid list over the serial console; the update steps
run when `SWITCH_TO` names a second image.

## How the pieces fit

| Piece | Where it comes from |
|---|---|
| Android userspace (default payload) | redroid's AOSP 14 build for x86_64, pinned by digest, used only as a prebuilt generic AOSP root filesystem. It is never run as a container. |
| Kernel | Fedora 45's `kernel`, unchanged. Binder is built in (`CONFIG_ANDROID_BINDER_IPC_RUST=y`; the C driver is off). |
| Initramfs | Built here: BusyBox, kmod, blkid, udev for one pass, and bootc's `initramfs-setup`. No dracut, and systemd is never PID 1. |
| Init | Android's `/init`, both stages. |
| bootc | Built from the release the Debian lane pins (v1.17.6), in a glibc `/usr` beside the Android root. |
| Bootloader | Fedora's `systemd-boot-unsigned`, installed by bootc. |
| Storage | bootc's composefs backend. Android's `/data`, `/cache` and `/metadata` are directories in bootc's `/var`. |

The image is the AOSP root with one layer on top. That layer adds `/usr`
(kernel, modules, bootc, skopeo, the util-linux tools bootc calls, glibc), the
links `/lib`, `/lib64` and `/sbin` into it, the empty directories `/var`,
`/run`, `/tmp`, `/sysroot` and `/boot`, and two files under `/system/etc`. It
changes one thing in the Android root: `/etc`.

## What Android breaks in bootc, and what the spike does about it

Each of these stopped the install or the boot until it was dealt with.

| Where | What happens | In the spike |
|---|---|---|
| `bootc container lint` | On the unchanged AOSP root, 11 of 15 lints pass. `sysusers`, `runtime-deps` and `buildah-injected` fail with "a path led outside of the filesystem": Android's `/etc` and `/bin` are absolute symlinks into `/system`. | Lint isn't run, and wasn't tried again after the `/etc` change below. |
| `bootc install`, generating the boot image | "Directory entry "etc" is not a subdirectory". composefs walks `etc/` and needs a directory. | `fix-etc.sh` makes `/etc` a directory of links into `/system/etc`. |
| `/etc` at boot | bootc binds a writable, 3-way-merged copy of `/etc` over the image's. Android's `/etc` is part of the read-only system image. | `[etc] mount = "none"` in `setup-root-conf.toml`: `/etc` stays in the sealed root. |
| Install environment | bootc calls sfdisk, mkfs and bootctl. An Android root has none, and its shell can't run at build time (bionic's linker is in an APEX). | bootc runs from the Fedora build stage with `--source-imgref`. |
| Root partition | A generic bootc image has no `root=`; systemd's gpt-auto generator finds it. | The initramfs finds it by GPT type with blkid. |
| Kernel modules | Android's `init.rc` empties `/proc/sys/kernel/modprobe`, so the kernel can't load a module on demand, and Android never reads `/usr/lib/modules`. | The initramfs loads everything up front: erofs, overlay, loop, FAT, virtio-net, FUSE. |
| Tools bootc calls by name | Android's toybox and e2fsprogs have `unshare`, `blkid`, `mount` and `findmnt` with other options. `bootc status` fails on each in turn. | Fedora's are in `/usr/bin`, and `pinniped-bootc` puts that first on `PATH`. |
| Bootloader detection | bootc reads an EFI variable to tell systemd-boot from GRUB. Android doesn't mount efivarfs, so bootc looks for GRUB's files and fails. | The initramfs mounts efivarfs. |
| Finding the ESP | bootc matches the partition UUID systemd-boot reports against `lsblk`, which reads partition UUIDs from udev's database. Android has ueventd, not udev: "ESP with uuid … not found". | The initramfs runs udev once over the block devices and leaves its database in `/run`. |
| `/etc` at update time | Android's init bind-mounts `/system/etc` over `/etc`. bootc compares the running `/etc` with the image's before it stages an update, and reports every directory as a merge conflict. | `pinniped-bootc` runs bootc in a private mount namespace with that mount taken off. |
| Staging an update | bootc runs `systemctl start bootc-finalize-staged.service` first and stops if it can't. | A `systemctl` in `/usr/bin` that accepts exactly that call and fails any other. |
| Finishing an update | `bootc-finalize-staged.service` finishes the update at shutdown, under systemd. | `pinniped-bootc.rc` runs the same command from Android init's `on shutdown`. |
| podman | bootc before 1.17.6 runs podman on every upgrade and switch. | bootc is built from v1.17.6. |
| CPU baseline | Android for x86_64 needs SSE4.2 and POPCNT, and bootc built from source uses instructions QEMU's default TCG CPU lacks. Both die with an illegal instruction. | The VMs run with `-cpu max`. Not an issue on KVM or real hardware. |
| SELinux | Off by default: `selinux=0`. | The `SELINUX` build argument turns it on; see [SELinux](#selinux). |

## What it doesn't cover

- **SELinux on a user build.** Enforcing works end to end on the Cuttlefish
  payload, but that is a userdebug build, and bootc borrows its `su` domain.
  A user build has no `su`; bootc would need a domain of its own.
- **No Android verified boot.** There is no AVB, vbmeta or dm-verity.
  Integrity is bootc's: fs-verity on each object, the image digest on the
  kernel command line. Nothing signs that command line here (no UKI, no
  Secure Boot).
- **No Android update machinery.** No `update_engine`, no A/B slots, no
  dynamic partitions. `/system`, `/vendor` and `/product` are directories in
  one composefs image, not partitions.
- **APEX updates.** The Cuttlefish payload mounts its 80 preinstalled
  `.apex` files through loop devices, off the composefs root, and that works.
  Installing a newer APEX into `/data` wasn't tried.
- **No graphics, input, audio or radio.** Both payloads render in software,
  and the Cuttlefish one composes to nothing at all. Nothing was looked at
  on a screen. Real hardware needs the
  mainline graphics stack (Mesa, a DRM hardware composer) built into AOSP.
- **Not a build from source.** A seal would need its own AOSP build, which is
  a different kind of work from anything else in the factory.
- **Only in QEMU**, without KVM. x86_64 for nearly all of it; the Cuttlefish
  payload was also booted on aarch64 ([below](#aarch64)).
- **Unsigned.** The image accepts any update (`insecureAcceptAnything`); a
  seal would carry the factory's signature policy.

## SELinux

Built with `--build-arg SELINUX=permissive` or `SELINUX=enforcing`, the image
boots with Android's policy loaded and, for `enforcing`, enforced from before
Android's init starts. Tried by hand, not by `boot-test.sh`.

What works, enforcing, on the composefs root:

- **bootc labels the image from Android's own file contexts.** `fix-etc.sh`
  lays `plat_file_contexts` and `vendor_file_contexts` out as a Linux policy
  store in `/etc/selinux`, and bootc's composefs backend writes the labels
  into the image at install and at `bootc switch`. Spot checks match
  (`surfaceflinger_exec`, `system_lib_file`, `vendor_hal_file`).
- **Fedora's kernel loads Android 14's policy.** It is version 30; the kernel
  reports one class and a few permissions it has that the policy doesn't.
- **Domains come from the labels.** Android's init runs as `u:r:init:s0` and
  each native service (`surfaceflinger`, `servicemanager`, `vold`, `netd`,
  `logd`, `installd`, …) in its own domain, and the policy is enforced
  against them: a tool in the `toolbox` domain is refused `init`'s binary.
- **Android boots.** `sys.boot_completed=1` with `enforce=1`, and the
  provisioning and home activities start.
- **bootc works.** `bootc status` runs under enforcement, and `bootc switch`
  from a permissive system to the enforcing image, and the reboot into it,
  worked.

What it took, in `selinux/pinniped.cil` (about 30 rules, compiled into the
policy by `build-linux.sh`):

- **The overlay mounter.** composefs is overlayfs. Mainline overlayfs
  repeats every open, map and execute of a lower file with the credentials of
  whoever made the mount, and SELinux checks that too. The mount is made in
  the initramfs, in the `kernel` domain, which Android's policy lets do next
  to nothing. So `kernel` is allowed to read and execute every file type.
  Android's overlayfs mounts avoid this with `override_creds=off`, which
  mainline doesn't have. This is the one cost that comes from composefs
  itself, and it is a widening of the `kernel` domain a seal would have to
  justify or replace (for example by mounting from a domain made for it).
- **The object store is unlabeled.** bootc labels the disk outside the image
  from the installer's policy (Fedora's `usr_t` and `root_t`), which Android's
  policy doesn't know.
- **The policy loads early.** Android loads it between init's two stages;
  the initramfs loads it before the first. So `init` re-runs itself in its
  own domain, and `/dev` is devtmpfs where the policy expects a tmpfs.
- **bootc has no domain.** It borrows `su`, which only userdebug builds have.

What redroid can't show, because its AOSP build has SELinux stubbed out of
userspace (its init never loads a policy and its libselinux reads every label
as `HACKED`). `selinux/redroid.cil` papers over each of these, so none of it
is enforced:

- **Apps.** Zygote can't move a process into an app domain, so
  `system_server` and every app stay in `zygote`'s, which is made permissive.
- **Anything init labels at run time.** `/data`, the nodes and sockets in
  `/dev`, the property area's files, `/linkerconfig`: all left with default
  labels and opened to every domain.
- **Android loading the policy itself**, and with it whether a stock init
  would keep or replace the policy the initramfs loaded.
- `surfaceflinger` is denied `execmem` (redroid's software renderer); what
  that costs on screen wasn't looked at.

The Cuttlefish payload has SELinux intact and settles each of those; see
[Stock AOSP](#stock-aosp-cuttlefish).

## Stock AOSP (Cuttlefish)

`PAYLOAD=cuttlefish` takes an unmodified AOSP build: the
`aosp_cf_x86_64_only_phone-userdebug` target of `aosp-android-latest-release`
from AOSP's CI (build 17174557, Android 17). `import-cuttlefish.sh` unpacks
its partitions into one root filesystem image. Everything here was tried by
hand in QEMU without KVM; `boot-test.sh` doesn't cover it.

What works, with `SELINUX=enforcing`:

- **Android's init loads its own policy.** The initramfs loads none. Init
  reads the build's precompiled policy, switches to enforcing, and re-runs
  itself in its domain, as on a device.
- **Android boots to the launcher.** `sys.boot_completed=1`, `getenforce`
  says `Enforcing`, 153 packages, the launcher is the resumed activity.
- **Every process is in its own domain**, apps included: `system_server`,
  `zygote`, `surfaceflinger`, `netd`, `vold`; SystemUI in `platform_app`, the
  launcher in `priv_app`, the dialer in `radio`, each with its categories.
- **Run-time labels are right.** `/data` and what Android creates in it,
  the nodes in `/dev`, `/metadata`, and the files bootc labeled in the image.
- **APEXes mount.** apexd activates all 80 from loop devices backed by files
  on the composefs root.
- **Few denials.** Three kinds in a whole enforcing boot: init's
  `sys_ptrace`, `vendor_init` reading the attributes of the GPU node, and one
  `logd` lookup. None stops anything.
- **bootc works under enforcement.** `bootc status`; `bootc switch` to a
  new image (pull, store, stage); the finalize step from Android's shutdown;
  the boot into the new image with the old one kept as the rollback and
  `/data` intact. `bootc rollback` wasn't tried on this payload.

What it took. Each is done in `build-linux.sh`, `initramfs/init` or
`selinux/`, with the reason beside it.

| What | Why | In the spike |
|---|---|---|
| First-stage init | A stock build's `/system/bin/init` is the second stage only. The first stage lives in the boot image's ramdisk, which mounts the partitions. | The initramfs stands in for it: it mounts what the first stage would and runs `init selinux_setup`. |
| The overlay mounter's capabilities | Overlayfs reads its own `trusted.overlay.*` attributes on the lower files with the mounter's credentials. The mounter is the `kernel` domain, which has no `sys_admin`, and Android's policy says not to log that denial. Under enforcement every file's content then reads as zeros, with no error and no log line. | `kernel` gets `sys_admin`, `dac_override`, `dac_read_search` and `fowner`, the set Android gives its own `overlay_remounter` domain. This breaks one of Android's `neverallow` rules (the policy is compiled with them off), so a real build would mount from a domain made for it. |
| Kernel version | Android's network eBPF loader refuses kernels that aren't an Android LTS line: on Fedora 45's 7.3 it skips programs `netd` then aborts over. It warns about 6.19 and carries on. | `KERNEL_RELEASE=44` takes Fedora 44's 6.19 kernel. A seal would track whatever AOSP accepts, or patch the loader. |
| `/proc/config.gz` | The framework reads the kernel's configuration at boot and aborts without it. Fedora doesn't build `IKCONFIG`. | A small module (`ikconfig/`) serves the kernel's own config file there. |
| Kernel modules | Android expects its netfilter matches, `AF_KEY`, the dummy interface and more built in, and has turned module loading off. | About 80 modules loaded up front. `xt_quota2` doesn't exist in mainline; what `netd` loses without it (data quotas) wasn't checked. |
| cgroup v1 cpuset | Fedora's kernel has none. | `cgroups.json` marks it optional. |
| `/etc` | Android 17 checks that `/etc/…` resolves into `/system/etc` and kills `system_server` if it doesn't, so `/etc` has to be Android's symlink. bootc needs a directory. | The image keeps the directory. The initramfs puts one read-only overlay layer over the composefs root that turns `/etc` back into the symlink, and `pinniped-bootc` runs bootc on the root underneath. |
| Android's overlay remounter | Init re-mounts every mount whose source is named `overlay`, and panics when that fails, as it does on a root with `metacopy` and `verity`. | The extra layer has another source name. composefs's own mount already does. |
| `/data` | The policy and vold expect a filesystem of its own. | A sparse ext4 image in bootc's `/var`, loop-mounted. No encryption. |
| The misc partition | The boot control HAL keeps slot state there. | A 4 MB file on a loop device. The slot is always `_a`; bootc owns updates. |
| Host-backed HALs | Cuttlefish's lights, Bluetooth, radio, UWB, sensors and others talk to a host process that isn't there, and crash in a loop. | Removed from the image (`remove.list`). |
| Display | Cuttlefish's allocator asks a DRM render node for dumb buffers, which mainline refuses. | The render node is hidden and the composer runs headless. |
| Factory reset protection | `ro.frp.pst` names a partition that doesn't exist. | The property is removed. |
| Networking | Cuttlefish renames the network card to sit under a simulated Wi-Fi. | Left as `eth0`; Android brings it up as Ethernet. |
| bootc's store | bootc labels its object store `usr_t` whatever policy the image has, and creates files there. | The type is declared, readable through the overlay, and allowed on the filesystem. |
| bootc's view of `/dev` | Android keeps block devices in `/dev/block`. | `pinniped-bootc` gives bootc a devtmpfs. |

None of it changes a file of AOSP's except by removal: the build is used as
CI published it. A seal built from source would fold most of the table into
its own device tree instead (a first stage, a HAL set, a kernel config
fragment, a policy with a mounter domain).

A screenshot was tried and failed: SurfaceFlinger composes the frame, but
`screencap` can't map the buffer, the same dumb-buffer limit as the display.

`bootc container lint` on this image: 14 checks pass. `runtime-deps` and
`sysusers` stop with "a path led outside of the filesystem", on Android's
absolute links (`/bin`, `/etc/passwd`).

Not tried on this payload: a user build, a display, KVM or real hardware,
and the redroid payload again after the changes made for this one.

### aarch64

The same payload for aarch64 (`aosp_cf_arm64_only_phone`, same build), on
Fedora 44's aarch64 kernel, in `qemu-system-aarch64 -machine virt` with
UEFI, fully emulated. bootc here is the base image's 1.17.1, not the 1.17.6
the x86_64 runs compiled (`BOOTC_FROM=bootc-distro`), because compiling it
under emulation takes too long. So this covers install, boot and
`bootc status`, not switching.

| Check | Result |
|---|---|
| `bootc install to-disk`, composefs backend, systemd-boot | Pass. |
| Boot to `sys.boot_completed=1`, SELinux enforcing | Pass, on a CPU model with BTI (`max`) and one without (`cortex-a76`): launcher resumed, 153 packages, 80 APEXes mounted, about 290 processes. Roughly fifteen minutes emulated. |
| `bootc status` from Android | Pass. |

What aarch64 needed that x86_64 didn't:

| Problem | Fix |
|---|---|
| Nothing dynamically linked ran in the initramfs. aarch64 names its loader in `/lib`, not `/lib64`. | `build-linux.sh` links it there. |
| QEMU couldn't load Fedora's aarch64 kernel for the install VM: it is zstd-compressed inside an EFI stub. | `install.sh` unpacks it. Booting the installed disk goes through systemd-boot and needs nothing. |
| The serial console is `ttyAMA0`, and the root partition has a different GPT type. | Taken from the architecture at build and boot. |
| **Init died right after loading the policy.** On aarch64, bionic's loader changes the protection of code it has mapped (always on a CPU with BTI; BoringSSL does it everywhere, to make its code execute-only). SELinux checks that against the *backing* file in bootc's store, not the overlay's file, and no domain may execute `usr_t`. | One more rule: every domain may `execute` the store's files, next to the existing `read`. On a CPU model without BTI the boot completes even without the rule, with `mprotect: Permission denied` from BoringSSL. With the rule there are no denials on the store and no failed `mprotect` on either. |

Denials that remain are the x86_64 ones plus Android's suspend service
reading wakeup sources in sysfs, which this virtual machine labels as plain
`sysfs`. A real platform's policy has to label them.

The installs and boots were by hand. `boot-test.sh` hasn't been run on
aarch64.

## Layers

Android comes in two halves that may be from different builds: a base
(`system`, `system_ext`, `product`: generic AOSP) and a hardware half
(`vendor`, `odm`). The image build takes them as two images, `ANDROID` and
`ANDROID_HARDWARE`, and `import-cuttlefish.sh` makes both from a CI build,
with each partition a layer whose digest is that of its files
(`pack-layers.py`). The design, and what it means for Steller's own build,
is in [Pinniped-OS/aosp's docs/layers.md](https://github.com/Pinniped-OS/aosp/blob/main/docs/layers.md).

Run on x86_64, enforcing, with the one Cuttlefish build AOSP's CI has
(17174557):

- **The layered import is the old one, cut up.** Every file, owner, mode
  and size is the same as in the single-layer image `docker import` made.
- **Two halves, put together.** An image built from `aosp-cf-base` and
  `aosp-cf-hardware` installs and passes `boot-test.sh`. The base's three
  layers are in it untouched, so a second image on the same base uploads
  none of them again.
- **A variant as a layer.** [variant-example/](variant-example/Containerfile)
  adds one file under `/product` to the base, with no AOSP build, and the
  image built on it boots with the property that file sets
  (`EXPECT_PROP=ro.pinniped.variant=example boot-test.sh`). It shares the
  base's layers and the hardware half's with the image above; only the
  variant's layer and the Linux side's are new.

Not run: halves from two different builds, since CI has only one build
of the release branch at a time. The pairing that matters, CI's base under
Steller's hardware half, waits for Steller's first build.

Three things the runs showed:

- AOSP's CI has no plain generic system image for the release branch: the
  prebuilt bases there are Cuttlefish's, for a phone and for a car, each
  for x86_64 and arm64.
- The hardware half arrives in the final image as one layer, not its
  partitions' own: `COPY --link` makes a layer of what it copies. It was
  the same layer in both images built here.
- The Linux side's layer is new in every build, because the policy and the
  initramfs in it are made again each time.

## Switching to and from a Fedora image

Tried by hand in QEMU, on one disk, with a plain Fedora 45 bootc image on the
composefs backend (`Containerfile.fedora-composefs`) standing in for a Fedora
seal, both systems with SELinux enforcing:

| Step | Result |
|---|---|
| Install Fedora; change `/etc`, add a user, write to their home | Boots, enforcing. |
| Fedora: `bootc switch` to the Android image, reboot | Android boots to the launcher, enforcing, with Fedora as its rollback. Needed one policy fix, below. |
| Android: `bootc rollback`, reboot | Fedora boots, enforcing, no denials, no failed units. The `/etc` change, the user and the home directory are all there. |
| Fedora: `bootc switch` to Android again, reboot | Android boots with the `/data` it had before. |
| Android: `bootc switch` to a second Fedora image, reboot | Fedora boots, enforcing, no denials. The home directory's files are there. **The `/etc` change and the user are gone.** |

What that shows:

- **One store serves both.** Each system's bootc pulls into the same
  composefs repository and writes boot entries the other understands.
- **Labels cross over with one fix.** Objects pulled by Fedora's bootc carry
  the SELinux user of whoever ran it (`unconfined_u` from a root shell).
  Android's policy has no such user, read them as unlabeled, and apexd failed
  at boot. `pinniped.cil` now declares it. In the other direction nothing was
  needed: Fedora 45 booted from objects Android's bootc pulled.
- **`/var` is shared and neither side disturbs the other's part.** Android's
  data is in its own image files under `/var/lib/android`, which Fedora sees
  with an invalid label and never touches.
- **Rollback is a full way back; a forward switch is not.** bootc carries
  `/etc` changes from the running system into the next deployment. Android's
  `/etc` is sealed, so a deployment made from Android starts from the new
  image's `/etc` alone: accounts, network profiles and host keys made on
  Fedora don't come along. The old Fedora deployment keeps them for as long
  as it is the rollback.
- **Kernel arguments follow the boot entry.** An argument added by hand to
  the Fedora entry was carried into the Android entry by the switch.

Not tried: the same between a published seal and the Android image (those
are on the ostree backend, which this spike doesn't support), an interrupted
switch, and anything with real user sessions on the Fedora side.

## Updates

Updates go through bootc alone, from inside Android:

```sh
su 0 /usr/bin/pinniped-bootc switch <image>    # or: upgrade, rollback, status
su 0 reboot
```

The switch pulls the image into the composefs repository under
`/sysroot/composefs`, writes a boot entry for it to the ESP and marks it
staged. At shutdown Android's init runs `bootc composefs-finalize-staged`,
which makes the staged entry the default. `/data` is untouched: it lives in
`/var/lib/android/data`, which every deployment shares.

Two things are different from the other seals:

- **`/etc` is never merged.** It is part of the sealed image, so a new image
  replaces it whole. Android keeps its settings in `/data`, so nothing is
  lost, but bootc still writes a merged copy of `/etc` for each deployment
  that nothing mounts.
- **Nothing updates on a timer.** There is no
  `bootc-fetch-apply-updates.timer`; something in Android would have to call
  `bootc upgrade`.

Not tried: `bootc upgrade` on the same tag (it shares the path `switch`
takes), a soft reboot, a signed image, an update interrupted by power loss,
and whether Android's own data migrations cope with booting an older image
after a rollback across Android versions.

## Run it locally

```sh
docker run -d --name registry --network host registry:2
docker build -f spikes/android/Containerfile --target bootc \
    -t localhost:5000/pinniped-os/android:spike .
docker build -f spikes/android/Containerfile --target linux \
    -t localhost/android-installer:spike .
docker push localhost:5000/pinniped-os/android:spike

mkdir -p out
spikes/android/install.sh localhost/android-installer:spike \
    docker://10.0.2.2:5000/pinniped-os/android:spike out/disk.raw out/install.log
spikes/android/boot-test.sh out/disk.raw out/boot.log
```

`install.sh` runs bootc in a QEMU VM on Fedora's kernel, not in a privileged
container, so the install doesn't depend on the build host's kernel having
fs-verity, FAT or partition scanning on loop devices. Both scripts use KVM
when `/dev/kvm` is writable. Without it the install takes about two minutes,
Android two to three and a half to boot, and the whole switch and rollback
test about twelve.

For the Cuttlefish payload, import a build and name it. The installer image
is the same one:

```sh
android="$(spikes/android/import-cuttlefish.sh)"
docker build -f spikes/android/Containerfile --target bootc \
    --build-arg PAYLOAD=cuttlefish --build-arg ANDROID="${android}" \
    --build-arg KERNEL_RELEASE=44 --build-arg SELINUX=enforcing \
    -t localhost:5000/pinniped-os/android:cuttlefish .
```

Boot the installed disk with a virtio GPU as the only display device
(`-vga none -device virtio-gpu-pci`, or `GPU=virtio boot-test.sh`). An
image built with `HARDWARE=yes` needs that: its initramfs loads a driver
for QEMU's default VGA card too, and Cuttlefish's allocator stops on it. Without KVM it takes about four and a
half minutes to boot the first time and a little over two after that.

For aarch64 on an x86_64 host, import with
`PLATFORM=linux/arm64 spikes/android/import-cuttlefish.sh aosp_cf_arm64_only_phone-userdebug`,
build both images with `--platform linux/arm64` (and
`--build-arg BOOTC_FROM=bootc-distro` to skip compiling bootc under
emulation), and install with `ARCH=aarch64`. `TOOLS_IMAGE` names an image for
the host's own architecture to prepare the installer's disk with.

For the switch test, build a second image and name it:

```sh
docker build -f spikes/android/Containerfile --target bootc \
    --build-arg IMAGE_VERSION=spike2 \
    -t localhost:5000/pinniped-os/android:spike2 .
docker push localhost:5000/pinniped-os/android:spike2
SWITCH_TO=10.0.2.2:5000/pinniped-os/android:spike2 \
    spikes/android/boot-test.sh out/disk.raw out/boot.log
```
