# Device trees and boot artifacts per boot-chain family

A bootc update has to boot each deployment with its own kernel's device tree
(DTB). How that happens depends on the boot chain, not on the device. This
page records, for each family, which mode we use, what writes the DTB where,
and what a kernel update and a rollback do to it. It answers [factory#252](https://github.com/Pinniped-OS/factory/issues/252) and
feeds [factory#78](https://github.com/Pinniped-OS/factory/issues/78).

Each fact is marked:

- **Checked:** read in the source named next to it. Nothing on this page was
  booted or tested.
- **Not checked:** inferred, taken from the research in [factory#248](https://github.com/Pinniped-OS/factory/issues/248), or
  depends on hardware we have not run.

Sources were read on 2026-12-06 at these commits:

| Project | Commit |
| --- | --- |
| bootc | `main` at [`fb3813dc`](https://github.com/bootc-dev/bootc/tree/fb3813dc138cf1273763760755fdf3cb61647785), and tag `v1.17.5` ([`ddac66f7`](https://github.com/bootc-dev/bootc/tree/ddac66f78d36769b568cd46fd3fc90c0489508a9)) |
| ostree | `main` at [`91a4ea84`](https://github.com/ostreedev/ostree/tree/91a4ea846860b8c9719b4e1d634ff068614496c9) (v2026.7 plus 25 commits) |
| Fedora's GRUB (`rhboot/grub2`, branch `fedora-46`) | [`5bec7f27`](https://github.com/rhboot/grub2/blob/5bec7f2750fa826b1711e3bb3bdeb189328ef6ab/grub-core/commands/blscfg.c) |
| bootupd | [`3cb339fc`](https://github.com/coreos/bootupd/blob/3cb339fcbee2f727d5a1da067f7c5308dbe41238/src/grub2/grub-static-pre.cfg) |
| systemd (`boot.c`, `ukify.py`) | [`49865d08`](https://github.com/systemd/systemd/blob/49865d082f5410b4290f099355d72fb90b81e887/src/boot/boot.c), [`01386c1a`](https://github.com/systemd/systemd/blob/01386c1adc6265693873d14b27c4e3bc7d324bb8/src/ukify/ukify.py) |
| UKI specification | [`f6f91b3f`](https://github.com/uapi-group/specifications/blob/f6f91b3f6aed38686fe2f3cc33539279b9567972/specs/unified_kernel_image.md) |
| lk2nd | [`22e5fd38`](https://github.com/msm8916-mainline/lk2nd/blob/22e5fd38771dd6ae7372f9d459842fd9c0c4e205/Documentation/boot.md) |

Re-checked on 2026-12-13 against newer heads: bootc `main` at `f34f1d7e`
(v1.17.6 is the latest release), ostree `main` at `5e825f13`, and Fedora's
GRUB `fedora-46` at `8c33c18c`. Checked by `gh api` reads of the files named
below, not by building anything. In bootc, `devicetree`, `fdtdir` and `dtbauto`
still appear only in the `kernel.rs` comment, and the `.dtb` hashing in
`boot.rs` is unchanged. In ostree, the `devicetree` and `dtb/` handling in
`ostree-sysroot-deploy.c` is where it was (the compare from `91a4ea84` touches
no libostree deploy code). In GRUB, `blscfg.c` still reads `devicetree` and
never `fdtdir`. The line numbers and links below are still from the commits in
the table. Not re-checked: the `.dtbauto` hashing question and the other
sources in the table.

## What bootc and ostree write

The answer differs by backend, so the claim in [factory#150](https://github.com/Pinniped-OS/factory/issues/150) ("bootc 1.17.5
writes no `devicetree` key") needs a scope.

**ostree backend (Fedora images today).** ostree writes the key, not bootc.
Checked in
[`ostree-sysroot-deploy.c`](https://github.com/ostreedev/ostree/blob/91a4ea846860b8c9719b4e1d634ff068614496c9/src/libostree/ostree-sysroot-deploy.c):

- At lines 1219-1250 it looks in `/usr/lib/modules/<kver>/` for a file named
  `devicetree` first, then for a directory named `dtb/`. Either one is added to
  the boot checksum.
- At lines 1910-1935 it copies the file as `devicetree-<kver>`, or the whole
  `dtb/` directory, into `/boot/ostree/<os>-<bootcsum>/`, next to that
  deployment's kernel.
- At lines 2127-2141 it writes `devicetree <path>` into the BLS entry for a
  file, and `fdtdir <path>` for a directory.

So on this backend each deployment's DTBs do sit in `/boot` with its own
kernel. Whether the bootloader uses them is a separate question (see below).
bootc's own source agrees that this is ostree's job: a comment at
[`kernel.rs:309`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/crates/lib/src/kernel.rs#L309)
says ostree installs a `devicetree` file or `dtb/` directory, and bootc leaves
them alone.

**composefs backend (the Debian lane and the armhf spike).** bootc writes the
entries itself, and they have no device tree. Checked:

- The Type 1 entry type has no device-tree field. It writes `title`,
  `version`, `linux`, `initrd`, `options` and `sort-key`, in that order
  ([`bls_config.rs:57`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/crates/lib/src/parsers/bls_config.rs#L57),
  printed at lines 129-174).
- bootc sets only these fields
  ([`boot.rs:995-1006`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/crates/lib/src/bootc_composefs/boot.rs#L995-L1006)),
  and copies only `vmlinuz` and `initrd` into `/boot/composefs-<id>/`
  (`write_bls_boot_entries_to_disk`, line 731).
- No Rust file in bootc contains `devicetree`, `fdtdir` or `dtbauto` apart
  from the `kernel.rs` comment above.

**The aboot work did not change this.** [bootc-dev/bootc#2490](https://github.com/bootc-dev/bootc/pull/2490) was merged on
2026-10-22 as [`6af0131d`](https://github.com/bootc-dev/bootc/commit/6af0131d2a335ce2212eb201e3ad8f827a1f3c9f), and that commit is already in `v1.17.5`. So the
[factory#150](https://github.com/Pinniped-OS/factory/issues/150) claim was made against a release that had the aboot work, and it
still holds on `main` for BLS entries on the composefs backend. What bootc#2490
did change for device trees (checked in `boot.rs` at `fb3813dc`):

- Commit [`c76e4e7c`](https://github.com/bootc-dev/bootc/commit/c76e4e7cd05f65bebb97b87f14f50f01d3f04ffb) adds a UKI's `.dtb` section, if present, to the boot
  digest (`compute_boot_digest_uki`, lines 652-675). `.dtbauto` sections are
  not hashed.
- An Android boot image's DTB is hashed into its digest
  (`compute_boot_digest_aboot`, lines 679-694).
- The DTB itself is the image builder's job. bootc's aboot doc says an Android
  boot image includes kernel, initrd, cmdline "and (optionally) dtb"
  ([`bootc-container-aboot.8.md:13`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/docs/src/man/bootc-container-aboot.8.md?plain=1#L13)),
  and leaves "device trees" to the image builder
  ([`bootc-experimental-composefs-aboot.7.md:72`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/docs/src/bootc-experimental-composefs-aboot.7.md?plain=1#L72)).

**What the bootloaders read.** Checked:

- Fedora's GRUB reads the BLS `devicetree` key and ignores `fdtdir`
  ([`blscfg.c:816`](https://github.com/rhboot/grub2/blob/5bec7f2750fa826b1711e3bb3bdeb189328ef6ab/grub-core/commands/blscfg.c#L816)).
  If an entry has no `devicetree` key, it falls back to a GRUB variable named
  `devicetree`, prefixed with the directory of the entry's kernel (lines
  818-821 and 924-962).
- systemd-boot reads `devicetree`
  ([`boot.c:1548`](https://github.com/systemd/systemd/blob/49865d082f5410b4290f099355d72fb90b81e887/src/boot/boot.c#L1548))
  and has no `fdtdir` handling.
- ostree's U-Boot backend turns `devicetree` into `fdt_file` and `fdtdir` into
  `fdtdir` in `uEnv.txt` (`ostree-bootloader-uboot.c:136-142`). We do not use
  that backend.
- A BLS `devicetree-dir` key was proposed and closed unmerged on 2026-01-18
  ([uapi-group/specifications#198](https://github.com/uapi-group/specifications/pull/198)).

So with GRUB or systemd-boot, a kernel that ships `dtb/` but no `devicetree`
file gets an `fdtdir` line that nothing reads. The device then boots with
whatever DTB the firmware passed in.

## Summary

| Family | Mode | Who writes the DTB | Per deployment? | Open decision |
| --- | --- | --- | --- | --- |
| PinePhone, UEFI boards | Firmware-provided DT | U-Boot or the board firmware; Pi: our sync unit | No, by design (the Pi's DTB follows one boot late) | none |
| SDM845, Tegra via chainload | BLS `devicetree` file | the image build, then ostree | Yes, on the ostree backend | [factory#78](https://github.com/Pinniped-OS/factory/issues/78) (one image per board) |
| composefs UKI | UKI `.dtbauto` | the image build (ukify) | Yes, inside each UKI | [factory#254](https://github.com/Pinniped-OS/factory/issues/254) |
| Nexus 7 2013, TouchPad | lk2nd `fdt` | the [factory#257](https://github.com/Pinniped-OS/factory/issues/257) sync unit | Yes, if the unit keeps sets | [factory#257](https://github.com/Pinniped-OS/factory/issues/257) |
| bootc aboot | DTB in the boot image | the image build (`aboot-update`) | Yes, one image per slot | [factory#254](https://github.com/Pinniped-OS/factory/issues/254) |

## Firmware-provided DT: PinePhone and UEFI boards

**Mode.** The firmware owns the device tree. The image ships no
`/usr/lib/modules/<kver>/devicetree` file.

**What writes it.**

- PinePhone: U-Boot picks the 1.1 or 1.2 DTB by reading a GPIO, and passes it
  through EFI. Not checked here; this comes from [factory#250](https://github.com/Pinniped-OS/factory/issues/250)'s reading of
  U-Boot's `board/sunxi/board.c`.
- UEFI boards with EDK2 (RK3588 and others in [hardware.md](hardware.md)): the
  firmware carries its own DTB, or uses ACPI. Not checked.
- Raspberry Pi 4 and 5 (`-rpi` overlay): the DTBs come from Fedora's
  `bcm283x-firmware` packages, are staged in `/usr/lib/pinniped-rpi/firmware`
  and copied to the ESP root by `pinniped-rpi-esp-sync`
  (`build_files/platforms/rpi/10-firmware.sh`). The Pi firmware loads them from
  there. Checked in this repo.

If the kernel ships `dtb/`, ostree writes an `fdtdir` line, and GRUB
ignores it (see above). The firmware's DT wins. Checked from source, not
booted. That Fedora's generic aarch64 kernel ships `dtb/` is inferred from the
SDM845 build checks, which find one under both the Copr and Fedora kernels;
the generic kernel package was not read.

**Kernel update.** The DT does not change, because the firmware does not
change. A new kernel that needs a newer DT runs on the old one. The Pi is the
exception, below.

**Rollback.** Same: the DT stays the firmware's, except on the Pi.

**Pi detail (read from the script, not tested).** The sync unit runs after
boot from the booted deployment's `/usr`. So the first boot after an update,
or after a rollback, uses the DTB the previous deployment synced. The next
boot uses the matching one.

**Catch.** Never ship `/usr/lib/modules/<kver>/devicetree` in a generic or
PinePhone image. ostree would write a `devicetree` line and GRUB would load
it, overriding U-Boot's revision choice. This answers [factory#250](https://github.com/Pinniped-OS/factory/issues/250)'s question
about a `devicetree` line from source: with the current images there is none.

## BLS `devicetree` file: SDM845, and Tegra via chainload

**Mode.** The image ships one board's DTB as
`/usr/lib/modules/<kver>/devicetree`. ostree copies it and writes a
`devicetree` line, and GRUB loads it.

**What writes it.**

- SDM845: `build_files/platforms/sdm845/10-kernel.sh` copies
  `dtb/qcom/<board>.dtb` to `devicetree` when `SDM845_DEVICETREE` is set, and
  `90-checks.sh` checks the copy. Checked in this repo. Without it, the phone
  boots on the DTB U-Boot hands over ([sdm845.md](sdm845.md)).
- Then ostree, as above. Checked in source.
- That GRUB on the OnePlus 6 loads the `devicetree` line and ignores `fdtdir`
  comes from [factory#252](https://github.com/Pinniped-OS/factory/issues/252). It matches the GRUB source, but it was not re-tested
  for this page.
- Tegra via chainload (Shield TV, Jetson): not checked. Nothing in this repo
  builds it yet; see [factory#150](https://github.com/Pinniped-OS/factory/issues/150).

**Kernel update.** The new kernel's `devicetree` goes into a new
`/boot/ostree/<os>-<bootcsum>/` directory, since the DTB is part of the boot
checksum. The new entry points at it. Checked in source.

**Rollback.** The old entry still points at the old directory, so the old
kernel boots with its own DTB. Checked in source.

**Catch.** One file serves one board, so `hooded:45-sdm845` with
`SDM845_DEVICETREE` set covers one phone, not three.

**Open, for [factory#78](https://github.com/Pinniped-OS/factory/issues/78) (not decided here).** Fedora's GRUB has a fallback
that could keep one image for all three phones, read in source but not
tested. ostree copies the whole `dtb/` directory into each deployment's boot
directory (line 1931). When an entry has no `devicetree` key, GRUB uses a
`devicetree` GRUB variable relative to the kernel's directory
(`blscfg.c:818-821`). So a per-phone value such as
`dtb/qcom/<board>.dtb`, set once in that phone's `grubenv`, would make GRUB
load each deployment's own copy. bootupd's static GRUB config loads `grubenv`
([`grub-static-pre.cfg:36-38`](https://github.com/coreos/bootupd/blob/3cb339fcbee2f727d5a1da067f7c5308dbe41238/src/grub2/grub-static-pre.cfg#L36-L38)).
Not checked: whether the phone's GRUB uses that config, whether the variable
is set before `blscfg` runs, and how the value gets written at install. It
does nothing on the composefs backend, which puts no DTBs in `/boot`.

## UKI `.dtbauto`: composefs backend

**Mode.** The image ships a UKI with one `.dtbauto` section per supported
board. systemd-stub picks the first one whose `compatible` matches the
firmware's DT, or matches by SMBIOS through `.hwids`. Checked in the
[UKI spec, line 68](https://github.com/uapi-group/specifications/blob/f6f91b3f6aed38686fe2f3cc33539279b9567972/specs/unified_kernel_image.md?plain=1#L68).
It is the only portable mechanism that is both per deployment and per device.

**What writes it.** ukify's `--devicetree-auto` option, once per DTB
([`ukify.py:2165`](https://github.com/systemd/systemd/blob/01386c1adc6265693873d14b27c4e3bc7d324bb8/src/ukify/ukify.py#L2165),
sections built at line 1504). `bootc container ukify` passes extra arguments
through to ukify
([`ukify.rs:68`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/crates/lib/src/ukify.rs#L68)).
Checked in source. No Pinniped image builds a UKI with DTBs yet.

**Kernel update.** The new deployment brings a new UKI with its own DTBs.
Not checked by a build.

**Rollback.** The old UKI still holds the old DTBs. Not checked by a build.

**Catches.**

- Matching needs a DT from the firmware (U-Boot gives one) or SMBIOS data.
  Not checked on any of our devices.
- bootc's UKI boot digest covers `.linux`, `.initrd` and `.dtb`, but not
  `.dtbauto` (checked, `boot.rs:652-675`). Two UKIs that differ only in
  `.dtbauto` get the same digest. What bootc does with an equal digest (for
  example a soft reboot) was not checked.

**Open.** Whether any Pinniped device goes onto the composefs lane is
[factory#254](https://github.com/Pinniped-OS/factory/issues/254).

## lk2nd `fdt`: Nexus 7 2013 and HP TouchPad

**Mode.** lk2nd reads `/extlinux/extlinux.conf` from an ext2 partition and
boots only the `default` label. It accepts `fdt` (alias `devicetree`) and
`fdtdir` (alias `devicetreedir`), and kernel, initramfs and DTB together must
fit in 50 MiB, or 124 MiB on msm8960. lk2nd's `boot.md` says 128 MiB,
but the build sets `0x07c00000` (124 MiB) in `lk2nd/project/msm8960.mk:8`
and `0x03200000` (50 MiB) in `lk2nd/boot/rules.mk:15`, as read for #257
at lk2nd commit `09fb57ef`. Also see
[lk2nd's `boot.md`](https://github.com/msm8916-mainline/lk2nd/blob/22e5fd38771dd6ae7372f9d459842fd9c0c4e205/Documentation/boot.md).
We use `fdt`, naming one file, as [factory#257](https://github.com/Pinniped-OS/factory/issues/257) plans. How lk2nd chooses a file
under `fdtdir` was not checked.

**What writes it.** The [factory#257](https://github.com/Pinniped-OS/factory/issues/257) sync script and units under
`system_files/platforms/apq8064/`, not yet in any image; see
[lk2nd.md](lk2nd.md). The script
reads bootc's BLS entries, copies kernel, initramfs and DTB to the ext2
partition and renders the label. These devices are on the Debian lane, so on
the composefs backend `/boot` has no DTB (see above). The script takes the
DTB from the deployment's own root, under `/usr/lib/modules/<kver>/dtb` or
wherever the kernel package puts it. Debian's own 7.3 armmp packages put
them flat in `/usr/lib/modules/<kver>/dtb/`. The rebuilt armhf kernel
([factory#256](https://github.com/Pinniped-OS/factory/issues/256)) is an
upstream `bindeb-pkg` package, which puts them flat in
`/usr/lib/linux-image-<kver>/`; its test image links
`/usr/lib/modules/<kver>/dtb` there. See
[armhf-qcom-kernel.md](armhf-qcom-kernel.md).

**Kernel update.** At shutdown, after bootc finalizes the update, the
script writes the new set, then switches the default label. lk2nd has no
menu, so the new kernel boots with its own DTB on the next boot. Until
something mounts a staged composefs deployment's tree, the script can't find
the new DTB and refuses ([lk2nd.md](lk2nd.md#the-device-tree)).

**Rollback.** The script keeps the previous set as a second label. A path
unit on `/boot/loader` runs it as soon as `bootc rollback` swaps the
entries, and the label points back at the previous set, DTB included,
without mounting the old deployment. Checked on an ext2 image with fixture
entries, not on a device.

## DTB inside the boot image: bootc aboot

**Mode.** One Android boot image (v2 header) or ukiboot image per deployment,
carrying the kernel, initramfs, command line and optionally a DTB. Each image
is built for one device.

**What writes it.**

- At build time `bootc container aboot` runs `aboot-update`, which builds
  `aboot-<kver>.img` under `/boot`. `/etc/aboot.cfg` and the DTB are the
  image builder's choice. Checked in the bootc docs cited above.
- At update, bootc stores the image and flashes the inactive slot with
  `aboot-deploy` at shutdown. Staging does not write a slot
  ([aboot doc, lines 80-88](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/docs/src/bootc-experimental-composefs-aboot.7.md?plain=1#L80-L88)).
  Checked in docs, not run.
- ostree also has an older path, separate from this one. An `aboot.img` in
  `/usr/lib/modules/<kver>/` is copied like the DTB, gets `aboot` and
  `abootcfg` BLS keys (`ostree-sysroot-deploy.c:1205-1211` and `2107-2124`),
  and is handled by `ostree-bootloader-aboot.c`. bootc's doc says that
  location belongs to the legacy ostree integration and does not select the
  composefs backend.

**Kernel update.** The new image, with its DTB, goes to the other slot.

**Rollback.** `bootc rollback` queues `aboot-deploy --rollback`, which boots
the previous slot with its own image and DTB. Checked in docs only. Whether a
phone's ABL honours the slot switch is untested ([factory#254](https://github.com/Pinniped-OS/factory/issues/254)).

**Catches.** The feature is marked experimental. It works only on the
composefs backend, and an ostree system cannot switch to it in place (aboot
doc, line 20), so moving the OnePlus 6 would mean a reinstall. Devices without
A/B boot slots (Nexus 7, TouchPad) cannot use it.

**Open.** Which phones take this lane is [factory#254](https://github.com/Pinniped-OS/factory/issues/254).

## The CI check (not done)

[factory#252](https://github.com/Pinniped-OS/factory/issues/252) and [factory#78](https://github.com/Pinniped-OS/factory/issues/78) ask for a check that each boot entry in a built
disk points at its own kernel's DTB. It needs a built disk, which we do not
make in CI yet, so it is still open. `90-checks.sh` already checks the image
side for SDM845 at build time, but not the disk. On a disk, the check should:

- **BLS `devicetree` file:** parse every `loader/entries/*.conf`. Assert that
  the `devicetree` path is in the same directory as `linux`, and that its bytes
  match `/usr/lib/modules/<kver>/devicetree` in that entry's deployment.
- **Firmware-provided DT:** assert that no entry has a `devicetree` line.
- **UKI:** for each UKI, extract the `.dtbauto` sections and compare them with
  that kernel's `dtb/` files.
- **aboot:** unpack each slot image's v2 header and compare its DTB with the
  deployment's kernel.
- **lk2nd:** parse the default label's `fdt` and compare the file with the
  booted, and after an upgrade the staged, deployment's DTB.

Run it after install, after `bootc upgrade` and after `bootc rollback`, so
both kernels are present.

An emulator can't stand in for the DTB itself. QEMU's `virt` machine builds
its own device tree and ignores a board's DTB, so it can't show that a board
DTB is right. For the DTB files, the gate is `dtbs_check` at kernel build time.
Two upstream projects could change that later, and are watch items, not
dependencies: QEMU's unmerged `arm-generic-fdt` series, and Renode's
`dts2repl`. Neither was checked for this page.
