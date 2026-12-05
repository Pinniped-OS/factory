# Alpine (musl) bootc spike

A Monk-equivalent bootc image built on Alpine Linux, to find out whether a
musl base can carry the same bootc lifecycle as the Fedora images. It is the
first step toward a "postmarketOS on bootc" lane: postmarketOS, now Nura, is
Alpine underneath, so an Alpine bootc image is the base that could consume
its device packages (pmaports) later.

Nothing here is published. `images.toml`, `build.yml` and the catalog are
untouched; `.github/workflows/alpine-spike.yml` is the only gate.

## What it proves

The workflow builds `spikes/alpine/Containerfile` for x86_64, runs
`bootc container lint`, signs the image with a throwaway cosign key and checks
the signature against the policy `build_files/signing.sh` writes, installs it
to a disk with `bootc install to-disk --composefs-backend --bootloader
systemd`, and boots that disk on QEMU's q35 machine under OVMF. It passes only
when the deployed system reaches a console login on a composefs root, with
the image's `PRETTY_NAME` and Alpine's `linux-lts` kernel.

## How the pieces fit

| Piece | Where it comes from |
|---|---|
| C library | musl, from `alpine:edge` |
| Init | systemd, from Nura's systemd packages (Alpine itself ships OpenRC only) |
| bootc | built from a pinned release on Alpine in the first stage, without SELinux |
| composefs | bootc's own composefs-native backend (composefs-rs), so no libcomposefs |
| Initramfs | dracut with bootc's `51bootc` module, as on Fedora and Debian |
| Bootloader | Alpine's `systemd-boot` package |
| Kernel | Alpine's `linux-lts` |

Left out on purpose: Homebrew (Linuxbrew needs glibc), and the Fedora-only
pieces of Monk's package list. See the base comparison in
`pinniped-os/base-candidates.md` for the wider picture.

## Run it locally

```sh
podman build -f spikes/alpine/Containerfile -t localhost/monk:spike-alpine .
```
