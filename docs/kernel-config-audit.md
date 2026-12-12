# Fedora 45 aarch64 kernel config audit

What Fedora 45's stock aarch64 kernel builds, checked against the devices on the
2026-12 inventory that the factory (factory#248) wants to boot next: the PinePhone
(Allwinner A64), the Tegra210 boards (Jetson Nano, Pixel C, Shield TV 2017) and
the SM8350 and SM8450/SM8475 phones (OnePlus 9, razr+ 2023). It answers factory#249
and feeds the kernel builds in packages#20 and packages#25.

**Short version.** Fedora 45 already builds almost everything these devices'
device trees use. Nothing in it blocks the PinePhone from reaching a login prompt;
the only PinePhone option missing is the volume keys. Tegra210 is complete except
the Pixel C's headset codec. SM8350 and SM8450 each lack three clock or pin drivers
that a phone needs to come up at all.

## Method

- **What F45 ships.** The `monk:45` aarch64 image (`ghcr.io/pinniped-os/monk:45`,
  digest `sha256:f0b08093c75ec0e259ac6def9a4d6004508a4f6714ccff1175d7deb9ad71c3b2`)
  carries kernel `7.3.6-300.fc45.aarch64`. Its resolved config
  (`/usr/lib/modules/7.3.6-300.fc45.aarch64/config`, sha256 `676069fe...a71e`), its
  initramfs and its `dtb/` directory were copied out with `podman create` and
  `podman cp`; the image was never run. **"F45" in the tables is that resolved config.**
- **Fedora's source files.** `kernel-aarch64-fedora.config` from
  [src.fedoraproject.org/rpms/kernel](https://src.fedoraproject.org/rpms/kernel),
  pinned by commit so the audit can be repeated:

  | Branch | Commit | Kernel | sha256 of the config |
  | --- | --- | --- | --- |
  | `f45` | `9918bf87bae6a056b4bcabd8b57fb68bb520306e` | 7.3.8 | `403b42f9...b330` |
  | `rawhide` | `7734a3136127383c30035d93acbbba393079c2e1` | 7.4.0 | `1dd04948...bb8b` |

  Fetch with `https://src.fedoraproject.org/rpms/kernel/raw/<commit>/f/kernel-aarch64-fedora.config`.
  These files list only the options Fedora sets itself, so a missing line is not
  proof an option is off, and a line can name an option nothing enables (see
  `SND_SOC_NAU8825`). That is why the tables use the image's resolved config for F45.
  The **rawhide column is the dist-git value** (`not set` means the file doesn't
  mention it). For every option in the tables the f45 dist-git file (7.3.8) agrees with
  the image's 7.3.6 config, except `SND_SOC_NAU8825`.
- **Which options.** Not from memory: each row comes from a compatible string in a
  device tree that the F45 kernel builds. The kernel's `scripts/dtc/dt_to_config`
  was run on the shipped DTBs against the shipped config to list the drivers each
  board's enabled nodes bind to, then every symbol was checked against the v7.3
  `Kconfig` files. Rows added by hand (Pixel C EC, MAX77620, modem drivers) were
  checked the same way. Node names in "Needed by" were checked against the DTBs.
- **Fragments.** Each fragment was merged onto the F45 config with the v7.3 tree's
  `merge_config.sh` and `make ARCH=arm64 olddefconfig`, and every option in it came
  out as `m`, except the one noted below that cannot be set that way.
- The audit is repeatable: [`spikes/kconfig-audit/`](../spikes/kconfig-audit/).

## What F45 lacks

| Option | Family | Needed by | Effect |
| --- | --- | --- | --- |
| `KEYBOARD_SUN4I_LRADC` | PinePhone | volume keys | no volume buttons |
| `SND_SOC_NAU8825` | Tegra210 | Pixel C | no headset codec; cannot be turned on by a fragment |
| `PINCTRL_SM8350` | SM8350 | OnePlus 9, every SM8350 board | no TLMM, so no GPIO or pin mux: the phone does not come up |
| `INTERCONNECT_QCOM_SM8350` | SM8350 | OnePlus 9, every SM8350 board | no bus bandwidth votes: UFS, USB and display fail or crawl |
| `SM_GPUCC_8350` | SM8350 | OnePlus 9 | no Adreno 660 clocks |
| `TOUCHSCREEN_S6SY761` | SM8350, SM8450 | OnePlus 9 touch, Xperia 1 IV/5 IV | no touch |
| `SND_SOC_CS35L41_I2C`, `_SPI` | SM8350, SM8450 | Xperia 1 III/5 III, 1 IV/5 IV | no speaker amplifier |
| `SM_GPUCC_8450` | SM8450 | razr+ 2023 (SM8475 shares the driver), Xperia, Galaxy S22 | no Adreno 730 clocks |
| `SM_VIDEOCC_8450`, `SM_CAMCC_8450` | SM8450 | razr+ 2023, SM8450 phones | no video decode or camera clocks |

`PINCTRL_SM8475` does not exist in v7.3: SM8475 phones use the SM8450 pin driver, so
there is nothing to enable for it. The `MSM_GCC_8994` and `MSM_MMCC_8994` clock
drivers are also off in F45 and rawhide; the same two drivers cover MSM8992
(`qcom,gcc-msm8992`, `qcom,mmcc-msm8992`), so they also block the Nexus 5X
(`msm8992-lg-bullhead`), which has a mainline device tree.

## PinePhone (Allwinner A64)

Device trees: `sun50i-a64-pinephone-1.0`, `-1.1` and `-1.2`, identical in 7.3 and in
7.4-rc6 (`-1.2` also covers 1.2a and 1.2b). All three DTBs ship in F45's
`kernel-core` under `/usr/lib/modules/7.3.6-300.fc45.aarch64/dtb/allwinner/`.

The ticket's list is confirmed for F45 and rawhide: `DRM_SUN4I`, `DRM_SUN6I_DSI`,
`DRM_PANEL_SITRONIX_ST7703` (the XBD599 panel is handled by that driver),
`DRM_LIMA`, `TOUCHSCREEN_GOODIX`, `RTW88_8723CS`, the AXP20x PMIC, regulator,
power-supply and ADC drivers, `MMC_SUNXI`, `SND_SUN8I_CODEC` and the sensors are all `=m`.

**Boot path.** The microSD root needs the clock and pin drivers (built in), the RSB
bus, the AXP803 and its regulators (the microSD's supply `vmmc-supply` is the
AXP803's DCDC1) and `MMC_SUNXI`. All of the last four are `=m` in F45, as in
rawhide. They are in the shipped initramfs (`sunxi-rsb`, `axp20x-rsb`,
`axp20x-regulator`, `sunxi-mmc`, `mmc_block`, `sun6i-dma`, `nvmem_sunxi_sid`), which is
a generic one, so a boot from the microSD should not stick in deferred probe, but only
the first boot (factory#251) can show it. The serial console driver
(`SERIAL_8250_DW`) is built in.

Not enabled by the device tree and not audited as missing: the PinePhone's USB is
`peripheral` only in mainline (no USB-C host or PD node for the ANX7688), the modem
has no node (it is reached over USB; the drivers are in the table), and there are no
camera nodes.

| Option | F45 | Rawhide | Needed by |
| --- | --- | --- | --- |
| **Boot path** | | | |
| `ARCH_SUNXI` | `=y` | `=y` | A64 SoC |
| `SUN50I_A64_CCU` | `=y` | `=y` | A64 clocks (`clock@1c20000`) |
| `SUN8I_R_CCU` | `=y` | `=y` | A64 R-domain clocks (`clock@1f01400`) |
| `PINCTRL_SUN50I_A64` | `=y` | `=y` | `pio` pin controller |
| `PINCTRL_SUN50I_A64_R` | `=y` | `=y` | `r_pio` pin controller (PL6 revision pin, Wi-Fi reset) |
| `SERIAL_8250_DW` | `=y` | `=y` | `uart0` console on the headphone-jack UART (#251 serial log) |
| `SERIAL_8250_CONSOLE` | `=y` | `=y` | `stdout-path = serial0:115200n8` |
| `SUNXI_RSB` | `=m` | `=m` | `r_rsb` bus to the AXP803 PMIC **Needed before root; `sunxi-rsb` is in the initramfs.** |
| `MFD_AXP20X` | `=y` | `=y` | AXP803 PMIC core |
| `MFD_AXP20X_RSB` | `=m` | `=m` | AXP803 PMIC on the RSB bus **Needed before root; `axp20x-rsb` is in the initramfs.** |
| `REGULATOR_AXP20X` | `=m` | `=m` | AXP803 rails; `mmc0` `vmmc-supply` is `reg_dcdc1` **Needed before root; `axp20x-regulator` is in the initramfs.** |
| `MMC_SUNXI` | `=m` | `=m` | `mmc0` microSD and `mmc2` eMMC **Needed before root; `sunxi-mmc` is in the initramfs.** |
| `MMC_BLOCK` | `=m` | `=m` | microSD and eMMC as block devices **Needed before root; `mmc_block` is in the initramfs.** |
| `DMA_SUN6I` | `=m` | `=m` | `dma-controller@1c02000` **Needed before root; `sun6i-dma` is in the initramfs.** |
| `SUNXI_SRAM` | `=y` | `=y` | `syscon@1c00000` system control |
| `NVMEM_SUNXI_SID` | `=m` | `=m` | `eeprom@1c14000` chip ID **Needed before root; `nvmem_sunxi_sid` is in the initramfs.** |
| `RTC_DRV_SUN6I` | `=y` | `=y` | `rtc@1f00000` |
| **Display** | | | |
| `DRM_SUN4I` | `=m` | `=m` | display engine, TCON (`display-engine`, `lcd-controller@1c0c000`) |
| `DRM_SUN8I_MIXER` | `=m` | `=m` | DE2 mixer (`mixer@100000`) |
| `SUN8I_DE2_CCU` | `=y` | `=y` | DE2 clocks (`clock@0`) |
| `SUN50I_DE2_BUS` | `=y` | `=y` | `bus@1000000` |
| `DRM_SUN6I_DSI` | `=m` | `=m` | `dsi@1ca0000` (the panel is on DSI) |
| `PHY_SUN6I_MIPI_DPHY` | `=m` | `=m` | `d-phy@1ca1000` |
| `DRM_PANEL_SITRONIX_ST7703` | `=m` | `=m` | `panel@0`, `xingbangda,xbd599` (this driver carries the XBD599 mode) |
| `BACKLIGHT_PWM` | `=m` | `=m` | `backlight` |
| `PWM_SUN4I` | `=m` | `=m` | `r_pwm` drives the backlight |
| `DRM_LIMA` | `=m` | `=m` | `gpu@1c40000`, Mali-400 |
| **Input** | | | |
| `TOUCHSCREEN_GOODIX` | `=m` | `=m` | `touchscreen@5d`, `goodix,gt917s` |
| `I2C_MV64XXX` | `=m` | `=m` | `i2c0`/`i2c1`/`i2c2` |
| `KEYBOARD_SUN4I_LRADC` | **not built** | off | `lradc`: the volume-up and volume-down keys |
| `INPUT_AXP20X_PEK` | `=m` | `=m` | AXP803 power key |
| `INPUT_GPIO_VIBRA` | `=m` | `=m` | `vibrator` |
| **Power** | | | |
| `AXP20X_ADC` | `=m` | `=m` | AXP803 ADC (battery and VBUS readings) |
| `AXP20X_POWER` | `=m` | `=m` | `usb-power` (VBUS) |
| `BATTERY_AXP20X` | `=m` | `=m` | `battery-power` |
| `CHARGER_AXP20X` | `=m` | `=m` | AXP803 AC input (`ac-power`) |
| `PINCTRL_AXP209` | `=m` | `=m` | AXP803 GPIO |
| `SUN8I_THERMAL` | `=m` | `=m` | `thermal-sensor@1c25000` |
| `CPUFREQ_DT` | `=m` | `=m` | `opp-table-cpu` from `sun50i-a64-cpu-opp.dtsi` |
| `ARM_SUN8I_A33_MBUS_DEVFREQ` | `=m` | `=m` | `dram-controller@1c62000` MBUS |
| `SUNXI_WATCHDOG` | `=m` | `=m` | `watchdog@1c20ca0` |
| **Wireless** | | | |
| `RTW88` | `=m` | `=m` | RTL8723CS Wi-Fi core (`mmc1`) |
| `RTW88_8723CS` | `=m` | `=m` | RTL8723CS Wi-Fi on SDIO (`rtl8723cs: wifi@1`) |
| `PWRSEQ_SIMPLE` | `=m` | `=m` | `wifi-pwrseq` (revision 1.2 and later) |
| `BT_HCIUART` | `=m` | `=m` | RTL8723CS Bluetooth on `uart1` |
| `BT_HCIUART_3WIRE` | `=y` | `=y` | `realtek,rtl8723cs-bt` (H5 transport) |
| `BT_HCIUART_RTL` | `=y` | `=y` | Realtek firmware download for the same chip |
| **Audio** | | | |
| `SND_SUN8I_CODEC` | `=m` | `=m` | `codec@1c22e00` |
| `SND_SUN50I_CODEC_ANALOG` | `=m` | `=m` | `codec-analog@1f015c0` |
| `SND_SUN4I_I2S` | `=m` | `=m` | `dai@1c22c00` (modem and Bluetooth audio links) |
| `SND_SOC_BT_SCO` | `=m` | `=m` | `bt-sco-codec` |
| `SND_SOC_SIMPLE_AMPLIFIER` | `=m` | `=m` | `speaker_amp` |
| `SND_SIMPLE_CARD` | `=m` | `=m` | `sound` card |
| **Sensors** | | | |
| `STK3310` | `=m` | `=m` | `light-sensor@48`, `sensortek,stk3311` |
| `INV_MPU6050_I2C` | `=m` | `=m` | `accelerometer@68`, `invensense,mpu6050` |
| `IIO_ST_MAGN_3AXIS` | `=m` | `=m` | `lis3mdl` magnetometer (core) |
| `IIO_ST_MAGN_I2C_3AXIS` | `=m` | `=m` | `lis3mdl` magnetometer (I2C) |
| `AF8133J` | `=m` | `=m` | `af8133j` alternative magnetometer (U-Boot enables it on boards that have it) |
| **LEDs** | | | |
| `LEDS_GPIO` | `=m` | `=m` | RGB indicator LEDs |
| `LEDS_GROUP_MULTICOLOR` | `=m` | `=m` | `multi-led` |
| `LEDS_SGM3140` | `=m` | `=m` | `led-controller` (camera flash) |
| **USB** | | | |
| `PHY_SUN4I_USB` | `=m` | `=m` | `phy@1c19400` |
| `USB_MUSB_HDRC` | `=m` | `=m` | `usb@1c19000` (MUSB, `dr_mode = peripheral`) |
| `USB_MUSB_SUNXI` | `=m` | `=m` | `allwinner,sun8i-a33-musb` |
| `USB_MUSB_DUAL_ROLE` | `=y` | `=y` | MUSB mode choice; the DT says peripheral |
| `USB_GADGET` | `=m` | `=m` | USB gadget networking for the first boot (#251) |
| `USB_CONFIGFS` | `=m` | `=m` | USB gadget networking for the first boot (#251) |
| `USB_EHCI_HCD_PLATFORM` | `=m` | `=m` | `ehci0`/`ehci1` (the modem is on `ehci1`) |
| `USB_OHCI_HCD_PLATFORM` | `=m` | `=m` | `ohci0`/`ohci1` |
| **Modem (no DT node)** | | | |
| `USB_SERIAL_OPTION` | `=m` | `=m` | Quectel EG25-G AT ports |
| `USB_NET_QMI_WWAN` | `=m` | `=m` | Quectel EG25-G data |
| `USB_WDM` | `=m` | `=m` | Quectel EG25-G QMI control |

Camera drivers that exist upstream but that the PinePhone's device tree does not
use. The cameras are MIPI CSI-2, and mainline has no A64 CSI-2 bridge binding (the
`sun6i-mipi-csi2` driver only matches the A31), so this is a kernel gap, not a
config one:

| Option | F45 | Rawhide | Needed by |
| --- | --- | --- | --- |
| **Camera** | | | |
| `VIDEO_SUN6I_CSI` | `=m` | `=m` | `csi@1cb0000` exists in `sun50i-a64.dtsi` but the PinePhone does not enable it |
| `VIDEO_OV5640` | `=m` | `=m` | rear camera sensor |
| `VIDEO_GC2145` | `=m` | `=m` | front camera sensor |

## Tegra210 (Jetson Nano, Pixel C, Shield TV 2017)

Device trees: `tegra210-p3450-0000` (Jetson Nano), `tegra210-smaug` (Pixel C) and
`tegra210-p2894-0050-a08` (Shield TV 2017, `darcy`). All three, and the other T210
boards, ship in F45's `dtb/nvidia/`. The Shield TV Pro 2019 and the Switch are
Tegra210B01 and are not covered (no device tree in 7.3).

Everything the three boards bind to is built, including the GM20B GPU through
`NOUVEAU_PLATFORM_DRIVER=y`. The one gap is the Pixel C's `nuvoton,nau8825`
headset codec: `SND_SOC_NAU8825` has no prompt and is only selected by MediaTek,
Intel and AMD machine drivers, so it is off on arm64, and the f45 dist-git file's
`=m` line has no effect. It needs a patch that gives the symbol a prompt (or a
machine driver that selects it), not a fragment. The firmware for the XUSB
controller (`nvidia/tegra210/xusb.bin`) and GM20B is in the image's linux-firmware.

`TEGRA_BPMP` is `=y` in F45 but none of these three device trees has a BPMP node
(it is a Tegra186 and later block), so it is not needed here.

| Option | F45 | Rawhide | Needed by |
| --- | --- | --- | --- |
| **SoC core** | | | |
| `ARCH_TEGRA_210_SOC` | `=y` | `=y` | all T210 boards (`nvidia,tegra210`) |
| `ARCH_TEGRA` | `=y` | `=y` | all T210 boards |
| `TEGRA_MC` | `=y` | `=y` | `memory-controller` (`nvidia,tegra210-mc`) |
| `SOC_TEGRA_PMC` | `=y` | not set | `pmc@7000e400` |
| `TEGRA_CLK_DFLL` | `=y` | not set | `clock@70110000` CPU DFLL |
| `PINCTRL_TEGRA210` | `=y` | not set | `pinmux@700008d4` |
| `GPIO_TEGRA` | `=y` | `=y` | `gpio@6000d000` |
| `TEGRA_TIMER` | `=y` | not set | `timer@60005000` |
| `TEGRA_IOMMU_SMMU` | `=y` | `=y` | `memory-controller@70019000` (the SMMU lives in the memory controller) |
| `TEGRA20_APB_DMA` | `=y` | `=y` | `dma-controller@60020000` |
| `TEGRA210_ADMA` | `=m` | `=m` | `dma-controller@702e2000` |
| `SERIAL_8250_TEGRA` | `=y` | `=y` | `serial@70006000` console (Nano, Shield TV, Pixel C) |
| `SERIAL_TEGRA` | `=y` | `=y` | `serial@70006040` high-speed UART for Pixel C Bluetooth |
| `MMC_SDHCI_TEGRA` | `=m` | `=m` | `mmc@700b0000..600` (microSD and eMMC) |
| `I2C_TEGRA` | `=m` | `=m` | `i2c@7000c000..` buses |
| `SPI_TEGRA210_QUAD` | `=y` | `=y` | `spi@70410000` boot flash (Nano, Pixel C) |
| `PWM_TEGRA` | `=y` | `=y` | `pwm@7000a000` (Nano fan) |
| `RTC_DRV_TEGRA` | `=m` | `=m` | `rtc@7000e000` |
| `TEGRA_SOCTHERM` | `=m` | `=m` | `thermal-sensor@700e2000` |
| `ARM_TEGRA_DEVFREQ` | `=m` | `=m` | `actmon@6000c800` |
| **USB and PCIe** | | | |
| `PHY_TEGRA_XUSB` | `=m` | `=m` | `padctl@7009f000` (Nano, Pixel C) |
| `USB_XHCI_TEGRA` | `=m` | `=m` | `usb@70090000` |
| `USB_TEGRA_XUDC` | `=m` | `=m` | `usb@700d0000` device mode (Nano, Pixel C) |
| `USB_CONN_GPIO` | `=m` | `=m` | Nano micro-USB connector |
| `PCI_TEGRA` | `=y` | `=y` | `pcie@1003000` (Nano) |
| **Power** | | | |
| `MFD_MAX77620` | `=y` | `=y` | `pmic@3c` MAX77620 (all three boards) |
| `REGULATOR_MAX77620` | `=y` | `=y` | MAX77620 rails |
| `PINCTRL_MAX77620` | `=y` | `=y` | MAX77620 pins |
| `GPIO_MAX77620` | `=y` | `=y` | MAX77620 GPIO |
| `COMMON_CLK_MAX77686` | `=y` | `=y` | MAX77620 32 kHz clocks (the MAX77620 uses the max77686 clock driver) |
| `RTC_DRV_MAX77686` | `=m` | `=m` | MAX77620 RTC |
| `REGULATOR_MAX8973` | `=m` | `=m` | `max77621` CPU and GPU regulators (Pixel C) |
| `BATTERY_SBS` | `=m` | `=m` | Pixel C battery through the EC tunnel |
| `BATTERY_BQ27XXX_I2C` | `=m` | `=m` | Pixel C fuel gauge `ti,bq27742` |
| **Graphics** | | | |
| `DRM_TEGRA` | `=m` | `=m` | `dc@54200000`, SOR, DSI, VIC, NVDEC, NVJPG |
| `TEGRA_HOST1X` | `=m` | `=m` | `host1x@50000000` |
| `DRM_NOUVEAU` | `=m` | `=m` | GM20B GPU (Nano, Pixel C) |
| `NOUVEAU_PLATFORM_DRIVER` | `=y` | `=y` | `gpu@57000000`, `nvidia,gm20b` |
| `DRM_PANEL_JDI_LPM102A188A` | `=m` | `=m` | Pixel C panel `jdi,lpm102a188a` on dual DSI |
| `BACKLIGHT_LP855X` | `=m` | `=m` | Pixel C backlight `ti,lp8557` |
| `VIDEO_TEGRA` | `=m` | `=m` | `vi@54080000`, `csi@838` (Nano cameras) |
| `CEC_TEGRA` | `=m` | `=m` | `cec@70015000` (Nano HDMI) |
| **Audio** | | | |
| `SND_HDA_TEGRA` | `=m` | `=m` | `hda@70030000` HDMI audio (Nano) |
| `SND_SOC_TEGRA` | `=m` | `=m` | Tegra audio hub and machine drivers |
| `SND_SOC_TEGRA210_AHUB` | `=m` | `=m` | `ahub@702d0800` |
| `SND_SOC_TEGRA210_ADMAIF` | `=m` | `=m` | `admaif@702d0000` |
| `SND_SOC_TEGRA210_I2S` | `=m` | `=m` | `i2s@702d1000..` |
| `SND_SOC_TEGRA_AUDIO_GRAPH_CARD` | `=m` | `=m` | Tegra audio-graph sound card |
| `SND_SOC_RT5677` | `=m` | `=m` | Pixel C codec `realtek,rt5677` |
| `SND_SOC_MAX98357A` | `=m` | `=m` | Pixel C speaker amplifier |
| `SND_SOC_NAU8825` | **not built** | `=m` | Pixel C headset codec `nuvoton,nau8825` |
| **Pixel C** | | | |
| `I2C_HID_OF` | `=y` | `=y` | touchscreen and keyboard `hid-over-i2c` |
| `MFD_CROS_EC_DEV` | `=m` | `=m` | ChromeOS EC `google,cros-ec-i2c` |
| `CROS_EC_I2C` | `=m` | `=m` | ChromeOS EC on I2C |
| `I2C_CROS_EC_TUNNEL` | `=m` | `=m` | EC I2C tunnel to the battery |
| `EXTCON_USBC_CROS_EC` | `=m` | `=m` | USB-C role from the EC |
| `SENSORS_LM90` | `=m` | `=m` | `ti,tmp451` temperature sensor |
| `BRCMFMAC` | `=m` | `=m` | BCM4354 Wi-Fi (`brcm,bcm4329-fmac`) |
| `BRCMFMAC_SDIO` | `=y` | `=y` | BCM4354 Wi-Fi on SDIO |
| `BT_HCIUART_BCM` | `=y` | `=y` | BCM43540 Bluetooth `brcm,bcm43540-bt` |
| **Jetson Nano** | | | |
| `EEPROM_AT24` | `=m` | `=m` | module EEPROMs `atmel,24c02` |
| `SENSORS_PWM_FAN` | `=m` | `=m` | `pwm-fan` |
| `REGULATOR_PWM` | `=y` | `=y` | `pwm-regulator` CPU rail |

## SM8350 (OnePlus 9)

There is no OnePlus 9 device tree in mainline: the only one is the unmerged v4
"support oneplus-lemonade(p) devices" series of November 2023 (lemonade uses
`samsung,s6sy761` for touch and `ti,bq27541` for the fuel gauge). The rows below
come from the mainline SM8350 boards that F45 ships (`sm8350-hdk`, `-mtp`,
`-sony-xperia-sagami-pdx214/-pdx215`, `-microsoft-surface-duo2`), which share
`sm8350.dtsi` with the OnePlus 9, plus the two lemonade-only parts.

| Option | F45 | Rawhide | Needed by |
| --- | --- | --- | --- |
| **Clocks, pins, buses** | | | |
| `SM_GCC_8350` | `=m` | `=m` | all SM8350 boards (`clock-controller@100000`) |
| `SM_GPUCC_8350` | **not built** | off | Adreno 660 clocks (`clock-controller@3d90000`) |
| `SM_VIDEOCC_8350` | `=m` | `=m` | video clocks |
| `SM_DISPCC_8250` | `=m` | `=m` | `qcom,sm8350-dispcc` (SM8350 shares the SM8250 display clock driver) |
| `PINCTRL_SM8350` | **not built** | off | `pinctrl@f100000` TLMM (every SM8350 board) |
| `INTERCONNECT_QCOM_SM8350` | **not built** | off | ten NoC nodes in `sm8350.dtsi` |
| `PINCTRL_SC7280_LPASS_LPI` | `=m` | `=m` | `qcom,sm8350-lpass-lpi-pinctrl` |
| `QCOM_GENI_SE` | `=y` | `=y` | serial engines for UART, I2C and SPI |
| `QCOM_GPI_DMA` | `=m` | `=m` | `dma-controller@800000` |
| `QCOM_LLCC` | `=m` | `=m` | `system-cache-controller` |
| **Storage and USB** | | | |
| `SCSI_UFS_QCOM` | `=m` | `=m` | `ufshc@1d84000` (OnePlus 9 root is on UFS) |
| `PHY_QCOM_QMP_UFS` | `=m` | `=m` | UFS PHY |
| `PHY_QCOM_QMP_COMBO` | `=m` | `=m` | USB3/DP combo PHY |
| `PHY_QCOM_USB_SNPS_FEMTO_V2` | `=m` | `=m` | USB 2 PHY |
| `USB_DWC3_QCOM` | `=m` | `=m` | `usb@a600000` |
| `TYPEC_MUX_FSA4480` | `=m` | `=m` | `fcs,fsa4480` (OnePlus 9 and HDK) |
| **Display and GPU** | | | |
| `DRM_MSM` | `=m` | `=m` | `display-subsystem@ae00000`, Adreno 660 (`gpu@3d00000`) |
| `ARM_SMMU_QCOM` | `=y` | `=y` | `iommu@15000000` and the GPU SMMU |
| `TOUCHSCREEN_S6SY761` | **not built** | off | OnePlus 9 touch `samsung,s6sy761` (from the unmerged 2023 v4 DTS series; not in mainline) |
| **Power** | | | |
| `QCOM_RPMHPD` | `=y` | `=y` | `power-controller` RPMh domains |
| `REGULATOR_QCOM_RPMH` | `=y` | `=y` | `pm8350`, `pm8350c`, `pmr735a` regulators |
| `SPMI_MSM_PMIC_ARB` | `=y` | `=y` | `spmi@c440000` |
| `QCOM_PMIC_GLINK` | `=m` | `=m` | `pmic-glink` (battery, USB-C) |
| `UCSI_PMIC_GLINK` | `=m` | `=m` | `qcom,sm8350-pmic-glink` USB-C |
| `BATTERY_BQ27XXX_I2C` | `=m` | `=m` | OnePlus 9 fuel gauge `ti,bq27541` (unmerged 2023 v4 DTS series) |
| `INPUT_PM8941_PWRKEY` | `=m` | `=m` | `pmk8350-pwrkey`, `pmk8350-resin` |
| **Remote processors** | | | |
| `QCOM_Q6V5_PAS` | `=m` | `=m` | `remoteproc-adsp/-cdsp/-slpi/-mpss` |
| `QCOM_SMP2P` | `=m` | `=m` | `smp2p` links |
| `QCOM_RMTFS_MEM` | `=m` | `=m` | `rmtfs-mem` |
| `QCOM_IPA` | `=m` | `=m` | modem data path (`ipa@1e40000`) |
| `QCOM_FASTRPC` | `=m` | `=m` | `fastrpc` on ADSP, CDSP and SLPI |
| **Audio** | | | |
| `SND_SOC_QDSP6_AFE` | `=m` | not set | `q6afe` (audio over the ADSP) |
| `SND_SOC_CS35L41_I2C` | **not built** | off | Xperia 1 III/5 III speaker amplifier `cirrus,cs35l41` |
| `SND_SOC_CS35L41_SPI` | **not built** | off | same amplifier on SPI |

## SM8450 and SM8475 (razr+ 2023)

Mainline has no `sm8475.dtsi` and no razr+ (`zeekr`) device tree. SM8475 reuses the
SM8450 clock, pin, interconnect and GPU drivers, so the SM8450 boards F45 ships
(`sm8450-hdk`, `-qrd`, `-samsung-r0q`, `-sony-xperia-nagara-pdx223/-pdx224`)
are the right basis for the options. What the razr+ itself needs beyond SoC support
(panel, touch, charger) cannot be audited until its device tree exists.

| Option | F45 | Rawhide | Needed by |
| --- | --- | --- | --- |
| **Clocks, pins, buses** | | | |
| `SM_GCC_8450` | `=m` | `=m` | SM8450 and SM8475 (`clock-controller@100000`) |
| `SM_GPUCC_8450` | **not built** | off | Adreno 730 clocks, also SM8475 (`qcom,sm8450-gpucc`) |
| `SM_DISPCC_8450` | `=m` | `=m` | display clocks |
| `SM_VIDEOCC_8450` | **not built** | off | video clocks, also SM8475 |
| `SM_CAMCC_8450` | **not built** | off | camera clocks, also SM8475 |
| `PINCTRL_SM8450` | `=m` | `=m` | `pinctrl@f100000` TLMM; SM8475 has no TLMM compatible upstream and reuses this driver |
| `PINCTRL_SM8450_LPASS_LPI` | `=m` | `=m` | `qcom,sm8450-lpass-lpi-pinctrl` |
| `INTERCONNECT_QCOM_SM8450` | `=m` | `=m` | `qcom,sm8450-*-noc` |
| `QCOM_GENI_SE` | `=y` | `=y` | serial engines |
| `QCOM_GPI_DMA` | `=m` | `=m` | `dma-controller` |
| `QCOM_LLCC` | `=m` | `=m` | `system-cache-controller` |
| **Storage and USB** | | | |
| `SCSI_UFS_QCOM` | `=m` | `=m` | `ufshc` (HDK, QRD) |
| `PHY_QCOM_QMP_UFS` | `=m` | `=m` | UFS PHY |
| `PHY_QCOM_QMP_COMBO` | `=m` | `=m` | USB3/DP combo PHY (the SM8475 compatible landed for 7.3) |
| `PHY_QCOM_USB_SNPS_FEMTO_V2` | `=m` | `=m` | USB 2 PHY |
| `USB_DWC3_QCOM` | `=m` | `=m` | `usb@a600000` |
| **Display and GPU** | | | |
| `DRM_MSM` | `=m` | `=m` | display and Adreno 730 |
| `ARM_SMMU_QCOM` | `=y` | `=y` | `iommu@15000000` |
| `TOUCHSCREEN_S6SY761` | **not built** | off | Xperia 1 IV/5 IV touch `samsung,s6sy761` (nagara) |
| **Power** | | | |
| `REGULATOR_QCOM_RPMH` | `=y` | `=y` | `pm8350-rpmh-regulators` and friends |
| `QCOM_PMIC_GLINK` | `=m` | `=m` | `pmic-glink` (HDK, QRD; battery and USB-C) |
| `UCSI_PMIC_GLINK` | `=m` | `=m` | `qcom,sm8450-pmic-glink` USB-C |
| `INPUT_PM8941_PWRKEY` | `=m` | `=m` | `pmk8350-pwrkey` |
| **Remote processors** | | | |
| `QCOM_Q6V5_PAS` | `=m` | `=m` | `remoteproc-adsp/-cdsp/-slpi/-mpss` |
| `QCOM_IPA` | `=m` | `=m` | modem data path |
| `QCOM_FASTRPC` | `=m` | `=m` | `fastrpc` |
| **Audio** | | | |
| `SND_SOC_SC8280XP` | `=m` | `=m` | `qcom,sm8450-sndcard` (SM8475 added in 7.3) |
| `SND_SOC_QDSP6_APM` | `=m` | not set | `q6apm` audio over the ADSP |
| `SND_SOC_CS35L41_I2C` | **not built** | off | Xperia 1 IV/5 IV amplifier `cirrus,cs35l41` (nagara) |
| `SND_SOC_CS35L41_SPI` | **not built** | off | same amplifier on SPI |
| **Wireless** | | | |
| `ATH11K_PCI` | `=m` | `=m` | WCN6855 Wi-Fi on the HDK and QRD (`qcom,wcn6855-pmu`) |
| `BT_HCIUART_QCA` | `=y` | `=y` | WCN6855 Bluetooth (`qcom,wcn6855-bt`) |

## Fragments

One per family, each a standard kernel config fragment that lists only what F45
lacks (merge on top of Fedora's config with `scripts/kconfig/merge_config.sh`, then
`make olddefconfig`):

| Fragment | For | Where it fits in packages |
| --- | --- | --- |
| [`kernel-config/pinephone.config`](kernel-config/pinephone.config) | PinePhone | Fedora's kernel is enough; use only if packages builds its own A64 kernel |
| [`kernel-config/tegra210.config`](kernel-config/tegra210.config) | Jetson Nano, Pixel C, Shield TV | `kernels/tegra210/`; only a comment, see `SND_SOC_NAU8825` |
| [`kernel-config/sm8350.config`](kernel-config/sm8350.config) | OnePlus 9 | `kernels/sm8350/` (packages#20) |
| [`kernel-config/sm8450.config`](kernel-config/sm8450.config) | razr+ 2023, SM8450 phones | `kernels/sm8450/` (packages#25) |

## Not verified

- Nothing was booted. "Built" means the option is in the image's config, not that a
  board works. The PinePhone boot-path result is about drivers and the initramfs, not a boot.
- The kernel source used for symbol checks is `v7.3`; the image's 7.3.6 and the f45
  dist-git's 7.3.8 may differ from it by stable patches. No row's value differs
  between 7.3.6 and 7.3.8 except `SND_SOC_NAU8825`.
- The rawhide column is dist-git, not resolved, and rawhide's 7.4 Kconfig was not
  run; a symbol that is `not set` there may still be on by default.
- Firmware beyond the files named above (Wi-Fi, Bluetooth, modem, GPU blobs) was
  not audited; the PinePhone's `rtw8723d_fw.bin` and `rtl8723cs_xx_fw.bin` and
  `rtl8723cs_xx_config.bin` are in the image.
- The OnePlus 9 rows rest on a 2023 patch series and the razr+ has no device tree
  at all, so their device lists are the SoC's, not those phones'.
- The Nura and postmarketOS wiki pages could not be read and were not used.

## Regenerating

See [`spikes/kconfig-audit/README.md`](../spikes/kconfig-audit/README.md).
