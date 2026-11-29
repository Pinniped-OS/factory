# Spike: bootc on 32-bit ARM

A proof of concept that the Pinniped OS model (a bootc image built from a
Containerfile, signed with cosign, installed and updated by bootc) works on
32-bit ARM, with the HP TouchPad as the device that motivates it. It's a
spike: nothing here is published, and `images.toml`, the main build and the
catalog don't know about it.

## Why not Fedora

Fedora dropped ARMv7 in Fedora 37, and freedesktop-sdk (the BuildStream
base looked at in factory#2) no longer builds an armv7 target. Debian still
builds armhf, ships systemd, ostree, composefs and EFI systemd-boot for it,
and bootcrew already builds bootc images on Debian. So this lane uses
`debian:forky`.

## What it builds

`Containerfile` makes one image, `monk:spike-armv7` in CI:

1. bootc is cross-built from a pinned release (`BOOTC_VERSION`) for
   `armv7-unknown-linux-gnueabihf` on the build machine's own arch, with
   `bootc-arm32-efi.patch`: two lines that let `bootc install` lay out an
   EFI disk on 32-bit ARM (upstream, bootc only does that on x86_64 and
   aarch64). `bootc-emulated-install.patch` adds an opt-in
   (`BOOTC_SPIKE_NO_HOST_MOUNTNS`) so CI can run `bootc install` under
   QEMU user emulation, where `setns()` into the host's mount namespace
   fails because emulated processes are multithreaded.
   The emulated install also passes `--allow-missing-verity`: enabling
   fs-verity on the composefs repository fails there ("filesystem does not
   support fs-verity"), most likely because QEMU user mode doesn't pass the
   ioctl through. bootc 1.17.5 ignores that flag when the target filesystem
   can hold verity, so the same patch makes an explicit flag relax the
   provisional repository too. An install on real hardware should keep
   verity on.
2. The armhf image gets Debian's `armmp` kernel, systemd, systemd-boot, a
   dracut initramfs with bootc's composefs root setup, Monk's shared CLI
   tools, the `ghcr.io/pinniped-os` signature policy, and the bootc
   filesystem layout.
3. `bootc container lint` runs last.

Left out on purpose: Homebrew (no 32-bit ARM support), Flatpak and Flathub
(no armv7 apps), distrobox and fwupd.

## The CI gate

[`.github/workflows/arm32-spike.yml`](../../.github/workflows/arm32-spike.yml)
runs on pull requests that touch this directory, weekly, and by hand:

1. Builds the image for `linux/arm/v7` into a registry on the runner.
2. Signs it with a throwaway cosign key and checks that skopeo accepts it
   under a policy `build_files/signing.sh` writes, and that the image's own
   policy requires signatures for `ghcr.io/pinniped-os`.
3. Runs `bootc install to-disk --composefs-backend --bootloader systemd`
   from the image onto a loopback disk.
4. Boots that disk with `boot-test.sh` on QEMU's 32-bit `virt` machine
   (Cortex-A15, 1 GB, EDK2 UEFI), and passes when it reaches a console
   login on bootc's composefs root.

## Building locally

```bash
docker buildx build --platform linux/arm/v7 -f spikes/arm32/Containerfile \
    -t localhost/monk:spike-armv7 --load .
```

The bases compared, the TouchPad's status and the follow-up work are in
the spike's issue.
