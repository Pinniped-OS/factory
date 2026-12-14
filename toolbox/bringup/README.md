# Bring-up toolbox

`ghcr.io/pinniped-os/bringup:45` is a Fedora 45 toolbox image for porting
phones and boards to Pinniped OS. Run it on your desktop with distrobox or
toolbox; it is not an OS image and isn't in `images.toml` or the catalog.
The tag is multi-arch, x86_64 and aarch64, so it also runs on an Asahi Mac, an
Ampere desktop or a Snapdragon X laptop.

The kernel target is arm64 on both. On x86_64 the toolbox cross compiles
(`gcc-aarch64-linux-gnu`) and runs arm64 tools under qemu-user; on aarch64 it
builds natively and runs x86_64 tools under qemu-user (`qemu-x86_64-static`).
QEMU boots arm64 guests under TCG on x86_64, and under KVM on aarch64 when the
container can open `/dev/kvm` (distrobox and toolbox share the host's `/dev`).

It has the arm64 toolchains (cross GCC on x86_64, native GCC on aarch64, LLVM
on both, plus Rust and bindgen),
everything a kernel build needs, `dtc` and the dt-schema tools for
`dtbs_check`, `b4` and `git send-email`, Android boot tools (`mkbootimg`,
`unpack_bootimg`, `avbtool`, `adb`, `fastboot`, sparse and super image
tools), the 32-bit ARM GCC that lk2nd needs, `pmbootstrap`, QEMU arm64 with
UEFI firmware, the bootc and podman tool chain, cosign, and Homebrew.
`/usr/libexec/pinniped-os/bringup-check` lists every tool and fails if one
is missing; the image build and CI both run it.

Claude Code is not in the image. Install it in your home, inside the box:

```bash
npm install -g --prefix ~/.local @anthropic-ai/claude-code
```

## Use it

```bash
distrobox create --name bringup --image ghcr.io/pinniped-os/bringup:45
distrobox enter bringup
pinniped-bringup doctor
```

With toolbox instead: `toolbox create --image ghcr.io/pinniped-os/bringup:45 bringup`
and `toolbox enter bringup`.

Check the signature first if you like:

```bash
cosign verify --key https://raw.githubusercontent.com/pinniped-os/factory/main/keys/cosign.pub \
  ghcr.io/pinniped-os/bringup:45
```

## fastboot and adb over USB

distrobox and toolbox share the host's `/dev`, so `fastboot` in the box sees
the phone, but only if the host lets your user open it. Once, on the host:

```bash
distrobox enter bringup -- pinniped-bringup host-setup   # prints the steps
sudo cp ~/.local/share/pinniped-bringup/51-pinniped-bringup.rules /etc/udev/rules.d/
sudo udevadm control --reload
sudo udevadm trigger --subsystem-match=usb
```

The rules cover Motorola (22b8), Google and generic fastboot (18d1), OnePlus
(2a70) and Pine64 (1f3a). Run one adb server only: `adb kill-server` on the
host if it has one.

## Helpers

- `pinniped-bringup kmake ARGS`: `make ARCH=arm64 LLVM=1` through ccache.
  `PINNIPED_TOOLCHAIN=gcc` uses `aarch64-linux-gnu-gcc` instead.
- `pinniped-bringup doctor`: tools, USB visibility, and whether a phone is
  in fastboot.
- `pinniped-bringup version`: which build of the toolbox this is.

Nothing here flashes, unlocks or writes to a phone.

## Homebrew

On the first login the profile script copies the Homebrew seed to
`/home/linuxbrew/.linuxbrew` for your user, like the OS images do. If the
host already has `/home/linuxbrew` (Bluefin does), the box uses the host's
and never writes to it.

## How it is tested

`.github/workflows/bringup.yml` runs on every pull request and in the merge
queue, as part of **CI passed**, on a native x86_64 runner and a native aarch64
runner (`ubuntu-24.04-arm`), with the same two scripts on both:

- `tests/smoke.sh`: every tool, no Claude Code in the image, a user's first
  login (Homebrew, ccache, host setup), and the documented Claude Code
  install for a throwaway user.
- `tests/kernel.sh`: a real arm64 kernel build of the stable tag in
  `tests/kernel.ref` with LLVM and with GCC, `dtbs_check` on the SM8450 HDK
  plus a tree it must reject, QEMU boots to a test init directly and through
  UEFI, Android boot image v2 and v4 round trips with AVB footers, sparse and
  super images, and an lk2nd build.

The QEMU boots use KVM when an aarch64 runner has `/dev/kvm`, and say which
they used in the log.

On `main` each architecture is pushed by digest after its tests pass, then
joined into one multi-arch `:45` and `:45-YYYYMMDD`, signed with the factory
key.

Build and test it locally from the repo root:

```bash
just bringup
just bringup-test
```
