# Palm Pre (castle): draft device tree

**Draft. Never booted.** `omap3-palm-castle.dts` builds against mainline
and passes `dtbs_check` apart from the warnings listed below. Nobody has
run it on a Pre. Booting it is not part of this work: a RAM-only boot
needs Kepler's OK (factory#264).

Ticket: factory#288. Parent research: factory#264.

## What is here

| File | What it is |
| --- | --- |
| `omap3-palm-castle.dts` | Board device tree for the Pre on mainline's `omap34xx.dtsi`, `twl4030.dtsi` and `twl4030_omap3.dtsi`. It only describes parts that have a mainline binding. Every guess is marked `UNSURE:` in a comment. |

The file is not wired into any build yet. To try it, copy it to
`arch/arm/boot/dts/ti/omap/` in a kernel tree and add
`omap3-palm-castle.dtb` to that directory's `Makefile`.

## Sources and licence

| Item | Source | Licence |
| --- | --- | --- |
| `omap3-palm-castle.dts` | Written for this ticket. Only facts (addresses, GPIO numbers, voltages, key layout, pad offsets) came from Palm's code. No text was copied from Palm's files or from other device trees. | **Not decided.** Until then the repo's MIT `LICENSE` covers it. Upstream would expect `GPL-2.0-only OR MIT`; see the open question below. |
| Facts read from | Palm's webOS 1.4.0 kernel patch on Linux 2.6.24: `arch/arm/mach-omap3pe/board-sirloin-3430.c`, `board-sirloin-3430-pwr.c`, `board-sirloin-3430-hsmmc.c`, `mux.c`, `include/asm-arm/arch-omap/board-sirloin-3430.h`, `arch/arm/configs/omap_sirloin_3430_defconfig`, the I2C device headers, and `drivers/input/keyboard/maxim7359-keypad.c` | GPL-2.0 (the file headers say "version 2 of the License"). Not copied here. |
| Where those files came from | The GitHub mirror `mozyg/kernel`, commit `f9a2ed1c` ("palm patch for 1.4.0" on top of "seed vanilla 2.6.24"). | Third-party mirror. **Not checked** against Palm's own tarball: Palm's download site is gone, and the OpenEmbedded recipe found points at the 1.3.1 patch on that site. |
| Included at build time, not in this repo | `omap34xx.dtsi`, `omap3.dtsi`, `twl4030.dtsi`, `twl4030_omap3.dtsi` | GPL-2.0-only |
| | `dt-bindings/input/input.h`, `dt-bindings/pinctrl/omap.h` | GPL-2.0 |

Palm's file names say "sirloin" (the board family) and its `boardtype=`
values say "castle" (the Pre's hardware). The file name here follows the
ticket.

**Open question for Kepler:** should this file carry
`SPDX-License-Identifier: GPL-2.0-only OR MIT`? That is what an upstream
board file would normally use. Neither the ticket nor the repo says, so the
header has no SPDX line yet.

## dtbs_check results

Checked on 2026-12-07 against Linus's tree at `292ac9b6` (Linux 7.4-rc6),
with dtschema 2026.9 and the kernel's in-tree dtc (`DTC 1.7.2-g53373d13`):

```sh
make ARCH=arm omap2plus_defconfig
make ARCH=arm CHECK_DTBS=y ti/omap/omap3-palm-castle.dtb
make ARCH=arm W=1 ti/omap/omap3-palm-castle.dtb
```

The DTB builds. The same commands on `omap3-n900.dtb` give the baseline:
most warnings come from the SoC `.dtsi` files and show up for the N900
too (54 warning lines for the Pre, 84 for the N900). These are the ones
only the Pre file causes:

| Warning | Why | Fix |
| --- | --- | --- |
| `/: failed to match any schema with compatible: ['palm,omap3-castle', 'ti,omap3430', 'ti,omap3']` and the `oneOf` failure under `arm/ti/omap.yaml` | The board compatible is not listed. | The binding hunks below. Checked: with them applied, both warnings go away. |
| `keyboard@38: failed to match any schema with compatible: ['maxim,max7359']` | Mainline's `max7359` driver has no OF match table and no YAML binding. It still probes through the I2C id fallback. | A new `maxim,max7359` binding (and ideally an OF table in the driver). Not written here. |
| `Warning (avoid_unnecessary_addr_size): /ocp@68000000/pinmux@480025d8` (W=1 only) | `omap34xx.dtsi` gives the core2 pad block `#address-cells`; any board that puts pin groups there gets this. The N900 has no core2 groups, so it doesn't. | None needed in the board file. |

Not checked by schema: `ti,omap3-hsmmc`, `ti,omap3-dss` and a few other
OMAP3 blocks still have no YAML binding, so the `&mmc1` and `&mmc2`
settings were only checked by dtc, not by dtschema.

The binding hunks the board compatible needs (text only, not applied
anywhere):

```diff
--- a/Documentation/devicetree/bindings/arm/ti/omap.yaml
+++ b/Documentation/devicetree/bindings/arm/ti/omap.yaml
@@ (OMAP3430 list)
               - openpandora,omap3-pandora-600mhz
+              - palm,omap3-castle
--- a/Documentation/devicetree/bindings/vendor-prefixes.yaml
+++ b/Documentation/devicetree/bindings/vendor-prefixes.yaml
   "^ozzmaker,.*":
     description: OzzMaker
+  "^palm,.*":
+    description: Palm, Inc.
   "^panasonic,.*":
```

## Board revisions

Palm's board file picks parts by the `boardtype=` kernel argument
(`castle-evt0b` up to `castle-dvt3`). An unknown value counts as DVT3. With
no `boardtype=` at all, the default is EVT1. This draft follows DVT3, on
the guess that retail units are DVT3 or later. What the retail bootloader
passes was not checked. The parts in the DTS are the same on EVT1 and
DVT3; EVT1 differs in having the pulse backlight off and the opposite
headset-detect polarity. The differences between revisions:

- Accelerometer: KXSD9 on EVT1 and DVT3+, KXTE9 on EVT2 to DVT2.
- Display backlight: MAX8831 on I2C3 on EVT0b only; DVT3 uses pulse
  dimming from timer GPT9 (below).
- LP8501 LED driver: EVT1 and later.

Nothing in the board file tells the Pre and the Pre Plus apart. RAM size
(256 MB or 512 MB) should come from the bootloader.

## What Palm's board file has that this draft leaves out

GPIO numbers are Linux numbers; bank is N / 32 + 1, line N % 32.

| Part | Facts from Palm's code | Mainline binding | Mainline driver |
| --- | --- | --- | --- |
| Touch screen, Cypress CY8MRLN | McSPI1 CS0, 2 MHz; IRQ gpio 164; VDD enable gpio 163; Y axis flipped | None found | None found |
| Panel, Sony ACX567AKM | McSPI3 CS0, 1.5 MHz; DSS SDI, 2 data pairs, 24 bit; 320x480; pixel clock about 10.5 MHz (95133 ps); margins left 16, right 12, upper 3, lower 3; hsync 4, vsync 2; reset gpio 68; SDI powered by VPLL2 | Only `sony,acx565akm` (the N900's 800x480 panel) | Only `panel-sony-acx565akm` |
| Panel backlight | Pulse-count dimming: up and down pulses from GPT9 in PWM mode on ball Y2 (32 steps) | `ti,omap-dmtimer-pwm` exists, but no binding models pulse-count dimming | None found |
| Keyboard backlight, TPS60252 | I2C3 0x76 | None found | None found |
| Camera sensor, VX6852 | I2C2 0x10; CCP2 into the ISP, RAW10; enable gpio 101 | None found | None found |
| Proximity sensor, HSDL9100 | Detect gpio 55; enable gpio 56 (GPT10 PWM); LED pulses from GPT8 at 18 kHz | None found | None found |
| Light sensor, TEMT6200 | TWL4030 MADC channel 2; enable gpio 14 | MADC yes | No glue for the sensor |
| Fuel gauge, DS2784 | On the HDQ/1-Wire master (described, in 1-Wire mode) | `ti,omap3-1w` for the master | No DS2784 driver |
| Modem | UART1 at 115200 with RTS on gpio 149; power gpio 153, boot mode 154, wake modem 157, wake app 152, wake app over USB 155 | None | None |
| Bluetooth | UART2; reset gpio 178, wake 177, host wake 176. Chip not named. | Unknown until the chip is known | Unknown |
| WLAN | MMC2, 4 bit, SDIO at 1.8 V; reset gpio 139; VAUX1 3.0 V and VAUX3 1.8 V. Chip not named; the defconfig has a Marvell SDIO CIS workaround. | `marvell,sd8787.yaml` does not list older parts | Unknown until the chip is known |
| Audio | Palm's own ALSA driver over McBSP and the TWL4030; PCM to Bluetooth on gpio 41, 42, 43 | `ti,twl4030-audio` exists | No machine driver for this board |
| Headset detect, vibrator | Platform devices whose drivers were not read | Not checked | Not checked |
| Charger bypass | gpio 158 | None | None |
| Push-to-talk key (gpio 26), optical slider (gpio 137) | In Palm's generic key table; may not exist on the Pre | n/a | n/a |
| USB host | The defconfig enables OHCI in TLL mode; which port and what is on it is not in the board file | `ti,ohci-omap3` exists | Yes |

Palm-only input codes and what the draft uses instead:

| Palm code | Used here |
| --- | --- |
| `KEY_CENTER` (232) | `KEY_HOMEPAGE` |
| `KEY_END` on the power button | `KEY_POWER` |
| `KEY_ALT` (246, the "opt" key) | `KEY_LEFTALT` |
| `SW_SLIDER` | `SW_KEYPAD_SLIDE` |
| `SW_RINGER` | `SW_MUTE_DEVICE` (the sense may be inverted) |

## Pin muxing

Pad offsets come from Palm's `mux.c` (Palm's offset + 0x2000 is the
mainline pad address; the ETK pads, gpio 12 to 29, are in the OMAP3430
core2 block). Only the pins this draft uses are muxed: UART3, the gpio
keys, the keyboard IRQ, the WLAN reset and MSECURE. Everything else is
left as the bootloader sets it.

## Unsure

`grep -n UNSURE omap3-palm-castle.dts` lists each guess in place. In short:

- Board compatible `palm,omap3-castle` and the `palm` vendor prefix are
  proposals.
- Console on UART3 at 115200 (Palm muxes UART3 to the H20/H21 balls or to
  the USB pins).
- Memory node of 256 MB.
- Key code choices above, and the ringer switch sense.
- The name and source of the fixed 1.8 V eMMC rail.
- eMMC bus width: 4 here; Palm's config sets 4 wires and the 8-bit
  capability.
- WLAN reset polarity (read from the "n" in `WL_RST_nPWD`), and who
  powers VAUX1 and VAUX3 for WLAN.
- MMC2 voltage window: Palm offers the card only 1.8 V, but with a 3.0 V
  VAUX1 as `vmmc-supply` mainline would offer 3.0 V.
- VAUX1 feeding both Bluetooth and WLAN; VAUX2 and VAUX4 consumers.
- MSECURE (gpio 22) held high with a hog.
- Flash driver variant (TPS61050 or TPS61052).
- KXSD9 mount matrix and which `boardtype=` retail units use.
- LP8501 channel numbers and which side is left or right.
- MUSB VBUS budget.
