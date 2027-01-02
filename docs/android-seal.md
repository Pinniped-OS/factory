# Steller, an Android seal: proposal and initial design

A seal whose userspace is Android (AOSP), delivered, installed and updated by
bootc like every other seal, on each platform's mainline Linux kernel. This is
Android as the operating system the image boots. It is not Android as a host
for Linux seals ([droidc](droidc.md)), and not Android as a guest (Waydroid).

Nothing here is built by the factory. The evidence is the spike in
[`spikes/android`](../spikes/android/README.md) and the research cited at the
end. Each claim is marked the way [boot-artifacts.md](boot-artifacts.md) marks
its own:

- **Checked**: I ran it in the spike. All of it is QEMU without KVM, on a
  virtual device. None of it is real hardware.
- **Read**: taken from source or documentation, with a link, not run.
- **Not checked**: an assumption. The design depends on it and says so.

## Recommendation

Build it, as an experimental seal, in three steps that each stop on their own
evidence. The bootc half is settled: an unmodified AOSP 17 build installs,
boots with SELinux enforcing, updates, rolls back and trades places with a
Fedora image on one disk. What is not settled is the hardware half, and
nothing but an AOSP build of our own can settle it.

1. **A reference seal from source, in QEMU.** Our own AOSP product with a
   mainline hardware layer, replacing the Cuttlefish build the spike borrows.
   Done when it shows a picture, on x86_64 and aarch64, as a `user` build.
2. **One real machine.** A generic x86_64 UEFI PC first, then the OnePlus 6
   (`sdm845`), the one phone the factory already boots.
3. **Publish it experimental**, and add platforms the way Fedora seals get
   them: a kernel, a device tree, firmware and a short hardware profile.

The cost that doesn't go away is the AOSP build: a tree of our own to rebase
at each AOSP release, on a builder far larger than anything the factory uses
now. And one promise can't be made: nobody has shipped one Android image
across many boards on each board's mainline kernel. Every living project uses
Android's own kernel tree plus patches for its board. This seal would be the
first to hold the line the other seals hold.

What "broad platform support" can honestly mean is in
[Platforms](#platforms): graphics, touch, Wi-Fi, Bluetooth and audio where
the mainline kernel and Mesa already drive them. Phone calls, mobile data and
cameras are not in the plan. No project on mainline has them working well
enough to copy.

## What it is, and is not

| It is | It is not |
|---|---|
| AOSP userspace, built from source, as the root filesystem of a bootc image | A rebuild of a vendor's Android, or anything with vendor blobs in the image |
| On the kernel each platform's Fedora seals use | On Android's kernel tree (ACK/GKI) |
| Updated by `bootc upgrade` alone | Updated by Android's `update_engine`, A/B slots or APEX updates |
| Verified by composefs and fs-verity, signed like the other seals | Android Verified Boot. Not a certified or "Android compatible" device |
| Free of Google's apps and services | Something that can pass Play Integrity or run apps that need it |
| Called by a seal's name, "based on AOSP" | Called Android. The name is Google's and is reserved for devices that pass its compatibility tests ([brand guidelines](https://source.android.com/setup/brands); known from search results, page not opened) |

## What the spike established

Android 17 userdebug, AOSP's `aosp_cf_x86_64_only_phone` build 17174557 from
AOSP's CI, on Fedora 44's 6.19 kernel, bootc 1.17.6, composefs backend,
systemd-boot. The aarch64 build of the same was booted too. Details and the reasons for each workaround are in the spike's
README.

| Question | Answer | |
|---|---|---|
| Does `bootc install` accept an Android root? | Yes, once `/etc` is a directory and bootc runs from a Linux build stage. | Checked |
| Does Android's init run as PID 1 with no systemd anywhere? | Yes. The initramfs stands in for Android's first-stage init. | Checked |
| Does stock Android boot on a distribution kernel? | Yes, to the launcher, on Fedora's 6.19. Not on 7.3: see [Kernel](#kernel). | Checked |
| Does SELinux enforce, with Android's own policy? | Yes. Init loads it, every process and app is in its domain, three harmless kinds of denial in a boot. | Checked |
| Does it cost anything in policy? | The domain that mounts the root needs four capabilities, against one of Android's `neverallow` rules. | Checked |
| Do APEXes work off a composefs root? | Yes, all 80, through loop devices. | Checked |
| Do `bootc switch`, the finalize at shutdown, and `bootc rollback` work, enforcing? | Yes. | Checked |
| Can a Fedora image and the Android image trade places on one disk? | Yes, both enforcing, both directions. `/var` is shared untouched. `/etc` changes survive a rollback but not a forward switch through Android. | Checked |
| Does `bootc container lint` pass? | 14 checks pass. `runtime-deps` and `sysusers` stop on Android's absolute links (`/bin`, `/etc/passwd`). | Checked |
| Is there a picture? | No. Cuttlefish's allocator needs a kernel patch mainline doesn't have. | Checked |
| Does it hold on aarch64? | Yes for install, boot (enforcing) and `bootc status`, emulated, with one more policy rule. See [aarch64](#aarch64). | Checked |
| Does any of it hold on real hardware, or as a `user` build? | Unknown. | Not checked |

## Why nobody has done this

Read, December 2026, from each project's repositories:

- **GloDroid** (PinePhone, PinePhone Pro, Raspberry Pi 4): Android 15 on
  Android's 6.6 kernel plus board patches. Its phones have calls and SMS but
  no mobile data, camera or Bluetooth. Several ports are stale since 2023.
- **Raspberry Vanilla** (Pi 4, Pi 5): the most current, Android 17, on
  Android's 6.18 kernel with a Raspberry Pi fork. It forks AOSP's build
  system and boots SELinux permissive.
- **Linaro's Qualcomm boards**: Google still builds the kernel for the
  SDM845 board from its `android-mainline` branch, but publishes no platform
  builds for it. The community port to SDM845 phones (aospm) stopped in 2022
  without camera, modem or sensors.
- **BlissOS** (x86 PCs): one image for many machines, on its own kernels, by
  a boot script that looks at the graphics driver and picks the hardware
  layer to match.
- **Google's own desktop Android** is tied to Google's kernel and its
  graphics userspace, per the one community port.

What they share, and what this design takes from them, is the hardware layer:
`drm_hwcomposer`, minigbm on Mesa's GBM, Mesa, an ALSA audio HAL, the stock
Wi-Fi HAL on nl80211, the Linux Bluetooth HAL, an IIO sensors HAL.
`drm_hwcomposer` is healthy upstream. The rest are per-project forks. What
none of them has is this design's two premises: the board's mainline kernel,
and delivery as an image. No project was found that updates Android by OCI
image, ostree or bootc.

## Design

### The image

One OCI image per architecture, two halves that never mix:

| Half | Contents | Built from |
|---|---|---|
| Android | `/system`, `/system_ext`, `/product`, `/vendor`, `/odm` and Android's root links, as directories | Our AOSP build ([The Android build](#the-android-build)) |
| Linux | `/usr`: the kernel and modules, the initramfs, bootc and what it calls, glibc, firmware. Plus `/boot`, `/sysroot`, `/var`, `/run` | A Fedora build stage, as the spike's `linux` stage |

Android never reads `/usr`, and nothing in `/usr` is on Android's path. The
Linux half is there for three moments: boot (kernel, initramfs), update
(bootc), and install. Partitions become directories: there is one composefs
image, so `/vendor` can't be older than `/system`. Checked.

### Boot

1. The platform's bootloader starts the kernel with bootc's
   `composefs.digest=` and the image's `kargs.d`. Same chain as the Fedora
   seals on that platform.
2. The initramfs (BusyBox, no systemd) finds the root by GPT type, runs
   bootc's `initramfs-setup` to mount the sealed image, loads every module
   Android will need (Android turns module loading off), and mounts what
   Android's first stage would: `/data`, `/metadata`, a fresh `/dev`.
3. It execs Android's `init` at its SELinux stage. Init loads the policy and
   carries on as on a device.

Two things in step 2 are peculiar to the spike and change with a build of our
own:

- **The `/etc` layer.** bootc needs `/etc` to be a directory; Android 17
  needs it to be its link to `/system/etc`. The spike keeps the directory in
  the image and lays one read-only overlay over the root to turn it back.
  Keep this: it costs one mount and leaves AOSP alone. Checked.
- **The first stage.** With our own build the first stage could be Android's,
  in our initramfs. Don't: bootc's root setup has to run first, and a shell
  script we can read is the better place for the handful of mounts.

### Kernel

The seal takes each platform's kernel from where the Fedora seals take it.
What Android asks of it, and where Fedora's stands:

| Need | Fedora 44 (6.19) / 45 (7.3), x86_64 and aarch64 | In the design |
|---|---|---|
| Binder and binderfs | Built in. 6.19 has the C driver, 7.3 the Rust one. Mainline 7.4 has only the Rust one (Read: [Kconfig](https://raw.githubusercontent.com/torvalds/linux/v7.4-rc1/drivers/android/Kconfig)). | Required. A build check, as `90-checks.sh` does for SDM845. |
| A version Android's network code knows | 6.19 boots. 7.3 doesn't: the eBPF programs for it are held back to a later Android release, none load, and `netd` aborts. | Build the Connectivity module with the range opened. See below. |
| `/proc/config.gz` | Absent (`IKCONFIG` is off). The framework aborts without it. | A small module serves the kernel's own config. Checked. |
| Modules without on-demand loading | About 80 netfilter, network and device modules are modules. | Loaded up front from the initramfs. Checked. |
| cgroup v1 `cpuset` | Absent. | Marked optional in `cgroups.json`. Checked. |
| ashmem | Absent, and not in mainline. | Android falls back to memfd. Checked: it boots. |
| PSI, memcg, cgroup BPF, FUSE, userfaultfd, fs-verity, fscrypt, zram, dm-verity, USB gadget with FunctionFS | Present. | Required; same build check. |

What only Android's kernel tree has, and the seal does without (Read:
[`android17-6.18`](https://github.com/aosp-mirror/kernel_common/tree/android17-6.18)
against mainline):

| Missing | What is lost |
|---|---|
| `xt_quota2` | Data-usage limits and alerts. `netd`'s rules for them fail. Not checked what else. |
| `uid_sys_stats`, `cpufreq_times` | Per-app battery and CPU accounting. |
| `dm-default-key` | Metadata encryption. File-based encryption remains possible. |
| Dumb buffers on DRM render nodes | Cuttlefish's allocator. Not needed with a GBM allocator: see [Graphics](#graphics). |
| Binder priority inheritance | Real-time priority doesn't follow a call. Not checked how it feels. |
| incremental-fs, vendor hooks | Incremental app installs; nothing a mainline HAL uses. |
| `PM_WAKELOCKS` (in mainline, off in Fedora) | Kernel-side wakelock names, for debugging. Android's suspend service counts wakelocks itself and needs only `/sys/power/state` and `wakeup_count` (Read, in Android 16's source: [`main.cpp`](https://github.com/TWRP-Test/android_system_hardware_interfaces/blob/twrp-16.0/suspend/1.0/default/main.cpp)). Suspend itself is Not checked. |

**The version window.** Android's network eBPF loader warns on any kernel
that isn't an Android LTS, and carries on. What stops a boot is narrower: each
program names the kernel versions and Android releases it is for. The module
in the build the spike used has no program for a 7.3 kernel on Android 17, so
on Fedora 45 nothing is pinned and `netd` aborts (Read:
[`netd.c`](https://raw.githubusercontent.com/GrapheneOS/platform_packages_modules_Connectivity/2026121600/bpf/progs/netd.c);
Checked: both outcomes). There is no property to override it. Since the seal
builds AOSP anyway, it builds this module with the ranges opened to the
kernels the factory ships, and the build checks the kernel against them. That
check is the seal's real kernel requirement, and it will need attention each
time Fedora's kernel moves past what the current AOSP release knows.

**Not for 32-bit.** The same loader refuses 32-bit kernels from 6.7 and
32-bit userspace from 6.13. The `apq8064` tablets are out.

### The Android build

Three ways to get an Android root, and what each is good for:

| Source | Use |
|---|---|
| Google's CI builds of Cuttlefish (the spike) | A reference that needs no build. It can never drive hardware: its hardware layer is for a virtual device and can't be changed. Keep it as the factory's smoke test. |
| Another project's build (Raspberry Vanilla, GloDroid, BlissOS) | A probe: wrap one, on the factory's kernel for that board, to learn what the board's mainline kernel is missing before writing anything. Not a seal: each is a different tree with a different kernel in mind. |
| **Our own AOSP product** | The seal. |

The product, in a repository of its own (working name `aosp`):

- **A manifest** pinned to an AOSP release tag, tracking
  `android-latest-release`. Google now publishes source twice a year, in Q2
  and Q4, with security patches between ([LWN](https://lwn.net/Articles/1053061/); known from search
  results, page not opened).
- **`system` is AOSP's generic system**, unchanged except by patches kept as
  a `git am` series, as GloDroid keeps its own. Expected in the series: the
  Connectivity ranges, optional `cpuset`, and little else. The spike needed
  no change to `system` at all.
- **`vendor` is ours**: one hardware layer for every platform, each part a
  vendor APEX. Android already chooses between APEXes of one kind by a
  kernel argument, `androidboot.vendor.apex.<name>=<variant>`; the spike uses
  it to pick Cuttlefish's KeyMint and composer (Checked). A platform's
  `kargs.d` file is therefore where its hardware layer is chosen.
- **Policy**: the spike's additions as part of the product's `sepolicy`, not
  patched in after the build, with a domain for bootc ([SELinux](#selinux)).
- **`user` builds**, with a `userdebug` twin for development.

The hardware layer, and where each part comes from:

| Part | Choice | State upstream |
|---|---|---|
| Composer | `drm_hwcomposer` | Healthy; commits through December 2026. |
| Allocator | minigbm's `gbm_mesa` backend | Used by Raspberry Vanilla and BlissOS. |
| GL and Vulkan | Mesa, per driver: `iris`, `radeonsi`, `freedreno`/`turnip`, `v3d`, `panfrost`/`panthor`, `lima`, `virgl`, `llvmpipe` | AOSP's own Mesa builds only the software and virtual drivers. A Mesa build of ours, as every such project has. |
| Audio | An ALSA HAL using UCM | No shared winner. Raspberry Vanilla's and BlissOS's are the candidates. |
| Wi-Fi, Bluetooth | AOSP's stock Wi-Fi HAL with `wpa_supplicant` on nl80211; the Linux Bluetooth HAL | In AOSP. |
| Sensors | An IIO HAL | GloDroid's. |
| Codecs | ffmpeg in software; V4L2 where the kernel has a decoder | Forks. |
| Health, power, thermal | AOSP's defaults | In AOSP. |
| KeyMint, Gatekeeper | Software, as in the spike | No hardware-backed keys. Stated plainly to users. |
| Telephony, camera | None | See [Platforms](#platforms). |

The build needs about 400 GB of disk and 64 GB of memory, and hours ([requirements](https://source.android.com/docs/setup/requirements);
known from search results, page not opened). It
can't run where the factory's builds run. It runs on a builder of its own, at
AOSP's pace, and publishes the Android half as a signed OCI image per
architecture. The factory's lane then does what the spike's Containerfile
does, in minutes: add the Linux half and seal it.

### Graphics

The one failure in the spike that matters. Cuttlefish's allocator asks a DRM
render node for dumb buffers. Android's kernel allows that; mainline doesn't
(Read:
[`drm_ioctl.c`](https://raw.githubusercontent.com/torvalds/linux/master/drivers/gpu/drm/drm_ioctl.c)).
The spike hid the render node and ran the composer headless: Android runs,
SurfaceFlinger composes, and nothing can be shown or captured (Checked).

What the hardware layer in this design does instead (Read: Raspberry
Vanilla's
[minigbm](https://github.com/raspberry-vanilla/android_external_minigbm/blob/android-17.0/gbm_mesa_driver/gbm_mesa_internals.cpp)
and
[`drm_hwcomposer`](https://github.com/raspberry-vanilla/android_external_drm_hwcomposer/blob/android-17.0/drm/DrmDevice.cpp)):

- **Real GPUs avoid the problem.** The GBM allocator asks Mesa for buffers.
  Mesa allocates through the GPU driver, or, for display-only controllers,
  with dumb buffers on the *primary* node, which mainline allows. For `v3d`,
  `panfrost`, `lima` and `freedreno` the allocator opens the primary node
  itself and gives up DRM master so the composer can take it.
- **Software rendering does not.** For any other driver the allocator hands
  Mesa the render node. `virtio-gpu` always has one, so in QEMU without a
  host GPU, software rendering would ask it for dumb buffers and fail the
  way Cuttlefish did. This is inferred from the source, not run. The fix is
  ours to make and small: treat the software case like the display-only one
  and use the primary node. The reference seal in QEMU needs it, or QEMU's
  `virgl` with a host GL.
- **`drm_hwcomposer` states no kernel requirement** and needs only atomic
  modesetting and DRM master. Its own CI runs it on the kernel's virtual
  display driver.
- **Nobody has run this on a kernel without Android's patches.** Raspberry
  Vanilla's and GloDroid's kernels are both Android's tree merged with the
  board's, and both carry the render-node patch. No dependency on it was
  found for real GPUs, and none has been ruled out by a boot.
- **Mesa is ours to build.** AOSP's own `external/mesa3d` builds only the
  software and virtual drivers (Read:
  [GrapheneOS's mirror](https://github.com/GrapheneOS/platform_external_mesa3d/tree/17)).
  Every project with hardware drivers carries a Mesa of its own, and so
  would this one.

So a picture on a mainline kernel is **Not checked**, in QEMU or on
hardware, and is the first thing step 1 has to show. It can't be shown with
a build we didn't make.

### Platforms

A platform is what it is for a Fedora seal, and the Linux half is built in a
Fedora stage so that the existing overlays can apply to it:

| A platform adds | Where |
|---|---|
| Kernel, device trees | The platform's existing `10-kernel.sh`, run in the Linux stage. Not checked that the scripts run there unchanged. |
| Firmware | `/usr/lib/firmware`, as today. For SDM845, off the phone's own partitions at first boot; that needs a port of droid-juicer's step to the initramfs. |
| Its hardware layer | A `kargs.d` file naming the APEX variants and Android's `androidboot.*` settings. |
| What the kernel must have | The Android checks added to the platform's `90-checks.sh`. |

Generic UEFI machines can't name their hardware in advance. There the choice
is made at boot, from the DRM driver's name, in a vendor init script, as
BlissOS does.

What to expect, by what the mainline kernel and Mesa already drive:

| Platform | Graphics | Likely to work | Not planned | Prior art |
|---|---|---|---|---|
| QEMU, x86_64 and aarch64 | `virtio-gpu` | The reference. | | The spike |
| x86_64 UEFI PCs, Surface | `iris`, `radeonsi` | Display, input, Wi-Fi, Bluetooth, audio | Cameras on newer Intel laptops | BlissOS |
| SDM845 phones | `freedreno` | Display, touch, Wi-Fi, Bluetooth, audio, sensors | Calls, mobile data, camera | aospm (stopped 2022) |
| Raspberry Pi 4, 5 | `v3d` | Display, Wi-Fi, Bluetooth, HDMI audio | | Raspberry Vanilla |
| RK3588 boards, PinePhone Pro | `panthor`, `panfrost` | Display | Hardware codecs | GloDroid (stale) |
| PinePhone | `lima` | Display at GLES 2 | Vulkan, camera | GloDroid |
| Tegra210, Apple A7–A11 | None fit for Android | | Everything past a software-rendered boot | None found |
| `apq8064` (armv7) | | | Excluded: 32-bit | |

Every row but the first is Read or inferred, and none is a promise.
[hardware-testing.md](hardware-testing.md) applies as it stands: a platform
stays `publish = false` until it has booted on its hardware.

**Telephony** deserves its own line. The only open radio layers for mainline
modems are GloDroid's `mm-radio` (ModemManager; calls and SMS, no data; last
change 2023) and aospm's `qrild` (2022). A phone running this seal is a
tablet until someone writes that layer. Hooded, on the same phone, is not.

### aarch64

Every phone target is aarch64. The spike's Cuttlefish payload was repeated
there: AOSP's `aosp_cf_arm64_only_phone` build on Fedora 44's aarch64
kernel, in an emulated `virt` machine with UEFI. It installs, boots to the
launcher with SELinux enforcing, and `bootc status` answers (Checked).
Switching wasn't repeated there.

It found one thing x86_64 can't show. On aarch64, Android's loader changes
the protection of code it has already mapped, always on CPUs with branch
protection (BTI) and in places without. SELinux checks that against the file
in bootc's store, not the file the process opened, so with only the x86_64
rules init dies as soon as the policy loads. The policy needs every domain to
be allowed `execute` on the store's type. The store can't be reached by
path, so this opens nothing but what overlayfs already opened for the
process. It is one more reason for the store to have a type of its own.

### SELinux

Android's policy, enforcing, as built. The seal's additions are small and
each has a reason (Checked, all of it, on `userdebug`):

| Addition | Why | For a `user` build |
|---|---|---|
| The root's mounter may use `sys_admin`, `dac_override`, `dac_read_search`, `fowner` | Overlayfs reads its own attributes on the lower files as the mounter. Without `sys_admin` every file reads as zeros, silently. | The mounter is Android's `kernel` domain, and Android forbids it two of these. Not a boot problem (the check is at build time), and no certification is sought. Decide in step 1 between keeping the exception and re-mounting from a domain of our own after the policy loads, as Android's own `overlay_remounter` does for its overlays. |
| bootc's store has a type, readable through the overlay and writable by bootc | bootc labels it `usr_t` whatever the image's policy. | Keep. Ask bootc upstream to label the store from the target image, or a fixed context. |
| Every domain may `read` and `execute` that type | Before 7.x, mapping a file on overlayfs is also checked against the file underneath; on aarch64 so is making a mapping executable. | Keep. The store isn't reachable by path. |
| Fedora's SELinux users are declared | Objects pulled on a Fedora seal carry `unconfined_u` or `system_u`. One unknown user and Android can't read its image. | Keep, for any disk shared with a Fedora seal. |
| bootc runs as `su` | It needs a domain. | `su` doesn't exist on `user` builds. Write a `pinniped_bootc` domain, entered only from init's service. This is the main policy work left. |

### Storage and security

- **`/data`** is an ext4 image file in bootc's `/var`, loop-mounted, 16 GB
  and sparse in the spike (Checked). It keeps Android's data in one place
  that no other seal's `/var` can collide with. File-based encryption inside
  it is Not checked. A partition of its own, made at install, is the
  alternative if the loop device costs too much; measure first.
- **Integrity** is bootc's: fs-verity on every object, the image's digest on
  the kernel command line. Nothing signs the command line until the factory
  has UKIs and Secure Boot; the Android seal gets that when the others do.
- **Signatures.** The spike accepts any image. The seal carries the
  factory's `policy.json` in the Linux half, where bootc reads it.
- **Keys.** KeyMint is software. No hardware-backed keystore, no
  attestation.

### Updates

bootc alone, from inside Android (Checked):

- `pinniped-bootc` wraps bootc: it puts the Linux tools first on `PATH`,
  gives bootc the image's real `/etc` and a `/dev` it understands.
- Android's init runs bootc's finalize step from its shutdown trigger.
- **Nothing checks for updates yet.** The other seals use a systemd timer.
  Here, an init service on the same schedule (an hour after boot, then about
  every eight) that runs `bootc upgrade` and never reboots, as
  [updates.md](updates.md) requires. A Settings entry to show status and
  restart is later work.
- APEX and system app updates from outside the image are turned off. The
  image is the unit.

### Switching between seals

Checked, on one disk, with a Fedora image on the composefs backend standing
in for a Fedora seal, both enforcing:

| From → to | How | What survives |
|---|---|---|
| Fedora → Android | `bootc switch` | Android gets a fresh `/data`. Fedora's `/var` is untouched. |
| Android → the Fedora it came from | `bootc rollback` | Everything: `/etc` changes, users, home. |
| Android → a new Fedora image | `bootc switch` | Home and `/var`. **Not `/etc`**: accounts, network profiles, host keys. |
| Fedora → Android again | `bootc switch` | Android's earlier `/data`. |

So: a phone can go from Hooded to the Android seal and straight back, losing
nothing, for as long as Hooded is the rollback. Staying on Android through
its updates and then returning means setting Hooded up again, with the home
directory still there. bootc carries `/etc` forward from the running system,
and Android's `/etc` is sealed. A fix is possible (keep the last Fedora
`/etc` aside and hand it to bootc when the target isn't Android) and is Not
checked.

Two conditions:

- **The Fedora side must be on the composefs backend.** The published seals,
  Hooded on SDM845 included, are on ostree with GRUB, and the spike's root
  setup is composefs only. Until factory#254 moves a platform, switching to
  the Android seal there means reinstalling. bootc's boot image support for
  phones without U-Boot is composefs-only too
  ([boot-artifacts.md](boot-artifacts.md)), so the two wants point the same
  way.
- [system-image.md](system-image.md) defers cross-base switches until each
  path is tested. This is one, and the table above is its first test.

### In the factory

| Piece | Proposal |
|---|---|
| Base | `[bases.aosp]` in `images.toml`, with its own `containerfile`. `matrix.py` needs a job for it, an entry in `BASE_ARCHES` and one in `tags.RELEASES`, as Debian did. |
| Release word | A bare `17` would match Fedora's pattern. `a17` is free. |
| Lane | Like Debian's: reports, doesn't block, and bootable images stay unpublished until step 3. |
| Tests | The spike's `boot-test.sh`, grown to cover the Cuttlefish payload and SELinux, in QEMU on each build. |
| Variants | One, to begin: Steller, AOSP's phone and tablet UI. Each later form factor is a variant of its own on the same Android base and hardware layer, with its own sea lion: Android TV, Automotive, a desktop-windowed build. Sea lions still free: California, Galápagos, Australian, Hooker's, South American. |
| Names | Variants built on Android are named for sea lions, the other family of pinnipeds, as Android is the other family of Linux userspace. The true seals stay with the Linux variants. The first is **Steller**, the largest sea lion. Tags: `steller:a17`, `steller:a17-sdm845`. |
| Not included | Homebrew, Flatpak and the shared developer tooling, which have no meaning here. Debian Monk is the precedent for leaving them out. |

## Plan

Each step ends on evidence, and the proposal should be dropped at the first
that fails.

| Step | Work | Done when | If it fails |
|---|---|---|---|
| 0 | The spike | Done. | |
| 1a | The `aosp` repository: manifest, product, hardware layer, patch series, builder | A `user` build of our product boots enforcing in QEMU on x86_64, with a picture, on Fedora's current kernel | Graphics on a mainline kernel is the likely place. Without a picture there is no seal. |
| 1b | The same on aarch64; the bootc domain; the update service; signature policy | The reference seal passes `boot-test.sh` on both architectures | |
| 2a | A generic x86_64 PC | Display, input, Wi-Fi and audio on one Intel and one AMD machine | Narrow the claim to the machines that work. |
| 2b | OnePlus 6, after its Fedora seal is on composefs | It boots to the launcher with touch and Wi-Fi, and goes to Hooded and back | The phone story waits; PCs and boards don't. |
| 3 | The factory lane, published experimental | A user can install it and it updates itself | |
| Later | More platforms; the `/etc` hand-over; Settings UI; telephony if a radio layer appears | | |

Step 1a is written and waiting for its first build. The `aosp` repository
has the product, the hardware layer and Mesa for both architectures, and
the spike's image build takes it as a third payload, with driver loading
and firmware for real machines. None of it has been through an AOSP build:
that needs a builder nobody has set up. What has and hasn't run, and how
to take it from a build to QEMU and to a machine, is in
[spikes/android/steller.md](../spikes/android/steller.md).

The Android half is also cut along Treble's seam now: a base and a
hardware half as separate images, each partition a layer, so that a
variant is a layer on a base and the base can be one AOSP's CI built. The
spike put the halves together and booted a variant made that way
([spikes/android/README.md](../spikes/android/README.md#layers)). If
Steller's hardware half works under CI's base, the builder only has to
build the vendor partition.

Before 2a, one cheap probe is worth its day: wrap Raspberry Vanilla's or
BlissOS's build on the factory's kernel for the same machine. It shows what a
mainline kernel is missing for a hardware layer that is known to work, before
ours exists.

## Open questions

- Does GBM allocation with `drm_hwcomposer` work on a kernel with none of
  Android's patches? Everything rests on it. The source says yes for real
  GPUs and no, until patched, for software rendering. Not checked.
- Suspend. The source says the service needs nothing Fedora's kernel lacks.
  Whether a machine sleeps and wakes is Not checked. On the aarch64 boot
  the service was denied its reads of wakeup sources in sysfs: each
  platform's policy has to label them.
- What `netd` loses without `xt_quota2`, beyond data limits.
- Whether binder without priority inheritance is felt in the UI.
- How much of the Connectivity module's version gating has to be patched at
  each release, and whether Google would take a looser range upstream.
- File-based encryption in a loop-mounted `/data`.
- Whether the factory wants the builder this needs. It is the one cost here
  that has no precedent in the project.

## Sources

Checked items: [`spikes/android/README.md`](../spikes/android/README.md).

Read, 2026-12-26. Google's own source hosts weren't reachable while
researching, so AOSP source is cited from mirrors (LineageOS `lineage-24.0`,
which pins `android-17.0.0_r1`, and GrapheneOS's Connectivity module at
`2026121600`), and Android's kernel from `aosp-mirror/kernel_common` as of
November 2025.

- eBPF loader and program ranges:
  [`NetBpfLoad.cpp`](https://raw.githubusercontent.com/GrapheneOS/platform_packages_modules_Connectivity/2026121600/bpf/loader/NetBpfLoad.cpp),
  [`KernelUtils.h`](https://raw.githubusercontent.com/GrapheneOS/platform_packages_modules_Connectivity/2026121600/bpf/headers/include/bpf/KernelUtils.h),
  [`netd.c`](https://raw.githubusercontent.com/GrapheneOS/platform_packages_modules_Connectivity/2026121600/bpf/progs/netd.c)
- Kernel configuration Android asks for: Android 17 on 6.18 lists none
  ([`android-base-conditional.xml`](https://raw.githubusercontent.com/LineageOS/android_kernel_configs/lineage-24.0/c/android-6.18/android-base-conditional.xml));
  the boot-time compatibility check skips the kernel
  ([`android_os_VintfObject.cpp`](https://raw.githubusercontent.com/LineageOS/android_frameworks_base/lineage-24.0/core/jni/android_os_VintfObject.cpp))
- ashmem and memfd:
  [`ashmem-dev.cpp`](https://raw.githubusercontent.com/LineageOS/android_system_core/lineage-24.0/libcutils/ashmem-dev.cpp)
- Binder in mainline:
  [6.18](https://raw.githubusercontent.com/torvalds/linux/v6.18/drivers/android/Kconfig),
  [7.4-rc1](https://raw.githubusercontent.com/torvalds/linux/v7.4-rc1/drivers/android/Kconfig)
- Graphics: the links in [Graphics](#graphics). Suspend: Android 16's suspend
  service, as linked in [Kernel](#kernel); Android 17's wasn't found on a
  reachable mirror.
- GloDroid: [GloDroidCommunity](https://github.com/GloDroidCommunity),
  [`mm-radio`](https://github.com/GloDroid/mm-radio)
- Raspberry Vanilla:
  [manifest](https://github.com/raspberry-vanilla/android_local_manifest),
  [Pi 5 `device.mk`](https://github.com/raspberry-vanilla/android_device_brcm_rpi5/blob/android-17.0/device.mk)
- aospm:
  [wiki](https://github.com/aospm/android_device_generic_sdm845/wiki)
- BlissOS:
  [manifest](https://github.com/BlissRoms-x86/manifest/tree/voyager-x86-qpr2),
  [`init.sh`](https://github.com/BlissRoms-x86/device_generic_common/blob/HEAD/init.sh)
- Android kernel builds for upstream boards:
  [ci.android.com](https://ci.android.com/builds/branches/aosp_kernel-common-android-mainline/status.json)

Not opened, known only from search results: Linaro's Android 15 status for
its Qualcomm boards, AOSP's build requirements page, Google's brand
guidelines, and the reports of AOSP's twice-yearly source releases. Treat
those lines as leads.
