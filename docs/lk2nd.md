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
| `usr/lib/systemd/system/pinniped-lk2nd-sync-entries.path` | Starts the next unit when `/boot/loader` changes |
| `usr/lib/systemd/system/pinniped-lk2nd-sync-entries.service` | Runs the script once, for a rollback while the system runs |
| `tests/test_lk2nd_sync.py` | Fixture tests, run by `.github/workflows/lk2nd-sync.yml` |
| `tests/lk2nd-ext2-image.sh` | Install, upgrade and rollback on a real ext2 image, run by the same workflow |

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

`bootc rollback` rewrites the entries at once. On the composefs backend
it writes `/boot/loader/entries.staged/` and swaps it with
`/boot/loader/entries/` by `renameat2(RENAME_EXCHANGE)`
(bootc `crates/lib/src/bootc_composefs/rollback.rs`). That swap fires
`pinniped-lk2nd-sync-entries.path`, which starts
`pinniped-lk2nd-sync-entries.service`, which runs the script. So lk2nd
boots the rolled-back deployment next, even if the device loses power
before a clean shutdown.

## Why these triggers

- **Shutdown, after finalize.** An upgrade or switch only becomes the
  default entry when the finalize unit runs at shutdown. Nothing earlier
  can render it, so `pinniped-lk2nd-sync.service` hooks the same point,
  the way bootc's own finalize unit does: a oneshot with `ExecStop`,
  ordered so it stops after the finalize units.
- **A path unit on `/boot/loader`.** A rollback needs no finalize step,
  so it should not wait for shutdown. bootc's own hook,
  `bootc-status-updated.path`, does not help here: bootc's generator
  enables it only on ostree-booted systems (`generator.rs`), and its
  target has `ConditionPathExists=/run/ostree-booted`. Our images use the
  composefs backend.
  - The path unit watches `/boot/loader`, not `/boot`. The script writes
    `/boot/extlinux` and `/boot/lk2nd`, and watching those would make it
    trigger itself.
  - `bootc upgrade` and `switch` also fire it, when they create
    `entries.staged`. That run finds the default entry unchanged and
    writes nothing.
  - It runs a separate plain oneshot. `pinniped-lk2nd-sync.service` stays
    active after boot (`RemainAfterExit`), so starting it again would do
    nothing.
  - Checked in a Fedora 45 container with systemd as init: a
    `RENAME_EXCHANGE` of two directories inside the watched directory
    started the unit. Creating `entries.staged` started it too. On ostree,
    swapping the `/boot/loader` symlink to another `loader.N` did **not**
    start it.
- **ostree.** For that reason the oneshot is also `WantedBy=`
  `bootc-status-updated.target`, which bootc starts on ostree systems
  after a rollback. The boot and shutdown runs cover ostree either way.
- **Boot.** `ExecStart` runs the script again at boot, which repairs a
  run cut short by a power cut.
- **One at a time.** Each run takes an exclusive lock on
  `/run/pinniped-os/lk2nd-sync.lock` first, so the path-triggered run and
  the shutdown run never write at once.

If `bls_dir` moves (for example, entries on a separate ESP), override
`PathChanged=` in a drop-in for the path unit.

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
- A rollback goes back to a deployment the script has already rendered.
  If its tree is not mounted, the script reuses the DTB from the set the
  live extlinux.conf keeps for it, but only if that set holds the same
  kernel and initramfs as the entry. That DTB came from the same kernel
  when the set was written.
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

## The ext2 image check

`tests/lk2nd-ext2-image.sh` makes an ext2 image with `mke2fs`, mounts it
with `fuse2fs` (no loop device, no root), and drives the real script
through these steps:

1. install A;
2. upgrade to B, staged but not finalized: the default stays A;
3. finalize at shutdown: the default is B, with A as the second label;
4. rollback: the default is A, with B as the second label;
5. a second run writes nothing.

As on a device, only the booted deployment's tree is visible, so the
rollback takes A's DTB from its kept set. Step 3 also gets the new
deployment's tree, standing in for the mount #259 has to add. The image
does not support `RENAME_EXCHANGE` under fuse2fs, so the check swaps the
entries with three renames; the end state is the same.

After each step it unmounts the image and runs `e2fsck -fn`. Then it reads
`/extlinux/extlinux.conf` and every file the default label names straight
from the image with `debugfs`, and compares them byte for byte with that
deployment's kernel, initramfs and DTB. CI runs it in a Fedora container.

Run it locally like this:

```sh
podman run --rm --device /dev/fuse --cap-add SYS_ADMIN -v "$PWD":/w:z,ro -w /w \
  registry.fedoraproject.org/fedora:45 bash -c \
  'dnf -y -q install e2fsprogs fuse2fs fuse3 python3 util-linux && bash tests/lk2nd-ext2-image.sh'
```

## What is not verified

- No QEMU boot and no device run. lk2nd runs only on Qualcomm hardware,
  not on QEMU's `virt` machine. The image check above shows the files and
  label on a real ext2 file system, not that lk2nd boots them. The tests
  use fixture entries copied from the formats in bootc's and ostree's
  source, not entries from a real `bootc upgrade`.
- The units have not run on a booted bootc system. Only the path unit's
  trigger was checked, in a container.
- How to mount a composefs deployment's tree for its DTB (see above).
- Whether the TouchPad will use the same script. Its lk2nd target has the
  50 MiB window.
