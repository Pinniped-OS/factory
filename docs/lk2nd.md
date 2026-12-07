# lk2nd boot entries

Some 32-bit Qualcomm devices, such as the Nexus 7 2013 (`flo`) and the HP
TouchPad, boot through [lk2nd](https://github.com/msm8916-mainline/lk2nd).
lk2nd does not read Boot Loader Specification (BLS) entries. It reads
`/extlinux/extlinux.conf` from an ext2 partition and always boots the
`default` label. bootc only writes BLS entries. This page explains how a
bootc update reaches lk2nd (#257, asked for in #143).

None of this is installed in an image yet. The files live under
`system_files/platforms/apq8064/`, which no image in `images.toml` uses.
The apq8064 overlay (#259) will install and enable them.

## The pieces

| File | What it does |
| --- | --- |
| `usr/libexec/pinniped-os/lk2nd-sync` | Reads bootc's default BLS entry and writes extlinux.conf |
| `usr/lib/pinniped-os/lk2nd-sync.conf` | Paths, DTB name and size window; override in `/etc/pinniped-os/lk2nd-sync.conf` |
| `usr/lib/systemd/system/pinniped-lk2nd-sync.service` | Runs the script at boot and at every shutdown |
| `tests/test_lk2nd_sync.py` | Fixture tests, run by `.github/workflows/lk2nd-sync.yml` |

## How an update reaches lk2nd

1. `bootc upgrade` or `bootc switch` stages a new deployment.
   - On the composefs backend, bootc writes the new entries to
     `/boot/loader/entries.staged/` and copies `vmlinuz` and `initrd` to
     `/boot/bootc_composefs-<digest>/`.
   - On the ostree backend, nothing is written to `/boot` yet.
2. At shutdown, `bootc-finalize-staged.service` (composefs) or
   `ostree-finalize-staged.service` (ostree) finalizes the deployment. The
   new entry becomes the default in `/boot/loader/entries/`.
3. Still at shutdown, after that, `pinniped-lk2nd-sync.service` stops and
   its `ExecStop` runs the script. systemd stops units in the reverse order
   it starts them, so `Before=` the finalize units puts this step after them.
4. The script picks the default entry, copies its kernel, initramfs and DTB
   to the ext2 partition, and swaps in a new extlinux.conf.
5. On the next boot, lk2nd boots the new deployment. The service's
   `ExecStart` runs the script again, which repairs a run cut short at
   shutdown.

`bootc rollback` rewrites `/boot/loader/entries/` at once. lk2nd sees the
change at the next shutdown, or at the next boot if the device lost power
first. In that case the device boots the deployment it booted before, once
more.

The script does not run while an update is only staged. A staged composefs
deployment has not had its `/etc` merged yet, and GRUB would not boot it
either. The script can prefer `entries.staged` (`staged = yes`), but only
for manual use, and only while bootc's `/run/composefs/staged-deployment`
marker exists.

## Which entry is the default

- composefs backend: the entry whose `sort-key` is `bootc-<os>-0`, or else
  the file named `bootc_<os>-<version>-1.conf`.
- ostree backend: the entry with the highest numeric `version`. ostree sets
  it to the number of deployments minus the deployment's index.

## The device tree

lk2nd needs an `fdt` line. Per #252, it names one DTB from the
deployment's own kernel. The DTB name is configuration (`dtb`).

- ostree copies the kernel's `devicetree` file or `dtb/` directory into
  `/boot` and names it in the entry. The script uses that.
- composefs writes no `devicetree` key and copies no DTB. The script looks
  in the deployment's own tree, under `usr/lib/modules/<kver>/dtb/`. It
  finds `<kver>` by comparing each `vmlinuz` there with the entry's kernel.
  The booted deployment's tree is `/`. Any other deployment's tree must be
  mounted where `deployment_root` points. **Nothing mounts it yet**, so on
  composefs an update's DTB is not found and the script refuses. That
  mount step is open work for #259.
  One lead, not tried: bootc passes `bootc internals cfs ...` through to
  composefs's `cfsctl` (bootc `crates/lib/src/cli.rs`).

## Safety

- Files go into `<partition>/lk2nd/<hash>/`, where `<hash>` is a short
  sha256 of the kernel, initramfs and DTB. Deployments with the same
  kernel share a set; their labels differ by command line. They are written to a temporary
  directory, fsynced, and renamed into place.
- extlinux.conf is written as `extlinux.conf.tmp`, fsynced, read back with
  lk2nd's parsing rules, and renamed over the old file. That rename is the
  switch. A run cut short before it leaves the old file, which names only
  complete sets.
- The label lk2nd booted before stays in the file as a second label, with
  its files. lk2nd ignores it, but it can be made the default by hand.
  Older sets are removed after the switch.
- The partition is ext2, which has no journal. A power cut during a rename
  can need an fsck. The checks above do not change that.

## Size window

lk2nd loads the kernel, initramfs and DTB into a fixed window
(`LK2ND_BOOT_MEM_SIZE`). The script refuses a set that does not fit, using
lk2nd's own layout: the initramfs at the top, 2 MiB for the DTB below it,
and the kernel from offset `0x8000`. The window is configuration.

| lk2nd target | Window | Source |
| --- | --- | --- |
| msm8960 (includes `flo`) | 0x07c00000, 124 MiB | `lk2nd/project/msm8960.mk` |
| everything else (includes msm8660, the TouchPad) | 0x03200000, 50 MiB | `lk2nd/boot/rules.mk` |

lk2nd's `Documentation/boot.md` says 128 MiB for msm8960. The build file
says 124 MiB, and the shipped config uses that. An ARM32 zImage also needs
room to decompress itself. No file size shows that, so the `headroom` key
reserves it. It is 0 until someone measures it on a device.

## What is not verified

- No QEMU or device run. The tests use fixture entries copied from the
  formats in bootc's and ostree's source.
- How to mount a composefs deployment's tree for its DTB (see above).
- Whether the TouchPad will use the same script. Its lk2nd target has the
  50 MiB window.
