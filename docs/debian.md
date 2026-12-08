# Monk on 32-bit ARM (Debian forky, armhf)

The Pinniped OS model (a bootc image built from a Containerfile, signed with
cosign, installed and updated by bootc) on 32-bit ARM, with the HP TouchPad
as the device that motivates it. It started as a spike and is now published
as `ghcr.io/pinniped-os/monk:forky` (also `monk:forky-YYYYMMDD` and
`monk:debian`, see [tags.md](tags.md)), signed with the factory key. Its files
live in `debian/` (the image) and `tests/debian/` (the install and boot
gate); folding it into the factory's matrix is factory#147.

## Why not Fedora

Fedora dropped ARMv7 in Fedora 37, and freedesktop-sdk (the BuildStream
base looked at in factory#2) no longer builds an armv7 target. Debian still
builds armhf, ships systemd, ostree, composefs and EFI systemd-boot for it,
and bootcrew already builds bootc images on Debian. So this lane uses
`debian:forky`.

## What it builds

`debian/Containerfile` makes one image, `monk:forky` for `linux/arm/v7`:

1. bootc is cross-built from a pinned release (`BOOTC_VERSION`) for
   `armv7-unknown-linux-gnueabihf` on the build machine's own arch, with
   `debian/bootc/arm32-efi.patch`: two lines that let `bootc install` lay out an
   EFI disk on 32-bit ARM (upstream, bootc only does that on x86_64 and
   aarch64).
2. The armhf image gets Debian's `armmp` kernel, systemd, systemd-boot, a
   dracut initramfs with bootc's composefs root setup, Monk's shared CLI
   tools, the `ghcr.io/pinniped-os` signature policy, and the bootc
   filesystem layout.
3. `bootc container lint` runs last.

Left out on purpose: Homebrew (no 32-bit ARM support), Flatpak and Flathub
(no armv7 apps), distrobox and fwupd.

## The CI gate

[`.github/workflows/arm32-spike.yml`](../.github/workflows/arm32-spike.yml)
runs on pull requests and pushes to main that touch these files, weekly,
and by hand:

1. Builds the image for `linux/arm/v7` into a registry on the runner.
2. Signs it with a throwaway cosign key and checks that skopeo accepts it
   under a policy `build_files/signing.sh` writes, and that the image's own
   policy requires signatures for `ghcr.io/pinniped-os`.
3. Runs `bootc install to-disk --composefs-backend --bootloader systemd`
   onto a blank disk with `vm-install.sh`, inside a 32-bit `virt` VM that
   boots the image's own kernel and initramfs with the image as its root.
   QEMU user emulation can't run the install: it lacks syscalls bootc
   needs (setns from a multithreaded process, the new mount API, the
   fs-verity ioctl).
4. Boots that disk with `boot-test.sh` on QEMU's 32-bit `virt` machine
   (Cortex-A15, 1 GB), and passes when it reaches a console login on
   bootc's composefs root. It boots twice, once under each UEFI firmware:
   EDK2 (AAVMF32, from `qemu-efi-arm`) and U-Boot's EFI (`qemu_arm/u-boot.bin`
   from `u-boot-qemu`, whose distro boot finds `EFI/BOOT/BOOTARM.EFI`).
   EDK2 upstream is winding down 32-bit ARM and Debian may drop
   `qemu-efi-arm`; when the package is gone the EDK2 boot is skipped with a
   warning and the U-Boot boot is the gate. Each boot checks that the kernel
   reports the expected firmware. Locally, `FIRMWARE=auto` (the default)
   picks EDK2 if it is installed, else U-Boot; `FIRMWARE=edk2` or `uboot`
   forces one. `boot-test-firmware.sh` tests that choice with a fake QEMU.
5. On main only, once 1 to 4 pass: pushes that same image to
   `ghcr.io/pinniped-os/monk` by digest, tags it `forky`, `forky-YYYYMMDD`
   and `debian`, signs it with the factory key (`SIGNING_SECRET`), checks it
   with `cosign verify --key keys/cosign.pub`, and pulls it back through the
   image's own signature policy the way bootc will. It never publishes
   unsigned.

## Building locally

```bash
docker buildx build --platform linux/arm/v7 -f debian/Containerfile \
    -t localhost/monk:forky --load .
```

The bases compared, the TouchPad's status and the follow-up work are in
the spike's issue.
