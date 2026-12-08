# PinePhone microSD image

The tools and checks for booting Pinniped OS on a PinePhone (Allwinner A64,
aarch64, 2 GB) from a microSD card, with no change to the phone's eMMC
(factory#250). The first boot on the real phone is factory#251 and is a
hands-on runbook, not something CI does.

## What the image is

The generic aarch64 disk image of `monk:45`, exactly what `bootc install
to-disk --generic-image` makes (GPT, a 512 MiB ESP at 1 MiB and a root partition with `/boot` on it),
plus Fedora's `pinephone/u-boot-sunxi-with-spl.bin` written at **128 KiB**
(sector 256) in the gap before the first partition. Nothing else changes.

- The A64 boot ROM looks for the SPL on a microSD card at 8 KiB (sector 16)
  and then at 128 KiB (sector 256). 8 KiB is inside a GPT disk's partition
  entry array (sectors 2 to 33), so a GPT disk can only use 128 KiB. That
  offset is documented for all ARM64 Allwinner SoCs; that the PinePhone's ROM
  tries it is not confirmed from this side, and #251 tests it.
- U-Boot's distro boot finds `EFI/BOOT/BOOTAA64.EFI` on the ESP (Fedora's
  shim, which runs GRUB), and GRUB reads bootc's BLS entries.
- Mainline U-Boot picks the 1.1 or 1.2 device tree from GPIO PL6. If a BLS
  entry carries a `devicetree` line, GRUB's device tree overrides that pick,
  so `check-bls.sh` fails the build if one appears. bootc 1.17.1 with ostree
  2026.4 writes `devicetree` only when the deployment has a single
  `devicetree` file, and `fdtdir` when it has a `dtb/` directory. Fedora's
  kernel package has the latter and GRUB's `blscfg` ignores `fdtdir`, so the
  PL6 choice survives. CI reads the real entries to keep this true.

## Scripts

| Script | What it does | Needs |
|---|---|---|
| `get-uboot.sh OUTDIR` | Installs `uboot-images-armv8` in a Fedora container and copies the PinePhone and `qemu_arm64` builds out, with versions and hashes in `uboot.txt` | podman |
| `build-image.sh IMAGE OUT.raw U-BOOT-BIN` | Installs the image to a raw disk, then runs `write-firmware.sh` | root podman, aarch64 |
| `write-firmware.sh [--check] DISK U-BOOT-BIN` | Writes the firmware at 128 KiB after checking the disk (see below) | sfdisk, jq |
| `check-bls.sh DISK` | Lists the ESP, requires `EFI/BOOT/BOOTAA64.EFI`, prints each boot entry, fails on a `devicetree` line | mtools, e2fsprogs, sfdisk |
| `boot-test.sh DISK QEMU-U-BOOT [LOG]` | Boots the disk on QEMU `virt` with U-Boot's `qemu_arm64`: U-Boot, the ESP binary, GRUB, the BLS entry | qemu-system-aarch64 |
| `dtbs-check.sh LINUX-TREE [DTB-DIR]` | `make CHECK_DTBS=y` on the three PinePhone device trees, and the same schemas against the image's shipped DTBs | dtschema, a C toolchain |
| `test-write-firmware.sh`, `test-check-bls.sh` | Unit tests of the writer and of the boot entry check, on synthetic disks | sfdisk, jq, mkfs.fat, mke2fs, mtools |

`write-firmware.sh` refuses to run unless the disk is GPT with 512-byte
sectors, the firmware has the `eGON.BT0` header, ends before the first
partition, and the space it uses is empty (or already holds the same
firmware, so a second run is a no-op). Block devices need
`ALLOW_BLOCK_DEVICE=1` and no mounted partitions. Afterwards it reads the
firmware back and checks that the GPT, the first 34 sectors and the first
partition are unchanged.

## Room for the firmware

The firmware ends before the first partition at 1 MiB, so it has 896 KiB from
128 KiB. Fedora 45's `u-boot-sunxi-with-spl.bin` leaves about 33.7 KiB spare.
`write-firmware.sh` prints the figure and fails when the firmware does not fit,
so a larger U-Boot shows up as a failing build rather than a corrupted ESP.

## The backup card (factory#251)

`backup/` builds a derived image whose one job is to copy the phone's eMMC onto
the card, read-only, on boot; see
[`docs/pinephone-first-boot.md`](../../docs/pinephone-first-boot.md).
`backup-test.sh CARD-IMAGE QEMU-U-BOOT` boots it on QEMU with a stand-in eMMC
and checks the copy, that the stand-in is unchanged, that the card's root grew
to fit it, that a power button press during the copy is ignored, and that a
second boot keeps the first copy. `test-backup-finish.sh` checks that only a
checked copy shows green. CI publishes the tested
card image as the artifact `pinephone-backup-card`.

## The Phosh test card (factory#251)

`phosh/` builds a derived Hooded image for a first look at the phone: greetd
logs straight in to Phosh as `pinniped`, a user with no password. SSH and
automatic updates are masked, and the eMMC is read-only, as on the backup card.
`phosh-test.sh CARD-IMAGE QEMU-U-BOOT` boots it on QEMU and waits for Phosh. The
workflow publishes the card image as the artifact `pinephone-phosh-card`.
Neither the image nor the test says anything about the panel, `lima`, touch,
Wi-Fi or speed on the phone.

## What the QEMU test does not prove

QEMU has no Allwinner A64 model. The boot test covers the flow after U-Boot
(distro boot, the ESP binary, GRUB, the BLS entry) on a different board with
different firmware. It does not cover the boot ROM finding the SPL, the SPL
bringing up DRAM, the PL6 revision pick, or the kernel on the phone's own
device tree. Those are what #251 tests on the device.

## Run it by hand

```bash
spikes/pinephone/get-uboot.sh work/uboot
sudo podman pull ghcr.io/pinniped-os/monk:45
spikes/pinephone/build-image.sh ghcr.io/pinniped-os/monk:45 work/pinephone.raw \
    work/uboot/u-boot-sunxi-with-spl.bin ghcr.io/pinniped-os/monk:45
spikes/pinephone/check-bls.sh work/pinephone.raw
spikes/pinephone/boot-test.sh work/pinephone.raw work/uboot/qemu_arm64-u-boot.bin
```

Writing a card is #251's runbook, not a step here.
