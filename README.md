<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/logo/lockup.svg">
  <img alt="Pinniped OS" src="https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/logo/lockup-on-light.svg" width="360">
</picture>

# Pinniped OS factory

The factory builds every Pinniped OS image: a family of cloud native
[bootc](https://bootc-dev.github.io/) images on Fedora, one per desktop or
shell, published as OCI images you can install or `bootc switch` to.

| Image | What it is | Tag |
| --- | --- | --- |
| ![Monk][badge-monk] | Terminal only, no desktop | `ghcr.io/pinniped-os/monk:45` |
| ![Harbor][badge-harbor] | GNOME desktop | `ghcr.io/pinniped-os/harbor:45` |
| ![Ribbon][badge-ribbon] | GNOME Mobile, GNOME Shell for phones and tablets | `ghcr.io/pinniped-os/ribbon:45` |
| ![Ringed][badge-ringed] | KDE Plasma desktop | `ghcr.io/pinniped-os/ringed:45` |
| ![Hooded][badge-hooded] | Phosh mobile shell for phones and tablets | `ghcr.io/pinniped-os/hooded:45` |
| ![Harp][badge-harp] | Plasma Mobile for phones and tablets | `ghcr.io/pinniped-os/harp:45` |
| ![Elephant][badge-elephant] | Plasma Bigscreen for TVs | `ghcr.io/pinniped-os/elephant:45` |
| ![Leopard][badge-leopard] | Steam game mode on gamescope, for handhelds and TVs | `ghcr.io/pinniped-os/leopard:45` |
| ![Caspian][badge-caspian] | LuneOS card shell, the open webOS interface, for phones and tablets (experimental) | `ghcr.io/pinniped-os/caspian:45` |

All are multi-arch, one tag covering x86_64 and aarch64 generic UEFI
machines. On aarch64, Leopard runs the x86 Steam client under FEX. See
[docs/variants.md](docs/variants.md) for what each one carries.
Hooded uses greetd with the Phosh-styled phrog login screen, supporting
multiple users with Phosh as the only desktop session. Harbor, Ribbon and
Leopard use GDM. Caspian has no login screen: its shell starts at boot, and
it has no web apps yet.

[badge-monk]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/monk.svg
[badge-harbor]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/harbor.svg
[badge-ribbon]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/ribbon.svg
[badge-ringed]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/ringed.svg
[badge-hooded]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/hooded.svg
[badge-harp]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/harp.svg
[badge-elephant]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/elephant.svg
[badge-leopard]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/leopard.svg
[badge-caspian]: https://raw.githubusercontent.com/Pinniped-OS/branding/v0.1.0/badges/caspian.svg

The lockup and badges come from the
[Pinniped OS branding](https://github.com/Pinniped-OS/branding) repo, release
v0.1.0. Its [guidelines](https://github.com/Pinniped-OS/branding/blob/v0.1.0/GUIDELINES.md)
say how to use them.

## Tags

`<image>:<release>[-<platform>]`, plus a base alias. The full rules are in
[docs/tags.md](docs/tags.md).

- `<release>` is the base's own word for its release: `45` for Fedora today.
  A Debian image would be `monk:forky`, never `monk:14`.
- `<image>:<base>[-<platform>]` follows the base's current release:
  `harbor:fedora` is `harbor:45` today and moves to `harbor:46` when the
  factory does. Pin the release tag to stay put.
- No suffix means the generic UEFI image, multi-arch. Tags never name an
  architecture.
- A suffix marks an overlay for one platform or device. The droidc overlay
  tunes Monk, Harbor, Hooded, Ribbon, Harp, Ringed, Elephant and Caspian for droidc and Selkie on Android:
  `monk:45-droidc`, `harbor:45-droidc`, `hooded:45-droidc`,
  `ribbon:45-droidc`, `harp:45-droidc`, `ringed:45-droidc`, `elephant:45-droidc` and
  `caspian:45-droidc` (aliases `monk:fedora-droidc` and so on). See [docs/droidc.md](docs/droidc.md).
- `hooded:45-sdm845` boots Hooded natively on SDM845 phones (OnePlus 6, 6T,
  Poco F1). It has booted on a OnePlus 6; the 6T and Poco F1 are untested.
  See [docs/sdm845.md](docs/sdm845.md), and
  [docs/boot-artifacts.md](docs/boot-artifacts.md) for where each boot chain
  gets its device tree.
- `monk:45-rpi` and `harbor:45-rpi` are aarch64 Raspberry Pi 4 and 5
  overlays. They are built but not published until both boards have been
  boot-tested.
- `harbor:45-surface` and `ringed:45-surface` are x86_64 Microsoft Surface
  overlays with the linux-surface kernel, iptsd and libwacom from the Fedora
  Mobility SIG's Copr. They need Secure Boot off and are built but not
  published until one has booted on a Surface. See
  [docs/surface.md](docs/surface.md), and
  [docs/hardware.md](docs/hardware.md) for which Surfaces need them, and
  which other boards and devices are expected to boot.
- There is no overlay for A7 to A11 iPhones, iPads or Apple TVs; that work is
  still research (#93). [docs/apple-firmware.md](docs/apple-firmware.md)
  says which Apple firmware those boots use and why none of it ships.
- Every publish also gets a dated tag, such as `harbor:45-20261128`. Dated
  tags last 90 days, and the newest 7 of each tag are always kept
  ([docs/tags.md](docs/tags.md#how-long-tags-last)).

### Preparing a Raspberry Pi ESP

The Pi firmware must be on the disk's EFI system partition **before the first
boot**; the boot-time sync service cannot bootstrap an empty ESP. After
installing the image to a disk, mount its ESP on the build host and populate
it from the same image (replace the image and mount path as appropriate):

```bash
sudo podman run --rm -v /path/to/mounted-esp:/target:rw \
  localhost/monk:45-rpi /usr/libexec/pinniped-os/rpi-esp-sync \
  /usr/lib/pinniped-rpi/firmware /target
```

Unmount the ESP cleanly before booting. The service synchronizes the Fedora
firmware, DTBs, overlays, U-Boot and Fedora's `config.txt` from the booted
deployment to `/boot/efi` on each boot. Changed files are replaced individually
using temporary files, in a fixed order: device trees and overlays, then the
`start*.elf` and `fixup*.dat` firmware, then `rpi-u-boot.bin` last. The
preceding versions are retained under `.pinniped-rpi-previous` on the ESP.
A stamp file, `.pinniped-rpi-sync-stamp`, is written after the last file. If it
is missing or does not match the image, for example after a power cut during
the copy, the next boot repeats the sync; if it matches, the run does nothing.
The sync is skipped, with a log line, when the ESP is read-only or too full.
This is still not an atomic update of the entire firmware set. Each backup is the last version of that file that was replaced,
so the directory can contain files from different releases and does not record
newly added files. It is not a complete rollback snapshot. Keep a separate
backup of the entire ESP, including local `config.txt` changes, which the sync
replaces. To recover from a firmware regression, power off and restore that
backup using another machine. The service runs only after Linux boots: selecting
an older bootc deployment cannot by itself recover firmware that prevents boot.

The QEMU `raspi4b` boot test and real-hardware tests on both Pi 4 and Pi 5 are
deferred. In particular, neither this preparation procedure nor the Pi 5
boot chain has yet been validated on hardware.

## Switching an existing bootc or Atomic Fedora system

```bash
sudo bootc switch ghcr.io/pinniped-os/harbor:45
```

Then reboot. Updates download in the background and apply on your next
reboot; Pinniped OS never reboots for you. After a `bootc rollback`,
automatic updates pause until a newer image is published, so the image you
went back from isn't downloaded again: see [docs/updates.md](docs/updates.md).

## Tools on every image

Every image, desktop or not, has git, gh, ripgrep, fd, jq, make, gcc,
pkgconf, nodejs and npm, python3, openssh-clients, tmux, vim, htop, fastfetch,
distrobox and Flatpak.

### Flathub

Every image, except on 32-bit ARM, which Flathub has no apps for, ships
[Flathub](https://flathub.org) in
`/usr/share/flatpak/remotes.d`, and `pinniped-flathub-setup.service` adds it
as a system remote on first boot, so `flatpak install` and the app stores
work out of the box. `-droidc` images have no systemd, so they add it as a
user remote on the first login instead.

Every glibc locale is installed too, so `LANG` can be any language.

### Homebrew

Every image comes with [Homebrew](https://brew.sh) set up, for command line
tools that aren't in the image. `/usr` is read-only on bootc, so Homebrew
lives at `/home/linuxbrew/.linuxbrew`. The image carries a copy of Homebrew
under `/usr/share/homebrew`, and `pinniped-brew-setup.service` copies it
into place on first boot, owned by the first user (uid 1000). Interactive
shells get `brew` on `PATH` from `/etc/profile.d/pinniped-brew.sh`. After
that, `brew update` keeps Homebrew itself current.

That copy is one Homebrew release, pinned in
`build_files/shared/30-homebrew.sh` and bumped by Renovate. It is built to be
the same files on every build, so an update doesn't download it again until
the pin moves.

## Bring-up toolbox

`ghcr.io/pinniped-os/bringup:45` is a toolbox image for porting devices:
arm64 toolchains, `dtbs_check`, Android boot tools, fastboot, QEMU arm64 and
pmbootstrap, for x86_64 and aarch64 hosts. It is built and signed here but isn't an OS image. See
[toolbox/bringup/README.md](toolbox/bringup/README.md).

## How it is built

- `images.toml` lists every image, its base and its architectures. CI reads it
  through `.github/scripts/matrix.py`, so adding an image or an arch is a change
  to that one file.
- The Fedora `Containerfile` builds a reusable `fedora-shared` stage from
  the shared files and setup scripts. `build_files/build.sh` then applies
  the selected variant, its platform overlay, and the final image metadata
  and checks. See [measuring Fedora build cache reuse](docs/fedora-build-cache.md).
- Files go where Linux standards put them (XDG, LSB, the systemd file
  hierarchy): image-owned defaults live under `/usr`, and `/etc` is left for
  the admin.
- `.github/workflows/build.yml` builds each arch on a native runner
  (`ubuntu-24.04` and `ubuntu-24.04-arm`), pushes by digest, then joins the
  two into one multi-arch tag. Pull requests build without publishing.
- Before pushing, each image is rechunked with
  [chunkah](https://github.com/coreos/chunkah) into up to 100 layers grouped
  by RPM, with big files in layers of their own
  (`.github/scripts/rechunk.sh`). An update then downloads the layers whose
  contents changed instead of one big layer: about 130 MB instead of 560 MB
  between two ordinary days. The first update after this lands is the
  whole image, about 1.6 GB, because the new layers share nothing with the
  old ones. Signatures, SBOMs,
  provenance, the VM boot gate and the droidc gate all use the rechunked
  digest. The bootable Debian images aren't rechunked yet.
- Pull requests land through a merge queue that batches them by priority,
  risk and complexity. Turn on auto-merge and the **Merge order** status
  says when it's a pull request's turn. See
  [docs/merge-queue.md](docs/merge-queue.md).

## Build locally

```bash
just build harbor        # podman build into localhost/harbor:45
just lint harbor         # bootc container lint
```

## Signing

Images are signed with a cosign key pair. Until `keys/cosign.pub` is
committed, they publish unsigned. Once it is:

- CI signs every published tag with the private key in the `SIGNING_SECRET`
  repository secret (password in `COSIGN_PASSWORD`), then checks the
  signature. It refuses to publish unsigned.
- Every image ships the public key as `/etc/pki/containers/pinniped-os.pub`,
  with a `/etc/containers/policy.json` rule that only accepts signed
  `ghcr.io/pinniped-os` images, and
  `/etc/containers/registries.d/pinniped-os.yaml` to fetch their signatures
  (see `build_files/signing.sh`). The policy's default is `reject`, but
  every transport still accepts anything outside that rule, so podman,
  toolbox and bootc work with other registries and local images as before.
  The policy keeps Fedora's own rules too, so `registry.redhat.io` and
  `registry.access.redhat.com` images need Red Hat's signature, as on
  stock Fedora.

On a Pinniped OS system, every pull from `ghcr.io/pinniped-os` checks the
signature, whether bootc, podman or skopeo does it. To have bootc also
refuse to switch when the policy isn't enforcing (a default of
`insecureAcceptAnything`, for example after editing
`/etc/containers/policy.json`), add `--enforce-container-sigpolicy`:

```bash
sudo bootc switch --enforce-container-sigpolicy ghcr.io/pinniped-os/harbor:45
```

bootc reads the policy of the system it runs on, not the image it switches
to:

- Images built before this policy (factory#199) have a default of
  `insecureAcceptAnything`, and the flag fails with "containers-policy.json
  specifies a default of `insecureAcceptAnything`; refusing usage". Their
  `ghcr.io/pinniped-os` rule still checks signatures, so run `sudo bootc
  upgrade` (or `bootc switch` without the flag) once, reboot, and the flag
  works from then on.
- Coming from another bootc system, such as Fedora's own images, the
  machine has neither the key nor the rule yet, so the first switch can't
  check the signature. Check it by hand first with `cosign verify` (below),
  then switch without the flag.

To check an image by hand:

```bash
cosign verify --key keys/cosign.pub ghcr.io/pinniped-os/harbor:45
```

Signing is keyed rather than keyless because podman and bootc can't yet
check keyless signatures from GitHub Actions on the device.

### SBOM and build provenance

Each published image also carries, on every architecture's digest:

- an SBOM: a CycloneDX JSON list of its packages (RPMs, plus Go, Python and
  npm components Syft finds), attached as a cosign attestation signed with
  the same key as the image. It lists packages, not every file.
- a build provenance attestation from GitHub Actions, naming the workflow
  run and commit that built it. The multi-arch tag's index has one too.
  GitHub keeps these; they aren't stored in the registry, where they would
  stop `cosign verify --key` from finding the image's signature.

Both are recorded against digests, so a retag of the same digest keeps them. The SBOM
belongs to one architecture, so look up that architecture's digest first,
then check the signature and print the SBOM:

```bash
digest="$(skopeo inspect --raw docker://ghcr.io/pinniped-os/harbor:45 \
  | jq -r '.manifests[] | select(.platform.architecture == "amd64") | .digest')"
cosign verify-attestation --key keys/cosign.pub --type cyclonedx \
  "ghcr.io/pinniped-os/harbor@${digest}" | jq -r .payload | base64 -d | jq .predicate
```

To check where an image was built, for the tag's index or one
architecture's digest:

```bash
gh attestation verify oci://ghcr.io/pinniped-os/harbor:45 --owner pinniped-os
gh attestation verify "oci://ghcr.io/pinniped-os/harbor@${digest}" --owner pinniped-os
```

## License

[MIT](LICENSE)
