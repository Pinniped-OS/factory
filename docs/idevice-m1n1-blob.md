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

**Status: run once on arm64** ([run 47820930559](https://github.com/Pinniped-OS/factory/actions/runs/47820930559)).
The ticket asked for an aarch64 QEMU VM run. Nothing here could run one: this
environment has no `qemu-system-aarch64` and no KVM. [`.github/workflows/idevice-bootc-none.yml`](../.github/workflows/idevice-bootc-none.yml)
does the install by hand (`workflow_dispatch` only, nothing published) on a
native arm64 runner instead. The install does not boot the disk, so a VM is
not needed; bootc cannot run under QEMU user emulation
([factory#111](https://github.com/Pinniped-OS/factory/issues/111)). It ran
once for #277 (run 47820930559, recorded on that issue); this section
predates that run.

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

### A smaller initramfs

[factory#298](https://github.com/Pinniped-OS/factory/issues/298). On arm64,
#277's run measured the stock initramfs at 101,576,479 bytes as gzip, against
a 21,802,906-byte kernel and a 67,108,864-byte limit. The fix is a dracut
drop-in for -idevice images:

- [`90-pinniped-idevice.conf`](../system_files/platforms/idevice/usr/lib/dracut/dracut.conf.d/90-pinniped-idevice.conf)
  keeps the kernel modules and dracut modules listed below.
- [`91-pinniped-idevice-no-netroot.conf`](../system_files/platforms/idevice/usr/lib/dracut/dracut.conf.d/91-pinniped-idevice-no-netroot.conf)
  also drops the network root parts. It is a separate file so that a
  network-root build can leave it out.

No image uses them yet. There is no -idevice overlay, and an overlay would
need to regenerate the initramfs after copying them in.
[`idevice-bootc-none.yml`](../.github/workflows/idevice-bootc-none.yml) builds
a test image from the base image with the drop-ins
([`tests/idevice/initramfs.Containerfile`](../tests/idevice/initramfs.Containerfile)).
It regenerates the initramfs with the command from Fedora's bootc docs
(`dracut -vf /usr/lib/modules/$kver/initramfs.img "$kver"`, from
[initramfs.adoc](https://gitlab.com/fedora/bootc/docs/-/blob/main/modules/ROOT/pages/initramfs.adoc)).
It then installs that image with `--bootloader none` and builds the blob
under the default 64 MiB limit. The job fails if the blob is over the limit.

**Status: measured on arm64** in
[run 47968229287](https://github.com/Pinniped-OS/factory/actions/runs/47968229287):
the -idevice initramfs is 23.3 MB as gzip, and the blob's payload is 45,272,790
bytes, 20.8 MiB under the limit. The x86_64 numbers below come from an earlier
local dry run. The workflow logs everything needed to tune the drop-in:

- each initramfs by size, with [`tools/idevice/initramfs-report`](../tools/idevice/initramfs-report);
- the drop-in's module names, resolved against the kernel;
- the blob's parts and headroom, which pinniped-m1n1-blob now writes as
  `blob.headroom` in its JSON report.

#### hostonly or an explicit list

From dracut's source and man page (dracut-ng tag `111`, the version in
`fedora-bootc:45`, and `main`), the answer is an explicit list:

- hostonly includes what the machine running dracut needs. In a container
  build, that machine is the CI runner, not the phone. The base image sets
  `hostonly=no` for this reason (`20-bootc-base.conf`). The workflow logs the
  size of one `--hostonly` rebuild as a data point only.
- `add_drivers` only adds to the generic set.
- Only a non-empty `drivers` list skips the generic set. That set is every
  block, USB host, PCI, clock, PHY, crypto and filesystem driver, and their
  firmware (`if [[ -z $drivers ]]` in `modules.d/70kernel-modules/module-setup.sh`).

#### What is kept

| Need | How |
| --- | --- |
| ostree root setup, composefs | `ostree` and `bootc` dracut modules (the base image adds them); `erofs`, `overlay` and `loop` for composefs, enabled in `fedora-bootc:45`'s `prepare-root.conf` |
| Root filesystem | `xfs` (bootc's default here) and `ext4` (built in) |
| A11 internal storage (#93) | `nvme-apple`, `apple-mailbox`, `apple-rtkit`, `apple-sart`, `apple-dart` |
| USB device mode | `dwc2`, `libcomposite`, and the NCM, ECM, ACM and mass storage gadget functions |
| Console | `simpledrm` (the bootloader's framebuffer) and `samsung_tty` (the UART). Fedora's aarch64 config builds both in, as far as checked here; the CI module check confirms it on each run |
| Other | `pinctrl-apple-gpio`; `apple_wdt`, in case the boot chain leaves the watchdog running |

#### What is dropped, and why

| Dropped | Why |
| --- | --- |
| The generic kernel module set and its firmware | Replaced by the list above. This holds every GPU, Wi-Fi, Ethernet, SCSI, MMC and other platforms' driver and their firmware. |
| `plymouth`, `drm` | No splash screen. The console is simpledrm. |
| `lvm`, `dm`, `mdraid`, `dmraid`, `multipath`, `btrfs` | The install makes one XFS root, with none of these. |
| `crypt` and its relatives, Clevis, `tpm2-tss`, `fido2`, `pkcs11`, `fips`, `nss-softokn` | No disk encryption on these devices (#93: not working), and no FIPS mode. |
| `virtiofs`, `qemu`, `iscsi`, `fcoe`, `nvmf`, `cifs`, live-image modules | Virtual machine, data-centre and live media. |
| File 91 only: `network` and its back ends, `kernel-network-modules`, `nfs`, `nbd` | See below. Delete file 91 to keep them. |
| `i18n` | Fedora's `01-dist.conf` sets `i18n_install_all=yes`, which copies every console keymap and font (about 3 MB). There is no keyboard to map. |
| `qcom-adsp`, `bluetooth`, `pcmcia`, `resume`, `rngd`, `memstrack`, `biosdevname`, `ssh-client`, `walinuxagent` | Other hardware and services. |

On the network root: A7 to A10 have no usable internal storage, so their root
would come from the host over USB gadget networking (#93; inferred, not
tried). That cannot work from this initramfs today, for two reasons. Nothing
in it sets up a configfs gadget, so the gadget modules load but give no link.
And Fedora's `dwc2` lacks the Apple glue that Hoolock's kernel carries. Until
both are fixed, the network stack is dead weight, and a large one:
NetworkManager, the NFS client, and every wired Ethernet driver with its
firmware. A network-root build would need a gadget setup hook and a much
narrower driver list (for example `hostonly_nics` or an explicit list), not
dracut's defaults.

#### Options checked against dracut's documentation

These are checked against `man/dracut.conf.5.adoc` and `dracut.sh` at tag
`111` and on `main`:

- `drivers+=`: "exclusively include" these kernel modules. From source,
  dracut installs them without checking that they exist (`instmods $drivers`),
  so a wrong name drops out with no error. The workflow resolves every name
  with `modinfo` in the image. It fails on a name that is neither built in
  nor in the new initramfs.
- `filesystems+=`: "exclusively include" these filesystem modules. From
  source, this list is checked (`instmods -c`), so a missing one stops the
  build.
- `omit_dracutmodules+=`: the man page warns that dracut cannot always tell
  when an omitted module was needed. From source, an omit beats an add. If a
  module in `add_dracutmodules` (here `ostree`, `bootc`, `systemd-initrd`
  and the others from `20-bootc-base.conf`) needs an omitted one, dracut
  prints "Module ... cannot be installed" and exits 1. A missing dependency of
  a module dracut only picked by itself is skipped with an error line.
- `hostonly`, `add_drivers`: as described above.

#### Measured so far: an x86_64 dry run

No arm64 image was on the workstation, and pulling one was not allowed. So
dracut ran in the `quay.io/fedora/fedora-bootc:45` x86_64 image already there
(dracut 111, ostree 2026.4, bootc 1.17.1, kernel 7.3.6), with the drop-ins
mounted in, through `podman run`. No image was built or pulled. dracut
exited 0, and the new initramfs's `modules.txt` lists all six modules the
base image adds. dracut logs one error, "installing '/root' to '/root'"; a
rebuild with no drop-ins logs the same line and also exits 0, so it is not
from the drop-ins. These sizes leave
out the 17.4 MB x86 microcode archive, which arm64 does not have:

| initramfs (x86_64) | files | kernel modules | cpio bytes | gzip -9 | xz |
| --- | --- | --- | --- | --- | --- |
| stock | 2,883 | 1,063 | 169,338,880 | 103,347,840 | 90,692,644 |
| -idevice, with network root (file 91 left out) | 940 | 386 | 107,197,952 | 59,810,188 | 51,003,124 |
| -idevice | 418 | 65 | 55,330,816 | 25,340,237 | 19,694,576 |

The stock x86_64 gzip size (103.3 MB) is close to #277's arm64 one
(101.6 MB). In the -idevice initramfs, most of what is left is systemd and
its libraries, OpenSSL's libcrypto, glib (for ostree-prepare-root), bash,
bootc's `initramfs-setup` (1.2 MB), the XFS module and fsck tools, and `vi`
(1.9 MB, from Fedora's `install_optional_items` for the rescue shell). The
stock image's extra 4-entry gzip archive (`/dev/random`, `/dev/urandom`) is
not in the regenerated one. Nothing suggests this matters, since devtmpfs
provides both, but it is not checked.

**Estimate, not measured on arm64:** about 25 to 28 MB of gzip initramfs.
With the 21.8 MB kernel and 0.17 MB of DTBs, that is a payload of about 47 to
50 MB, leaving about 17 to 20 MB of headroom under 67,108,864 bytes. The
reasoning: the drop-in removes the same parts on both architectures, the
stock sizes match within 2%, and the arm64 userspace should be about the same
size. The network root variant would not fit with gzip (about 60 MB of
initramfs plus the kernel).

#### Compression

m1n1 reads gzip and xz streams (`payload.c`, read at Asahi `1c6e5d89`). Its
xz decoder, minlzlib (`src/minilzlib/xzstream.c`, the same in Hoolock's
fork), takes one stream with one block, no filter but LZMA2 (so no BCJ), no
size fields in the block header, and compares the block check as a CRC32.
Python's `lzma` writes that shape with `check=CHECK_CRC32` and an LZMA2-only
filter chain. `initramfs-report` builds such a stream, checks its shape
(*tested*), and reports its size next to gzip. In the dry run, xz was 22%
smaller than gzip for the -idevice initramfs. pinniped-m1n1-blob still writes
gzip only. xz is the next lever if the kernel grows. That m1n1 decodes
Python's xz output is from source, not tried.

#### Booting it in a VM

The workflow also boots the installed -idevice disk in an arm64 QEMU `virt`
VM ([`tests/idevice/vm-boot.py`](../tests/idevice/vm-boot.py)). The job fails
unless the boot gets through the initramfs into the deployment.

- **The initramfs is a test-only variant.** The drop-in's `drivers` list is
  exclusive and has no virtio drivers, so with the shipped initramfs a VM
  sees no disk. The workflow rebuilds it with the same drop-ins plus
  [`tests/idevice/99-pinniped-idevice-vm-test.conf`](../tests/idevice/99-pinniped-idevice-vm-test.conf),
  which adds `virtio_mmio`, `virtio_blk` and `amba-pl011` (the virt
  machine's UART) to the same list. Its size is in the job summary. It is
  never used for a blob or for the size gate.
- **The kernel is the one on the installed disk.** Fedora's vmlinuz is an
  EFI zboot image with a zstd payload. QEMU 8.2.2, the version Ubuntu 24.04
  ships, unpacks a zboot image for `-kernel` only if it is gzip
  (`unpack_efi_zboot_image` in `hw/core/loader.c` at `v8.2.2`). So the
  script unpacks it to a raw Image with pinniped-m1n1-blob's own parser and
  boots that directly. No UEFI firmware is involved.
- **The command line is the BLS entry's** (`root=UUID=… rw ostree=…`), plus
  `console=ttyAMA0` and `systemd.show_status=1`. The disk is attached with
  `snapshot=on`, so it stays as installed.
- **KVM or TCG.** KVM with `-cpu host` if the runner's `/dev/kvm` is usable,
  otherwise TCG with `-cpu max`. The boot gets 5 minutes with KVM and 45
  with TCG before it counts as a timeout. The summary says which was used.
- **What counts as a pass**, read from the serial log:
  1. systemd's status line for `ostree-prepare-root.service` ("OSTree
     Prepare OS/") finishing;
  2. then the initrd starting the switch root (`initrd-switch-root.target`
     or `.service`, "Switch Root", or systemd's "Switching root.");
  3. then a line from the real root's systemd after the switch: its welcome
     banner, a sysinit, basic or multi-user target, or a login prompt.

  An emergency shell (including sulogin's locked-root message, since Fedora
  bootc locks root), a dracut initqueue timeout, a device timeout, a failed
  prepare-root or `/sysroot` mount, or a kernel panic before step 3 fails
  the run. So do a timeout and QEMU exiting early. Problems after step 3
  belong to the real root, not the initramfs: they are listed as warnings.

What a pass shows: the initramfs's userspace works. That covers systemd,
udev, the root lookup by UUID, the XFS module, `ostree-prepare-root`
(composefs, `erofs`, `overlay` and `loop` included) and the switch into the
deployment. None of the drop-in's `omit_dracutmodules` lines removes
something that part of the boot needs.

What it cannot show: anything about the Apple hardware drivers. The
storage path (`nvme-apple`, `apple-rtkit`, `apple-sart`, `apple-dart`,
`apple-mailbox`), the USB gadget drivers, `samsung_tty` and `simpledrm` are
in the initramfs, but nothing loads them in a VM. Only real hardware can
test them. Neither can the VM test the 16K-page kernel A9 to A11 need.

#### Not verified

- The VM boot passed once, under TCG, because the runner has no `/dev/kvm`
  ([run 47972544865](https://github.com/Pinniped-OS/factory/actions/runs/47972544865)).
  It took 180 s: `ostree-prepare-root.service` finished, the initrd reached
  `initrd-switch-root.target`, and Fedora 45's own systemd started. It was
  stopped before a login prompt, which the check does not require. That shows
  the test variant, which adds virtio drivers, works. The shipped initramfs
  differs only by those drivers.
- That the A11 storage list is complete. It comes from #93's reading of the
  device trees and the NVMe driver. Whether the A11 ANS path needs DART is
  not checked.
- The kernel itself. Fedora's kernel uses 4K pages, and A9 to A11 need 16K
  pages. A 16K-page kernel is out of scope for #298 (see
  [kernel-config-apple-a-series.md](kernel-config-apple-a-series.md) and
  #93). It also needs Hoolock's USB patches, which would bring their own
  module names for the PHY and `dwc2` glue; add them to `drivers` then.
- Fedora updates can move files between dracut modules. The module-name
  check and the size limit check catch the effect, but only when the
  workflow runs.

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

- When this page was written, no `bootc install` had run. #277's run
  (47820930559) later confirmed the ostree install and the composefs
  refusal; see that issue.
- No blob was booted. That m1n1 accepts the layout is read from its parser,
  not tried. The test-side walker was written from the same reading, so it
  checks the script against our understanding, not against m1n1.
- The `zstd` command fallback (for Python before 3.14) is only exercised in
  CI; the workstation had Python 3.14 and no `zstd` command.
- The blob from a real Fedora deployment is over the 64 MiB limit with the
  stock initramfs. The -idevice drop-in ([A smaller initramfs](#a-smaller-initramfs))
  has been dry-run on x86_64 only; its arm64 blob size is an estimate until
  the workflow runs.
- The fetch-before-boot flow, the host's two-blob store and any signed
  manifest are a design, not code.
- That the 16 KiB end alignment holds for `m1n1.bin` (pongoOS) as well as
  `m1n1-idevice.macho` (iBoot) is inferred from the linker script both are
  cut from.
