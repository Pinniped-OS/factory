# Hardware

Which tag to use on a given device, where it isn't simply the generic
`<image>:45`.

- [Microsoft Surface](#microsoft-surface)
- [Who updates the firmware](#who-updates-the-firmware)
- [Arm boards and other devices](#arm-boards-and-other-devices) (research
  findings, nothing boot-tested)
- [Hardware boot tests](hardware-testing.md): the device catalogue,
  results ledger, nonce line and flash guard (factory#255)

## Microsoft Surface

From linux-surface's
[feature matrix](https://github.com/linux-surface/linux-surface/wiki/Supported-Devices-and-Features#feature-matrix),
read on 2026-11-29 (factory#86). "Generic" means the normal x86_64 tags
(`harbor:45`, `ringed:45`); `-surface` means `harbor:45-surface` or
`ringed:45-surface` ([surface.md](surface.md)), which are not published yet.

| Model | Tag | Why |
| --- | --- | --- |
| Surface Go 1 to 4 | generic | Touch, pen and keyboard work on Fedora's kernel. The Go 4 pen does basic writing only; the Go 3 battery needs 5.17 or newer, which Fedora 45 has. |
| Surface Laptop Go 1 to 3, Laptop SE | generic | |
| Surface Pro 3 | generic | |
| Surface Laptop 3 and 4, AMD | generic | The keyboard works on 5.13 and newer. Touch and pen don't work on either kernel. The Laptop 3 AMD only wakes from suspend on an external keyboard. |
| Surface Pro 4 to Pro 9 (Intel), Pro 10 | `-surface` | Touch and pen go through IPTS or ITHC, which aren't upstream, plus iptsd. Pro 8 to 10 also need it for the keyboard. |
| Surface Book 1 to 3 | `-surface` | Touch and pen (IPTS). |
| Surface Laptop Studio 1 and 2 | `-surface` | Touch and pen. |
| Surface Laptop 1, 2, 3 (Intel), 4 (Intel), 5 | `-surface` | Touch. The Laptop 5 also needs it for the keyboard. |
| Surface Laptop 6 | `-surface`, unconfirmed | linux-surface has a device page but no matrix column yet. |
| Surface Studio 1, 2, 2+ | unknown | No data yet. |
| Surface Pro 11 and Pro 12-inch, Intel business models | unknown | Touch works with linux-surface; keyboard, pen and suspend are unknown. |
| Surface Pro 10 5G | unknown | Keyboard, battery and Wi-Fi are listed as not working. |
| Pro X, Pro 9 5G, Pro 11 and Pro 12-inch Snapdragon, Laptop 7 | not `-surface` | Arm. linux-surface doesn't support them and the Copr is x86_64 only. They go on the generic aarch64 tags (factory#94), except the Pro X (factory#114). |
| Surface Duo | not `-surface` | factory#99. |
| Surface RT and RT 2 | not `-surface` | 32-bit Arm (factory#110). |

Cameras: the Pro 4 to 6, Book 1 and 2 and Go 1 and 2 need libcamera, which
the `-surface` images include, and the Pro 4 to 6 need kernel 6.14 or newer.
The Pro 7 and newer have no working camera on Linux.

## Who updates the firmware

A bootc update replaces the OS, not the firmware under it. Each layer of the
boot chain has its own owner.

| Layer | Where it lives | Who updates it | When |
| --- | --- | --- | --- |
| Shim and GRUB | `EFI/` on the ESP | bootupd | When bootupd runs. bootc does not run it after install. |
| Pi firmware, device trees and overlays, U-Boot, `config.txt` | The ESP root | Our sync unit, `pinniped-rpi-esp-sync` | At each boot, once Linux is up |
| Pi EEPROM | The board's own flash | You, with Raspberry Pi's own tools | Whenever you choose |
| U-Boot at a disk offset or on SPI (PinePhone, SDM845 phones) | Outside the ESP | You | Once, by hand |

The sync unit only needs to run when the image changes. It stamps the ESP
when a sync finishes. If power is cut part way, the stamp is missing and the
next boot finishes the copy. It skips the run, and logs why, if the ESP is
read-only or too full. This only helps if the Pi still boots. Keep a full
copy of the card (see the README).

bootupd only manages `EFI/`, so it ignores the Pi's files at the ESP root.
Upstream work to change that
([coreos/bootupd#1073](https://github.com/coreos/bootupd/pull/1073)) is not
merged. If it lands, it may replace the sync unit.

Nothing here has been tested on a real Pi. See
[factory#14](https://github.com/Pinniped-OS/factory/issues/14).

## Arm boards and other devices

Everything in this section comes from reading sources (kernel trees, firmware
READMEs, distro packages and forum posts). Nobody on the project owns these
boards and none has been booted with a Pinniped image, so no row means "works".
Each issue linked below has the full findings.

| Status | Meaning |
| --- | --- |
| Expected | The sources say the generic image should boot. Not tested. |
| Untested | Plausible, or only forum reports exist. Needs a board. |
| Not supported yet | The generic image can't boot it as is, or a part is missing. |

"Generic" means the normal tags (`monk:45`, `harbor:45`, `elephant:45` and so
on). Arm boards that describe themselves with a device tree (DTB) have one
open question that applies to every such row: on the ostree backend, ostree
copies the kernel's `dtb/` directory into `/boot` and writes an `fdtdir` line,
but Fedora's GRUB ignores that line, and bootc's composefs backend writes none.
So the board likely runs on the DTB its firmware carries
([boot-artifacts.md](boot-artifacts.md)). That is inferred from source, not observed; on a first boot,
`cat /proc/device-tree/model` shows which one was used
([factory#87](https://github.com/Pinniped-OS/factory/issues/87)).

### UEFI aarch64 boards

Generic aarch64 tags, no hardware tag. The firmware is flashed separately.

| Board | Status | Why | Issue |
| --- | --- | --- | --- |
| Rock 5B, Rock 5A, Rock 5 ITX, Orange Pi 5, Orange Pi 5 Plus, Khadas Edge2 (RK3588) | Expected | `edk2-rk3588` lists them as "Platinum" (generic mainline kernel, device-tree mode), and Fedora 45's kernel ships their DTBs. Flash the firmware to SPI first; it warns that U-Boot must not also be present. | [#87](https://github.com/Pinniped-OS/factory/issues/87) |
| NanoPC T6, NanoPi R6C and R6S, CM3588-NAS, Indiedroid Nova (RK3588) | Untested | Also "Platinum" in the firmware README; their DTBs in Fedora's kernel weren't checked. | [#87](https://github.com/Pinniped-OS/factory/issues/87) |
| BuzzTV P6 (RK3588) | Untested | Platinum in the firmware README, but Fedora 45's kernel has no DTB for it. | [#87](https://github.com/Pinniped-OS/factory/issues/87) |
| Rock 5B+ (RK3588) | Not supported yet | Only "Bronze": the firmware falls back to the vendor device tree, so a generic kernel isn't expected to work. | [#87](https://github.com/Pinniped-OS/factory/issues/87) |
| Raspberry Pi 4 with the community EDK2 firmware (pftf/RPi4) | Expected | Boots in ACPI mode, so no DTB is needed. RAM is limited to 3 GB by default. This is an alternative to the `-rpi` overlay; which one wins is open in factory#88. | [#87](https://github.com/Pinniped-OS/factory/issues/87) |
| Raspberry Pi 5 | Not supported yet | No UEFI firmware exists for it. The `-rpi` overlay covers Pi 4 and 5 and isn't published yet. | [#87](https://github.com/Pinniped-OS/factory/issues/87) |
| Arm SystemReady servers (Ampere and similar) | Expected | UEFI plus ACPI, which avoids the DTB question. Fedora has no list of tested machines. | [#87](https://github.com/Pinniped-OS/factory/issues/87) |
| Radxa Dragon Q6A (QCS6490) | Untested | Ships EDK2-style UEFI on SPI flash, and Fedora 45's kernel has its DTB and firmware names. Forum reports for Fedora 44 say it needs the `clk_ignore_unused` kernel argument, and that on-board audio and Wi-Fi/Bluetooth don't work (Wi-Fi needs an out-of-tree AIC8800 driver). The generic image doesn't install `qcom-firmware`. No `-sc7280` tag is indicated. | [#109](https://github.com/Pinniped-OS/factory/issues/109) |

Other QCS6490 boards: not checked whether any ships UEFI.
[#109](https://github.com/Pinniped-OS/factory/issues/109).

### Chromebooks

| Hardware | Status | Why | Issue |
| --- | --- | --- | --- |
| SC7180 ("trogdor") Chromebooks, such as the Acer Chromebook Spin 513 and Lenovo IdeaPad Duet 5 | Not supported yet | Fedora 45's kernel has what they need, but they have no UEFI. ChromeOS's depthcharge loader only runs a signed kernel partition, and nothing replaces it. It needs a `-sc7180` overlay that rebuilds that partition on every upgrade, which doesn't exist, and Google's modem firmware can't be shipped. | [#108](https://github.com/Pinniped-OS/factory/issues/108) |
| MediaTek Chromebooks (Kukui, Asurada and others) | Not supported yet | Same depthcharge mechanism; not looked at until one SC7180 board boots. | [#108](https://github.com/Pinniped-OS/factory/issues/108) |
| Acer Aspire 1, ECS LIVA QC710 (SC7180, not Chromebooks) | Untested | Both ship UEFI, so the findings place them on the generic aarch64 path. | [#108](https://github.com/Pinniped-OS/factory/issues/108) |

### NVIDIA Jetson

Generic aarch64 tags through NVIDIA's UEFI (flashed to QSPI; Jetson Linux 39.2's
ISO also applies a capsule update). No `-jetson` tag. NVIDIA says neither
family is officially supported for standard distributions, and its userspace
(CUDA, TensorRT, camera, hardware video) is not shipped because of its licence.
No source shows NVIDIA's out-of-tree GPU modules building against Fedora's
kernel. Mainline has no display or GPU node for either.

| Board | Status | Why | Issue |
| --- | --- | --- | --- |
| Orin: AGX Orin, IGX Orin, Orin NX, Orin Nano | Untested | At best a headless boot (serial, NVMe, USB, SD; 10 GbE on the AGX Orin dev kit). Which DTB the kernel gets is unknown. | [#128](https://github.com/Pinniped-OS/factory/issues/128) |
| AGX Thor | Not supported yet | Mainline has no USB or SD node for it, and NVIDIA and OE4T say other kernels are unsupported on Thor. A serial console and NVMe is the only route to a log. | [#128](https://github.com/Pinniped-OS/factory/issues/128) |

### RISC-V

bootc's `install to-disk` doesn't support riscv64 today (factory#120), so no
row below is bootable yet.

| Board | Status | Why | Issue |
| --- | --- | --- | --- |
| Sipeed Lichee Pi 4A (T-Head TH1520) | Not supported yet | Neither upstream nor RevyOS U-Boot builds it with EFI. Mainline Linux 7.3 has no USB or PCIe node for it; Fedora's Omni kernel lists it as booting, without HDMI. Proposed to ride the Omni kernel work in factory#121. | [#122](https://github.com/Pinniped-OS/factory/issues/122) |
| BeagleV-Ahead, Milk-V Meles (TH1520) | Not supported yet | Same SoC; follows the Lichee Pi 4A. No board config was found in upstream U-Boot. | [#122](https://github.com/Pinniped-OS/factory/issues/122) |
| Milk-V Pioneer (Sophgo SG2042) | Not supported yet | Fedora's hardware page lists it for Omni, and Sophgo publishes EDK2 firmware. The Pioneer's network and USB under mainline are unverified. Proposed to ride factory#121. | [#122](https://github.com/Pinniped-OS/factory/issues/122) |
| Sophgo SG2044 boards | Not supported yet | One reference board has a mainline device tree, without USB. Fedora's Omni kernel doesn't list it; ask Fedora first. | [#122](https://github.com/Pinniped-OS/factory/issues/122) |
| Allwinner D1 (Nezha, Lichee RV, MangoPi MQ-Pro) | Not supported yet | The finding recommends dropping it. | [#122](https://github.com/Pinniped-OS/factory/issues/122) |

Fedora's riscv64 baseline is RV64GC, which every core above implements, so
userspace should run. That stops if the baseline moves to RVA23.

### Android TV boxes (Elephant)

Use `elephant:45`. The problem is the bootloader, not Fedora's kernel, and
it differs per box, so there are no hardware tags yet: each box needs its own
boot-media recipe. Hardware video decode isn't expected to work: Fedora's
FFmpeg can't use the stateless decoders (Allwinner, Rockchip), so plan on
software decode. The finding says to treat 2 GB boxes as unsupported and aim
for 4 GB or more; the arm64 image is about 2.5 GiB compressed. Cheap boxes are
often clones with different parts than advertised, so check
`/proc/device-tree/model` and `free -m` on first boot.

| Box (SoC) | Status | Why | Issue |
| --- | --- | --- | --- |
| Tanix TX6 (Allwinner H6) | Untested | Best first target. Allwinner loaders sit clear of a GPT, and Fedora builds a U-Boot image for it. A mainline U-Boot on SD is the expected route; whether the box tries SD before eMMC isn't verified. | [#129](https://github.com/Pinniped-OS/factory/issues/129) |
| Beelink GT-King (Amlogic S922X) | Untested | Mainline device tree and U-Boot support exist. Amlogic boots eMMC first, and the signed loader at sector 1 collides with a GPT, so it needs a per-box recipe or a chainload from the vendor U-Boot. | [#129](https://github.com/Pinniped-OS/factory/issues/129) |
| H96 Max V58 (Rockchip RK3588) | Untested | Stretch target. Device tree upstream; no mainline U-Boot config for it was found. | [#129](https://github.com/Pinniped-OS/factory/issues/129) |
| Other Amlogic S905X, S912, S905X2, S905X3 and Rockchip RK3318, RK3399 boxes | Untested | Device trees exist upstream; no per-box check. Same bootloader problem as above. | [#129](https://github.com/Pinniped-OS/factory/issues/129) |
| Amlogic S905X4 | Not supported yet | No device tree upstream. | [#129](https://github.com/Pinniped-OS/factory/issues/129) |
| Allwinner H616, H313, H618 | Not supported yet | Box device trees exist but none enables HDMI, so no picture. | [#129](https://github.com/Pinniped-OS/factory/issues/129) |
| Rockchip RK3566, RK3568 | Not supported yet | No retail TV-box device tree upstream. | [#129](https://github.com/Pinniped-OS/factory/issues/129) |

### 32-bit Arm (armv7)

These use the Debian forky base (`monk:forky`), not the Fedora tags, and
Debian's stock `armmp` kernel. The tag names below are proposals; none is
built.

| Device | Status | Why | Issue |
| --- | --- | --- | --- |
| Raspberry Pi 2 and 3 (32-bit) | Untested | First target (proposed `monk:forky-rpi`). Stock kernel has the SoC support, but the overlay must copy the board's DTB to the ESP and the boot ROM may need a hybrid MBR. 1 GB RAM. | [#150](https://github.com/Pinniped-OS/factory/issues/150) |
| BeagleBone Black, Allwinner A20 boards, i.MX6 boards | Untested | Stock kernel and Debian's U-Boot cover them, but each needs a recipe for placing U-Boot beside a bootc GPT disk. | [#150](https://github.com/Pinniped-OS/factory/issues/150) |
| Nexus 7 (2012) and other Tegra 3 tablets | Not supported yet | Debian turns Tegra 2/3 off, so it needs a rebuilt kernel (proposed `monk:forky-tegra3`). Installing U-Boot replaces the vendor bootloader and is irreversible without backups. | [#150](https://github.com/Pinniped-OS/factory/issues/150) |
| Surface RT (Tegra 3), Surface 2 (Tegra 4) | Not supported yet | Debian's config has no Tegra 3 or 4 support. They have a stock UEFI, but the Surface RT also needs an out-of-tree device tree and its EFI path is slow. See [Microsoft Surface](#microsoft-surface). | [#150](https://github.com/Pinniped-OS/factory/issues/150) |
| Nexus 7 (2013), HP TouchPad | Not supported yet | No kernel support in Debian's config, and they boot Android boot images only. | [#150](https://github.com/Pinniped-OS/factory/issues/150) |
