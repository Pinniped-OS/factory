# Fedora 45 kernel audit for Apple A7 to A11 (-idevice)

Answers [factory#274](https://github.com/Pinniped-OS/factory/issues/274), part of
factory#93. It checks what Fedora 45's stock aarch64 kernel builds against what the
Apple A7 to A11 SoCs (iPhone 5s to iPhone X, the matching iPads, Apple TV HD and
Apple TV 4K 1st gen) need. **Nothing here was boot-tested.** No kernel was built
or pulled; every value comes from config files and Kconfig text read online.

## Short version

- **Fedora 45's kernel is 4K pages** (`CONFIG_ARM64_4K_PAGES=y`, `ARM64_16K_PAGES`
  not set). Nura's page-size table and Hoolock's setup guide say A9, A9X, A10,
  A10X and A11 need a 16K kernel and A7 and A8 need a 4K one. So **Fedora's stock
  kernel cannot boot A9 to A11**, and a 4K kernel is the right size for A7 and A8
  only. The reason the A9 and later cores refuse 4K is not verified.
- `ARCH_APPLE=y` and `APPLE_AIC=y` are on. Most Apple drivers are built as modules.
- Fedora's source tree has a 16K flavour (`kernel-16k`, config
  `kernel-aarch64-16k-fedora.config`), but it is off by default in `kernel.spec` and
  Koji has no `kernel-16k` RPM. Fedora Asahi Remix ships its own.
- **USB gadget (the way to get a login over USB networking) does not work on any of
  these SoCs with Fedora's kernel, or with any mainline kernel.** The USB device
  controller, its PHY and the DT nodes are only in Hoolock's tree.

## Method

- Fedora config: `kernel-aarch64-fedora.config` from
  [src.fedoraproject.org/rpms/kernel](https://src.fedoraproject.org/rpms/kernel),
  branches `f45` (kernel 7.3.8, sha256 `403b42f9...b330`) and `rawhide` (7.4.0,
  sha256 `1dd04948...bb8b`). The `f45` 16K file is `kernel-aarch64-16k-fedora.config`
  on the same branch. These files hold only options Fedora sets, so a missing line
  is not proof an option is off. The audit in factory#249 (PR #267) used the
  resolved config of the `monk:45` image instead; this one could not pull images.
- What the SoCs need: compatible strings in mainline's
  `arch/arm64/boot/dts/apple/*.dtsi` for A7 to A11 and T2 (master, 7.4-rc6), mapped
  to Kconfig symbols, then checked against Hoolock's example config
  ([config_16k](https://github.com/HoolockLinux/docs/blob/master/config_16k), kernel 7.2.0)
  and the [feature tables](https://github.com/HoolockLinux/docs/blob/master/FEATURES.md).
  "Upstream" and "Hoolock only" come from whether the symbol is defined in
  `torvalds/linux` master or only in `HoolockLinux/linux` tag `hoolock-7.2`.

## Page size

| Option | F45 | Rawhide | F45 16K file | Needed by |
| --- | --- | --- | --- | --- |
| `ARM64_4K_PAGES` | y | y | n | A7, A8, A8X (4K only, per Nura) |
| `ARM64_16K_PAGES` | n | n | y | A9, A9X, A10, A10X, A11 (16K only, per Nura) |
| `ARM64_64K_PAGES` | n | n | n | none |

Sources: [Nura wiki, Generic iDevice](https://wiki.nura.eco/wiki/Apple_Generic_iDevice_(apple-idevice))
(each SoC is Y for exactly one page size), Hoolock
[SETUP.md](https://github.com/HoolockLinux/docs/blob/master/tutorials/SETUP.md)
("search for `CONFIG_ARM64_4K_PAGES` and enable that instead" for A7 and A8).

## Options the SoCs use

F45 and rawhide agree on every row. "Upstream" means the symbol is in mainline
Kconfig. "Hoolock" means only in `HoolockLinux/linux` `hoolock-7.2`.

| Option | F45 | Where | Needed by |
| --- | --- | --- | --- |
| `ARCH_APPLE` | y | upstream | all |
| `APPLE_AIC` | y | upstream | all (interrupts) |
| `SERIAL_SAMSUNG`, `_CONSOLE` | y | upstream | all (UART console, `apple,s5l-uart`) |
| `PINCTRL_APPLE_GPIO` | m | upstream | all (`apple,pinctrl`) |
| `APPLE_PMGR_PWRSTATE` | y | upstream | all (power domains) |
| `APPLE_PMGR_MISC` | m | upstream | all (`apple,pmgr`) |
| `APPLE_WATCHDOG` | m | upstream | all (`apple,wdt`); `WATCHDOG_HANDLE_BOOT_ENABLED=y` |
| `I2C_APPLE` | m | upstream | all (6.18) |
| `ARM_APPLE_SOC_CPUFREQ` | m | upstream | all |
| `DRM_SIMPLEDRM` | y | upstream | all (loader-made framebuffer; `FB_SIMPLE` is n, not needed) |
| `BACKLIGHT_APPLE_DWI` | **n** | upstream | iPhones and iPads (brightness) |
| `KEYBOARD_GPIO` | m | upstream | buttons |
| `SPMI_APPLE` | m | upstream | A11 (6.18) |
| `NVME_APPLE` | m | upstream | A11 internal storage (6.18); needs `BLK_DEV_NVME` m, `APPLE_MAILBOX`, `APPLE_RTKIT`, `APPLE_SART` m |
| `APPLE_M1_CPU_PMU` | y | upstream | PMU is "linux-apple" per Hoolock; mainline has the driver |
| `USB_GADGET` m, `USB_CONFIGFS` m, NCM, ECM, EEM, ACM, serial, mass storage | y/m | upstream | gadget functions are present |
| `USB_CONFIGFS_RNDIS`, `USB_FUNCTIONFS`, `USB_G_MULTI` | n | upstream | only if the initramfs wants them; Hoolock's config sets FunctionFS and G_MULTI |
| `USB_DWC2` | m | upstream, **no Apple glue** | USB device mode: needs Hoolock's `apple,dwc2` support |
| `PHY_APPLE_AUSB` | absent | **Hoolock** | USB device mode, all A7 to A11 |
| `APPLE_PMP_T8015_V1` | absent | **Hoolock** | A11 power manager |
| `RTC_DRV_APPLE_PMIC`, `BACKLIGHT_APPLE_PMIC` | absent | **Hoolock** | RTC, PMIC backlight (A-series phones) |
| `ARM64_ERRATUM_APPLE_FUSION` | absent | **Hoolock** | A10, A10X ("Fusion" cores) (inferred from the name and Hoolock's `cpufeature-a10` branch) |
| `BATTERY_BQ27XXX_HDQ` | n | upstream | battery info (Hoolock: "linux-apple") |

Two lines in Hoolock's example config need care. `INPUT_MACSMC` is defined only in
the Hoolock tree. `APPLE_USBCOMPLEX` is selected by `PHY_APPLE_AUSB` but I did not
find its definition in the Kconfig files I read (not a full search). Treat the
example config as a starting point, not a spec.

## What Hoolock has that mainline lacks

From the [Hoolock feature tables](https://github.com/HoolockLinux/docs/tree/master/features):
USB2 device mode, RTC, CPU PMU, battery info and A11 power-down (and A11 buttons)
are "linux-apple" (Hoolock tree only). Display
pipe and GPU are TBA, so the screen is only the bootloader's framebuffer. A7 and A8
internal storage is WIP. Mainline's A7 to A11 device trees have no USB node at
all; Hoolock's `t8015.dtsi` has `apple,t8015-dwc2` and `apple,t8015-ausb-phy`.

## Needed to reach a login over USB networking

| Need | In Fedora 45? | Device |
| --- | --- | --- |
| 16K pages | no (4K) | A9 to A11 |
| 4K pages | yes | A7, A8 |
| Console, interrupts, power domains, framebuffer | yes | all |
| Pinctrl, watchdog, I2C as modules | yes, as modules; whether they are in the initramfs is not verified | all |
| USB device mode (AUSB PHY, Apple dwc2) | **no, Hoolock only** | all |
| Gadget functions (ECM, NCM, ACM) | yes | all |

So even on A7 and A8, where the page size matches, Fedora's kernel can reach the
serial console at best. A usable USB network needs Hoolock's patches.

## 16K variant in Fedora, and bootc

- `kernel.spec` on `f45` defines `with_arm64_16k` and sets it to 0 unless built with
  `--with arm64_16k`. The config file `kernel-aarch64-16k-fedora.config` exists and
  sets `ARM64_16K_PAGES=y`. A Koji RPM search for `kernel-16k*` returned no results
  (inference: Fedora does not ship it).
- Fedora Asahi Remix ships `kernel-16k` as its default, per the
  [Fedora discussion](https://discussion.fedoraproject.org/t/switch-to-the-kernel-16k-variant/87711).
- Installing two kernels in one bootc image: bootc's
  [image docs](https://github.com/bootc-dev/bootc/blob/main/docs/src/bootc-compatible-images.7.md)
  describe one kernel at `/usr/lib/modules/$kver/vmlinuz`. I found no text on
  several kernels per image and did not test it; assume one kernel per image, so
  the 4K (A7, A8) and 16K (A9 to A11) sets are two images or two tags. This also
  matches the boot path, which is tethered and does not use `/boot` (factory#93).

## Gaps by device

- A7 (iPhone 5s, iPad Air, iPad mini 2 and 3) and A8, A8X: need 4K, which Fedora has.
  Missing: `BACKLIGHT_APPLE_DWI`, USB device mode.
- A9, A9X (iPhone 6s, SE, iPad 5, iPad Pro 9.7 and 12.9): need 16K and USB device mode.
- A10, A10X (iPhone 7, iPad 6 and 7, Apple TV 4K 1st gen): 16K, USB device mode,
  `ARM64_ERRATUM_APPLE_FUSION` (inferred).
- A11 (iPhone 8, 8 Plus, X): 16K, USB device mode, `APPLE_PMP_T8015_V1`; NVMe is
  upstream and built as a module.

The fragment is [`kernel-config/apple-a7-a11.config`](kernel-config/apple-a7-a11.config).
