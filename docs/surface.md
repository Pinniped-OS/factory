# The Surface overlay

`harbor:45-surface` (GNOME) and `ringed:45-surface` (KDE Plasma) are Harbor
and Ringed for Microsoft Surface tablets and laptops, with the
[linux-surface](https://github.com/linux-surface/linux-surface) kernel and
userspace from the Fedora Mobility SIG's
[Surface Copr](https://copr.fedorainfracloud.org/coprs/g/mobility/surface/)
(factory#86). They are x86_64 only, like the Copr.

Both are built, linted and checked on every pull request, but not published
until one has booted on a Surface. Until then, build one locally with
`just build harbor 45 surface`.

Not every Surface needs this overlay. Many run fine on the generic
`harbor:45` and `ringed:45`; [hardware.md](hardware.md#microsoft-surface)
lists which models need `-surface`.

## What the overlay adds

`build_files/platforms/surface/` and `system_files/platforms/surface/`:

| File | What it does |
| --- | --- |
| `system_files/.../dnf5/repos.d/mobility-surface.repo` | The Copr, GPG-checked against a vendored key, limited by `includepkgs` to the kernel packages, `iptsd`, `libwacom`, `libwacom-data` and `libwacom-utils`, with a priority that wins over Fedora's builds of those names. Installed systems keep it, so `dnf` sees the same packages. |
| `system_files/.../pinniped-os/rpm-gpg/RPM-GPG-KEY-copr-mobility-surface` | The Copr's signing key, pinned by fingerprint in `lib/surface.sh`: `45B9 AD5D 4867 592C 8305 2413 FB97 7AED E96D 56F5`, expiring 2031-08-15. |
| `10-kernel.sh` | Checks the vendored key, swaps Fedora's kernel for the Copr's linux-surface kernel and rebuilds the initramfs with the ostree module, as the SDM845 overlay does. |
| `20-userspace.sh` | Installs `iptsd`, which turns IPTS and ITHC touch and pen data into input events, and swaps Fedora's `libwacom` for the Copr's build with linux-surface's tablet data. Adds `libcamera` and its PipeWire plugin from Fedora for the cameras that work. |
| `90-checks.sh` | Fails the build unless there is exactly one kernel, it is a `.surface` build from the Copr signed by the pinned key, it has its initramfs with `ostree-prepare-root` and the EROFS, overlay and loop modules composefs needs, the Surface Aggregator, IPTS, ITHC, Intel THC and IPU3 drivers are there, `iptsd`'s udev rule and unit are in place and not masked, `libwacom` is the linux-surface build, the camera packages are installed and `dnf check` is clean. |

`iptsd` has nothing to enable: its udev rule starts `iptsd@<hidraw>.service`
for each touch controller `iptsd-check-device` accepts.

The Copr's kernel and libwacom are usually older than Fedora's (on
2026-12-06: kernel 7.2.13 against Fedora's 7.3.7, libwacom 2.19.0 against
2.20.1), so the overlay downgrades both on purpose. The repository's priority
and `dnf install --from-repo` choose the Copr's builds, and the checks fail
the build if Fedora's kernel gets in anyway. If the Copr stops building for a
new Fedora release, the `-surface` builds fail rather than ship Fedora's
kernel under a `-surface` tag.

## Secure Boot

Fedora's shim and GRUB only boot kernels signed by Fedora. The Copr's kernel
isn't: it carries the "Red Hat Test Certificate" signature every unofficial
Fedora kernel build gets, which no firmware or shim trusts. **Turn Secure
Boot off** in the Surface UEFI settings (hold Volume Up while pressing
Power, then the Security page) before installing a `-surface` image.

Don't enroll that test certificate as a Machine Owner Key: its private key
is not secret, so trusting it lets anyone's kernel boot and is worse than
Secure Boot off.

linux-surface's own `surface-secureboot` package enrolls a MOK for the
kernels linux-surface signs itself (`kernel-surface` from
`pkg.surfacelinux.com`). That key doesn't sign the Copr's kernel, so it
doesn't help here.

## What it doesn't have

- `surface-control` (performance mode, dGPU power on the Book) and
  `surface-dtx-daemon` (the Surface Book's clipboard detach handshake) aren't
  in the Copr. Only linux-surface's own repository has them. The kernel's
  `surface_dtx` driver is there, so the Book's base still detaches with the
  button; the daemon only adds the user-space confirmation.
- No Arm Surface: the Copr builds for x86_64 only, and linux-surface
  doesn't support them (hardware.md).

## Not done yet

- A boot test on a real Surface, then `publish = true` in `images.toml`.
- A Secure Boot path that keeps Secure Boot on.
- Which other images get the overlay. Hooded, Harp and Ribbon are touch
  shells that would suit a Surface; adding one is an `images.toml` entry.
