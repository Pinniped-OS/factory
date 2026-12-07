# The m1n1 boot blob for A7 to A11 devices

A7 to A11 iPhones, iPads and Apple TVs have no GRUB, no systemd-boot and no
EFI. Each boot, the host pushes one blob over USB: m1n1 with Linux appended.
This page covers how bootc installs for such a device, how
[`tools/idevice/pinniped-m1n1-blob`](../tools/idevice/pinniped-m1n1-blob)
builds the blob from a deployment, and how the host keeps the blob in step
with bootc upgrades and rollbacks. It answers
[factory#277](https://github.com/Pinniped-OS/factory/issues/277), part of
[factory#93](https://github.com/Pinniped-OS/factory/issues/93).

Nothing here was booted on a device. Each claim is marked:

- **Tested:** the script's unit tests cover it, with synthetic fixtures.
- **Measured:** run once on real Fedora kernel files, on a workstation.
- **From source:** read in the code named next to it, not run.

## Ground rules

- The script takes an m1n1 binary that you built or obtained yourself, as a
  path. It does not fetch, build, vendor or contain m1n1.
- Hoolock's repositories say their maintainers forbid AI and LLM tool use.
  This page links to their public docs and source for the payload format.
  No Hoolock code is copied into this repository, and nothing here is meant
  for contribution to Hoolock.
- No Apple-derived file is read, written or shipped by the script or its
  tests ([apple-firmware.md](apple-firmware.md), from
  [factory#275](https://github.com/Pinniped-OS/factory/issues/275); that page
  and kernel-config-apple-a-series.md land with PRs #292 and #291). The
  tests use made-up bytes for m1n1, the kernel, the DTBs and the initramfs.

## bootc install without a bootloader

**Status: from source, not run.** The ticket asks for an aarch64 QEMU VM
run. This environment has no `qemu-system-aarch64` and no KVM, so it was not
done. [`.github/workflows/idevice-bootc-none.yml`](../.github/workflows/idevice-bootc-none.yml)
does the install by hand (`workflow_dispatch` only, nothing published) on a
native arm64 runner instead. The install does not boot the disk, so a VM is
not needed; bootc cannot run under QEMU user emulation
([factory#111](https://github.com/Pinniped-OS/factory/issues/111)). It has
not been run yet.

Read at bootc `main`
[`fb3813dc`](https://github.com/bootc-dev/bootc/tree/fb3813dc138cf1273763760755fdf3cb61647785).
`v1.17.5` has the same code for both backends.

**ostree backend (the Fedora lane).** `bootc install --bootloader none`
works on paper:

- bootc always sets ostree's `sysroot.bootloader` to `none` and
  `sysroot.bootprefix` to `true`
  ([`install.rs:236-243`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/crates/lib/src/install.rs#L236-L243)).
  GRUB normally reads ostree's BLS entries through bootupd.
- With `--bootloader none` it skips bootupd and logs "Skip bootloader
  installation"
  ([`install.rs:2150-2152`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/crates/lib/src/install.rs#L2150-L2152)).
- ostree deploys as usual. So `/boot` should hold
  `loader/entries/ostree-<n>.conf` and
  `ostree/<os>-<bootcsum>/vmlinuz-<kver>`, `initramfs-<kver>.img` and
  `dtb/` (or `devicetree-<kver>`), as [boot-artifacts.md](boot-artifacts.md)
  describes. Entry paths start with `/boot/` because of `bootprefix`.
- `to-disk` on aarch64 still makes a 512 MiB ESP, left empty
  ([`baseline.rs:920-938`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/crates/lib/src/install/baseline.rs#L920-L938)).
  It is harmless; nothing reads it.

**composefs backend.** It refuses `--bootloader none` for an ordinary
kernel. `validate_bootloader` fails with "Bootloader set to none is not
supported with the composefs backend unless using an aboot artifact"
([`boot.rs:2486-2509`](https://github.com/bootc-dev/bootc/blob/fb3813dc138cf1273763760755fdf3cb61647785/crates/lib/src/bootc_composefs/boot.rs#L2486-L2509)).
An Android v2 aboot image is the only artifact it accepts with `none`, and
these devices do not use one. So the second run in the ticket is expected to
fail. A composefs deployment can still feed the script through
`--modules-dir` (the deployment's `/usr/lib/modules/<kver>`), but there is
no BLS entry and no checksum to tie kernel and root together, so the drift
design below does not cover it.

**Where a deployment keeps its kernel files.** Either in `/boot` (ostree
backend, above), or in the image itself at `/usr/lib/modules/<kver>/`:
`vmlinuz`, `initramfs.img` and `dtb/`. Fedora's aarch64 kernel ships 104
DTBs under `dtb/apple/`, including `t8015-d20.dtb` to `t8015-d221.dtb`
(measured in `ghcr.io/pinniped-os/monk:45`, kernel `7.3.6-300.fc45.aarch64`).

## The blob

### Format

Hoolock's setup guide builds the blob with `cat`: m1n1, then a line
`chosen.bootargs=<cmdline>`, then the DTBs, `Image.gz` and a gzip
initramfs
([SETUP_pongoOS.md](https://github.com/HoolockLinux/docs/blob/23ebe1fbc375599221553a7e1815e5de182a6b42/tutorials/SETUP_pongoOS.md),
[SETUP_iBoot.md](https://github.com/HoolockLinux/docs/blob/23ebe1fbc375599221553a7e1815e5de182a6b42/tutorials/SETUP_iBoot.md)).
The script writes the same order and adds a terminator:

| Part | Content |
| --- | --- |
| m1n1 | the file you pass, unchanged |
| bootargs | `chosen.bootargs=<cmdline>` and a newline |
| DTBs | each DTB file, unchanged, sorted by path |
| kernel | the raw arm64 `Image`, as one gzip stream |
| initramfs | every cpio archive of the initramfs, plus any `--extra-cpio`, as one gzip stream |
| end | four zero bytes |

The rules come from m1n1's payload parser. Hoolock's `idevice` branch
([`payload.c` at d5a10ac5](https://github.com/HoolockLinux/m1n1/blob/d5a10ac52a6468484854419a6c5130f1d62073eb/src/payload.c))
matches upstream Asahi's
([`1c6e5d89`](https://github.com/AsahiLinux/m1n1/blob/1c6e5d8914628250709350418546f6bdc426f8cd/src/payload.c))
apart from the licence header. From source:

- **Parts are back to back, with no padding.** m1n1 walks the parts in order.
  It finds the end of a DTB from its header's `totalsize`, the end of a gzip
  or xz stream from the decompressor, and the end of a variable at its
  newline. Four zero bytes end the walk, so padding would stop it early.
  *Tested:* offsets, no zero words between parts, and a test-side walker that
  splits the blob the same way.
- **Alignment.** The payload starts right after m1n1. Hoolock's linker script
  ends the file on a 16 KiB boundary
  ([`m1n1.ld:162-170`](https://github.com/HoolockLinux/m1n1/blob/d5a10ac52a6468484854419a6c5130f1d62073eb/m1n1.ld#L162-L170)),
  so the script refuses an m1n1 whose size is not a multiple of `0x4000`.
  That also catches an m1n1 that already has a payload on it. Nothing in the
  payload needs aligning: m1n1 copies the kernel to a 2 MiB boundary itself.
  *Tested.*
- **Size.** m1n1 maps at most 64 MiB of payload (`_max_payload_size`,
  [`m1n1.ld:9`](https://github.com/HoolockLinux/m1n1/blob/d5a10ac52a6468484854419a6c5130f1d62073eb/m1n1.ld#L9)),
  and gives each decompression 1 GiB. The script fails over either limit and
  lists the part sizes. *Tested.*
- **Variables.** A name of at most 64 bytes and a value of at most 1024,
  ended by a newline. The script refuses a longer, multi-line or non-ASCII
  command line. *Tested.*
- **One initramfs stream.** Each cpio payload replaces the previous one, and
  m1n1 rejects an uncompressed cpio. So extra archives, such as the opt-in
  `firmware.cpio` from [apple-firmware.md](apple-firmware.md), go inside the
  same gzip stream as the initramfs, not after it. *Tested.*
- **Kernel.** m1n1 knows a raw `Image` (by `ARM\x64` at 0x38), gzip and xz.
  The script always unpacks the kernel and packs it as one gzip stream.
  *Tested.*
- **DTBs.** m1n1 uses the DTB whose root `compatible` matches the device's
  model, so the blob can carry several. The manifest lists each DTB's root
  compatibles. Which string m1n1 matches is read from source, not checked on
  a device.

The script also writes `<blob>.json`: every part's offset, size and SHA-256,
the blob's SHA-256, the kernel's page size, the initramfs archives, and the
ostree checksum when there is one. The same inputs give the same bytes.
*Tested.*

### Fedora's files do not fit as they are

*Measured* on `monk:45` (kernel `7.3.6-300.fc45.aarch64`), with a fake m1n1:

- `vmlinuz` is an EFI zboot image with a zstd payload, which m1n1 cannot
  read. The script unpacks it (format from Linux's `zboot-header.S`): a raw
  `Image` of 80,216,064 bytes, 21,779,680 bytes as gzip.
- `initramfs.img` is a 97.7 MB zstd archive, then zero padding, then a small
  gzip archive. Unpacked it is 173.5 MB of cpio; as one gzip stream, 101.5 MB.
- The payload comes to 123,476,411 bytes, almost twice the 64 MiB limit. The
  script stops with an error.

So a usable blob needs a much smaller initramfs: one built for these devices
(USB gadget networking and the root mount only), not Fedora's generic one.
It also needs a kernel these devices can run: Fedora's is 4K pages and has no
Apple USB device support
([kernel-config-apple-a-series.md](kernel-config-apple-a-series.md),
[factory#274](https://github.com/Pinniped-OS/factory/issues/274)). Both are
outside this ticket. The 1 GiB decompression limit is not a problem.

### Use

From a `/boot` (ostree backend):

```bash
tools/idevice/pinniped-m1n1-blob \
  --m1n1 /path/to/your/m1n1.bin \
  --bls-entry /mnt/boot/loader/entries/ostree-1.conf --boot-dir /mnt/boot \
  --dtb-glob 'apple/t8015-*.dtb' --page-size 16k \
  -o m1n1-linux.bin
```

The kernel command line comes from the entry, `ostree=` included. Add
arguments with `--append-cmdline`. Before building, the script recomputes
ostree's boot checksum from the kernel, initramfs and DTBs it found and
compares it with the one in the entry's `ostree=` path. Use
`--modules-dir` for a deployment's `/usr/lib/modules/<kver>`, or
`--kernel`, `--initramfs`, `--dtb` and `--cmdline` for loose files. Python
3.14, or the `zstd` command, is needed for Fedora's zstd files; nothing else
outside the standard library.

Tests: `python3 -m unittest discover -s tests -p test_m1n1_blob.py`, run by
[`m1n1-blob.yml`](../.github/workflows/m1n1-blob.yml).

## Keeping kernel and root in step

After `bootc upgrade` or `bootc rollback` the device's default deployment
changes, but the device cannot rebuild its own blob: the host does that. If
the host's blob is stale, the kernel and the root it mounts can drift apart.

### What ostree already gives us

From source (ostree
[`91a4ea84`](https://github.com/ostreedev/ostree/tree/91a4ea846860b8c9719b4e1d634ff068614496c9)):

- The entry's command line holds
  `ostree=/ostree/boot.<N>/<os>/<bootcsum>/<serial>`
  (`ostree-sysroot-deploy.c:2146`). The initramfs mounts the deployment that
  path points to.
- `bootcsum` is the SHA-256 of the kernel, the initramfs and the device trees
  (`dtb/` files in name order), the very files that go into the blob
  (`ostree-sysroot-deploy.c:1161-1250`, `checksum_dir_recurse`). The script
  checks this.
- Every deployment change flips `N` between 0 and 1, and cleanup deletes the
  old `/ostree/boot.<N>` link (`ostree-sysroot-cleanup.c:185-230`).

So a blob built from one BLS entry, with that entry's command line, cannot
mount a root for a different kernel. Its path names a deployment with the
same boot checksum, so the same kernel, initramfs and DTBs, or it names
nothing. After any upgrade or rollback the old `boot.<N>` link is gone, so
every blob built before the change names nothing, and the boot stops in the
initramfs when ostree-prepare-root cannot find the path. A stale blob fails
closed. It never boots a mismatched pair. Not booted; this follows from the
source above.

The cost: "fails closed" means a device that will not boot until the host
builds a fresh blob. It does not fall back to the previous deployment on its
own, and a blob the host kept from before the change does not help either.

### Options

| Option | How the host learns what to boot | When it goes wrong | Fails safely? |
| --- | --- | --- | --- |
| Fetch from the device | The host reads `loader/entries/` and the files they name, from the phone, and builds with `--bls-entry`. | Timing. bootc stages updates, and ostree writes the new entries at shutdown (`ostree-finalize-staged`), when the phone is going down. A fetch while it runs sees the old entries. | Yes. A fetch at the wrong time gives a stale blob, and that fails closed. The boot checksum check proves the files match the entry. |
| Keep a copy on the host | The host reuses the blob it built last. | Right until the device changes deployments; after that it is stale. The host cannot compute the new `ostree=` path itself: `N` and the serial are device state. | Yes, through the same binding, but alone it can never follow an upgrade. |
| Manifest signed like the image | The release carries signed digests of kernel, initramfs and DTBs; the host builds from its own pull of the image by digest. | It proves the files are genuine, not which deployment the device wants or its `ostree=` path. | Not by itself. It protects integrity, not selection. |

### Recommendation

Fetch from the device, with a host copy for ordinary reboots. Add the signed
manifest later, as an integrity check on what was fetched.

1. **Keep the current blob on the host**, keyed by its `ostree=` path and
   boot checksum. Reuse it for every boot where nothing changed, which is
   most of them.
2. **Rebuild from the device after a change.** The safe way to read the new
   entries is after the phone has written them, so from a known-good rescue
   boot: a blob with our own small initramfs and no `ostree=` argument that
   exposes the phone's `/boot` read-only over the USB link. The host reads
   the entries, builds with `--bls-entry`, and boots the result. The same
   rescue boot recovers from any blob that stops in the initramfs, so a
   stale blob never leaves the phone stuck. Not built; a design.
3. A shorter path, if it works: have the phone write its entries before it
   goes down (a deploy that is not staged), so the host can fetch over the
   network before the reboot. Whether bootc offers that, and what it does to
   the `/etc` merge, is not checked.
4. **Never build a blob with a hand-written command line** for an ostree
   deployment. Without the entry's `ostree=` path the binding is gone.
5. Later, check fetched files against the release's signed digests. Not part
   of [factory#277](https://github.com/Pinniped-OS/factory/issues/277).

Open: ostree-prepare-root may also accept a direct
`/ostree/deploy/<os>/deploy/<checksum>.<serial>` path, which would survive
the `boot.<N>` flip and let a kept blob boot the old deployment while it
exists. Not checked; it would also give up the boot checksum binding.

On A7 to A10 there is no usable internal storage
([factory#93](https://github.com/Pinniped-OS/factory/issues/93),
[factory#276](https://github.com/Pinniped-OS/factory/issues/276)), so the root
can only be in RAM or served by the host over the USB link (NFS or NBD;
inferred, not tried). In the network case the host holds the disk and reads
`/boot` directly, so there is nothing to fetch, no rescue boot, and no
drift. The fetch step matters only for A11 phones with the root on internal
NVMe.

## If an EFI handover existed

[factory#276](https://github.com/Pinniped-OS/factory/issues/276) found it
**not reachable** today: U-Boot has no A-series support, A7 to A10 have no
storage to read, and on A11 it would need a new U-Boot port (A11 NVMe mode,
SART, mailbox, memory map). If that changed on A11:

- bootc would install with `--bootloader grub` or `systemd` as on any EFI
  board. The blob would shrink to m1n1 plus U-Boot, built once, and the
  host would stop rebuilding it per deployment.
- The drift problem would go away: GRUB reads the BLS entries on the device,
  as on every other Pinniped device.
- Device trees would come from the firmware: U-Boot passes on the tree m1n1
  built, the "firmware-provided DT" mode in
  [boot-artifacts.md](boot-artifacts.md).
- This script would only build the fixed m1n1-plus-U-Boot blob, without
  `--bls-entry`. The host would still run the boot ROM exploit on every cold
  boot.

A7 to A10 and the Apple TVs would not change.

A cheaper idea for A11 only, also from #276 and also untested: m1n1's own
chainloading. The host would push one small, fixed m1n1 with a `chainload=`
variable naming a partition and a file. That first m1n1 reads a second-stage
m1n1, with the DTBs, kernel and initramfs appended, from a FAT partition on
the phone, and jumps to it. A hook on the phone would rewrite the second
stage after each deploy, so the host would no longer rebuild anything. This
is the same split as Asahi's stage 1 and stage 2 on M1 Macs. It needs the
chainload path to work on A11, which #276 could not confirm, and a
second-stage builder that runs on the device. Hoolock's fork builds with
`CHAINLOADING=1`; see
[its `chainload.c`](https://github.com/HoolockLinux/m1n1/blob/d5a10ac52a6468484854419a6c5130f1d62073eb/src/chainload.c)
and #276's findings in
[factory#93](https://github.com/Pinniped-OS/factory/issues/93). If #280 gets
an A11 to boot, test this before anyone looks at U-Boot.

## Gaps

- No `bootc install` was run, on either backend. The workflow exists but has
  not run. The `/boot` layout and the composefs refusal are from source.
- No blob was booted. That m1n1 accepts the layout is read from its parser,
  not tried. The test-side walker was written from the same reading, so it
  checks the script against our understanding, not against m1n1.
- The `zstd` command fallback (for Python before 3.14) is only exercised in
  CI; the workstation had Python 3.14 and no `zstd` command.
- The blob from a real Fedora deployment is over the 64 MiB limit; no small
  initramfs exists yet.
- The fetch-before-boot flow, the host's two-blob store and any signed
  manifest are a design, not code.
- That the 16 KiB end alignment holds for `m1n1.bin` (pongoOS) as well as
  `m1n1-idevice.macho` (iBoot) is inferred from the linker script both are
  cut from.
