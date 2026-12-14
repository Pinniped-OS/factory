# Apple firmware on A7 to A11 devices

This page covers which Apple files a Linux boot on A7 to A11 iPhones, iPads
and Apple TVs uses, what Pinniped may ship, and how a user could fetch those
files on their own machine. It answers #275 for the -idevice research in #93.
32-bit Apple SoCs, iPods and T2 Macs are out of scope.

Everything here was read from source code, docs and licences. Nothing was
boot-tested, and no Apple file was downloaded to write it. This is research
notes, not legal advice.

## Decision

**No Apple-derived file goes into Pinniped's package repo, any image, any OCI
layer, any CI artifact or cache, or this repository.** That covers firmware
blobs, iBoot stages, Apple device trees, kernelcaches, IM4M signature
manifests and trust caches. Pinniped-OS/packages will not carry an equivalent
of Nura's `firmware-apple-idevice`.

The decision costs little: no Apple runtime firmware is needed to boot to a
login over USB networking on any of these SoCs (see below).

## What a boot uses

A boot uses two kinds of Apple file, for different reasons.

### Boot chain files

Every boot runs Apple's iBoot before m1n1. Where iBoot comes from depends on
the boot method
([SETUP.md](https://github.com/HoolockLinux/docs/blob/master/tutorials/SETUP.md)):

| Method | Apple files the host needs | Source |
| --- | --- | --- |
| A: pongoOS, through palera1n | None downloaded | The device's own iOS install. Hoolock says this method only works when the device can still boot its normal OS. |
| B: iBoot, through remote_boot | iBSS, iBEC (A7 to A9X only) and DeviceTree, per model | `remoteboot.sh prep` downloads them from Apple's CDN, decrypts them with the device's AES engine through gaster, patches them with hBootPatcher and wraps them with a stored IM4M ([remoteboot.sh](https://github.com/HoolockLinux/remote_boot/blob/main/remoteboot.sh), [SETUP_iBoot.md](https://github.com/HoolockLinux/docs/blob/master/tutorials/SETUP_iBoot.md)). |

Method B pins old builds: iOS 16.4, 15.1 or 12.4 depending on the device's
latest major version, and tvOS 16.4 (build 20L497) for the Apple TVs. Apple
can remove these from its CDN at any time.

### Runtime firmware (`/lib/firmware`)

Only one driver in Hoolock's kernel loads Apple firmware: the A11 PMP (Power
Management Processor) driver, `drivers/soc/apple/pmp_t8015_v1.c`, added in
[d93163698234](https://github.com/HoolockLinux/linux/commit/d93163698234).
Its commit message calls it barebones: it only boots the PMP firmware, which
saves about half a watt on iPhone X.

- Only `t8015.dtsi` (A11) has a PMP node, with
  `firmware-name = "apple/pmp-t8015.bin"`. This holds on the `hoolock`
  branch, the `hoolock-7.2` tag and the `pmp` and `bits/080-pmp` branches.
  No other node in the t8015 device trees references it.
- If the file is missing, `request_firmware` fails and only the PMP device
  fails to probe (read from the probe code, not tested).
- Hoolock's example config builds the driver in
  (`CONFIG_APPLE_PMP_T8015_V1=y` in
  [config_16k](https://github.com/HoolockLinux/docs/blob/master/config_16k)),
  so it can only find the file if the file is in the initramfs.
- Mainline has no PMP driver
  ([drivers/soc/apple](https://github.com/torvalds/linux/tree/master/drivers/soc/apple)),
  so a Fedora or mainline kernel never loads these files.

Nura's `firmware-apple-idevice` installs six blobs from
[Fruit-Firmware](https://github.com/Fruit-Firmware/Fruit-Firmware/tree/1241d49aab85ca2320bf58655b9426a021214ed0/firmware/apple)
(`pmp-atv6`, `pmp-s8000`, `pmp-s8001`, `pmp-t8010`, `pmp-t8011`,
`pmp-t8015`) with `license="proprietary"` and `!spdx`
([APKBUILD](https://gitlab.nura.eco/nura/pmaports/-/blob/main/device/testing/firmware-apple-idevice/APKBUILD)).
That repo has no licence file or README. Five of the six have no consumer in
any Hoolock branch read; they may be staged for later (inferred).

The blobs come from iOS and tvOS kernelcaches.
[hKernelFWExtractor](https://github.com/HoolockLinux/hKernelFWExtractor)
finds the PMP image and checks it for an `RTKSTACK` marker.
`remoteboot.sh firmware` downloads six kernelcaches for that step.

### Per SoC

| SoC | Runtime firmware Hoolock's kernel uses | Needed for a USB-net login? |
| --- | --- | --- |
| A7 (S5L8960X) | none | no |
| A8, A8X (T7000, T7001), incl. Apple TV HD | none | no |
| A9, A9X (S8000/S8003, S8001) | none (blobs exist, no driver or DT node) | no |
| A10, A10X (T8010, T8011), incl. Apple TV 4K | none (blobs exist, no driver or DT node) | no |
| A11 (T8015) | `apple/pmp-t8015.bin`, optional | no; it only saves power (inferred) |

USB device mode has no firmware dependency on any of them
([feature tables](https://github.com/HoolockLinux/docs/tree/master/features)).

## Host tools and their licences

| Tool | Licence | What Pinniped may do |
| --- | --- | --- |
| [palera1n](https://github.com/palera1n/palera1n) | MIT at top level | Call only, never package. Its `src/Makefile` embeds the closed-source checkra1n binary (no licence found) and downloads a KPF, ramdisk, binpack and `Pongo.bin` from a third-party CDN. |
| [pongoOS](https://github.com/checkra1n/pongoOS) | MIT, Apache-2.0 for the Synopsys USB driver, and a separate licence for Apple-provided components (`apple-include`, `src/lib/libDER`) ([LICENSE.md](https://github.com/checkra1n/pongoOS/blob/master/LICENSE.md)) | Call only. The Apple components are a reason not to package it. |
| [remote_boot](https://github.com/HoolockLinux/remote_boot) | BSD-3-Clause | Do not vendor the repo: it contains Apple-signed `im4m/*.im4m` manifests. The user clones it at a pinned commit. |
| [gaster (Hoolock fork)](https://github.com/HoolockLinux/gaster) | Apache-2.0 | Packageable. Simplest to use as vendored by remote_boot. |
| [m1n1 (Hoolock fork, `idevice`)](https://github.com/HoolockLinux/m1n1) | MIT, with bundled BSD, GPL-2, zlib and CC0 parts ([README](https://github.com/HoolockLinux/m1n1/blob/idevice/README.md)) | Packageable (Pinniped-OS/packages#65). Keep the third-party licence files. |
| [hBootPatcher](https://github.com/HoolockLinux/hBootPatcher) | MIT | Call through remote_boot. |
| [hKernelFWExtractor](https://github.com/HoolockLinux/hKernelFWExtractor) | GPL-3.0-only | Separate process only. Never vendor into this MIT repo. |
| [ipsw](https://github.com/blacktop/ipsw) | MIT | Call on the host. |
| [libirecovery](https://github.com/libimobiledevice/libirecovery) | LGPL-2.1 | Call on the host. |

## Policies

### Hoolock

Hoolock's [copyright policy](https://github.com/HoolockLinux/docs/blob/master/policies/Copyright.md)
is a draft. For now it adopts
[Asahi's copyright and reverse-engineering policy](https://github.com/AsahiLinux/AsahiLinux.github.io/blob/54f1f01bb31343c6c7c9ed65eaeed76e4032bdc2/content/copyright.md),
treats m1n1 and the kernel as strict repos, and adds a narrow exception for
patchfinders.

For Pinniped: anything sent upstream to Hoolock's m1n1 or kernel follows
Asahi's rules (DCO sign-off, no APSL code, no decompiler output). Pinniped
writes no patchfinders or reverse-engineering code; it only calls Hoolock's
tools.

### Fedora

Read from the
[fedora-legal-docs source](https://gitlab.com/fedora/legal/fedora-legal-docs),
because docs.fedoraproject.org served a bot check.

- Firmware needs an _allowed-firmware_ licence. It may forbid modification
  and tie use to hardware, but it must allow redistribution
  ([license-approval.adoc](https://gitlab.com/fedora/legal/fedora-legal-docs/-/blob/main/modules/ROOT/pages/license-approval.adoc)).
- Firmware must also be standalone, non-executable, and needed by open
  source code or to boot where no other supported mechanism exists (same
  file).
- [misc.adoc](https://gitlab.com/fedora/legal/fedora-legal-docs/-/blob/main/modules/ROOT/pages/misc.adoc)
  forbids pointing users to third-party sites that host firmware without the
  copyright holder's permission. The rule is written for emulators; Pinniped
  follows it anyway and never points users to Fruit-Firmware.

The PMP blobs fail these rules: they have no licence, and Apple's iOS
licence says you "may not distribute or make the Apple Software available
over a network" (section 2(a)) and bars decompiling and decrypting
(section 2(d)) ([iOS 18 SLA](https://www.apple.com/legal/sla/docs/iOS18_iPadOS18.pdf);
older versions assumed similar).

## Host-side fetch (design only)

**Not implemented.** This section is a design. No script exists yet. The
local-only recipe for the loader tools is #279; it is built by the
maintainer on their own machine, never published, and CI never builds or
runs it. A fetch script would live with that recipe, not in any package or
image.

The model is Asahi's: firmware is collected on the user's machine and packed
as a `firmware.cpio` with a `.vendorfw.manifest` of SHA-256 lines, and the
initramfs copies it into a tmpfs so the root stays immutable
([open-os-interop.md](https://github.com/AsahiLinux/docs/blob/main/docs/platform/open-os-interop.md)).

**Default: fetch nothing.** The first hardware boot (#280) and every non-A11
device need no runtime firmware, and Method A needs no Apple download. The
fetch would be opt-in, for A11 power saving or for Method B.

Proposed steps:

1. **Refuse to run in CI.** Exit if `CI`, `GITHUB_ACTIONS` or `container` is
   set, or if the working or output directory is inside a git work tree.
2. **Get the tools on the host.** Clone remote_boot at a pinned commit and
   check the hash, under `${XDG_CACHE_HOME:-~/.cache}/pinniped/idevice/`,
   never inside a checkout. remote_boot writes `cache/` and `firmware/` next
   to its own script, so a clone inside a repo would leak Apple files into it.
3. **Fetch from Apple.** remote_boot drives `ipsw download` with `--pattern`
   or `--kernel`, which downloads only the matching files. The bytes come
   from Apple's CDN, but the URL lookup goes through third parties: ipsw.me,
   or AppleDB for tvOS
   ([ipsw download docs](https://blacktop.github.io/ipsw/docs/guides/download/)).
   Pin the exact Apple URLs in the recipe and reject any host not on an
   Apple allowlist, over HTTPS only.
4. **Verify.** ipsw.me's whole-IPSW SHA-1 cannot be checked on a partial
   download. Trust TLS to the allowlisted host, hKernelFWExtractor's
   `RTKSTACK` check, the driver's size check against SRAM, and a pinned
   SHA-256 for each output file. The first hashes would be recorded on the
   maintainer's machine during #280, with Kepler's OK; only the hashes go in
   the recipe. BuildManifest digests could add a check (not verified).
5. **Package locally.** Write `firmware.cpio` in Asahi's format into the same
   cache directory, mode 0700. Delete downloaded kernelcaches right after
   extraction.
6. **Deliver at boot, never into an image.** #277's host-side blob builder
   takes the cpio as an optional input and appends it after the initramfs in
   the m1n1 blob. The kernel accepts concatenated cpio archives
   ([buffer-format.rst](https://github.com/torvalds/linux/blob/master/Documentation/driver-api/early-userspace/buffer-format.rst)).
   After switch-root the files go to a tmpfs named with `firmware_class.path=`
   ([fw_search_path.rst](https://github.com/torvalds/linux/blob/master/Documentation/driver-api/firmware/fw_search_path.rst)).
   The bootc image and deployment never contain them.

Guards to add with the code, later (not in this repo yet):

- `.gitignore` and `.containerignore` entries for `*.im4p`, `*.img4`,
  `*.im4m`, `pmp-*.bin`, `kernelcache*`, `firmware.cpio` and `vendorfw/`.
- A CI check on the repo tree and built OCI layers that fails on those names
  and on IM4P/IMG4 tags or the `RTKSTACK` marker, with a path allow-list for
  false positives.
- A test that fails if any workflow references the fetch script, and no
  `actions/cache` path covering the fetch cache.

## Open questions

- **IM4M files from Hoolock (for Kepler).** Method B needs remote_boot's
  `im4m/*.im4m` files, Apple-signed manifests that come from Hoolock's
  GitHub repo, not from Apple. remote_boot's README says they are not
  copyrightable; that is unverified. Is a user-side clone of that repo
  acceptable under the "fetch from Apple at use time" rule, or should
  Pinniped document Method A only? Method A needs no IM4M and no Apple
  download, but needs iOS on the device and runs closed-source checkra1n
  inside palera1n.
- Whether the old IPSWs Method B pins are still on Apple's CDN.
- Whether Nura's kernel config enables the PMP driver, or whether Nura
  carries device tree nodes for the other five blobs.
- checkra1n's licence, and what palera1n's ramdisk and binpack contain
  (inferred to include Apple binaries).
- BuildManifest digests as a verification source: theapplewiki returned 403.
