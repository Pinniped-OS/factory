# armhf Qualcomm kernel (Nexus 7 2013 and HP TouchPad)

Debian's armhf `armmp` kernel has no `ARCH_QCOM` and no `DRM_MSM`, so
`monk:forky` cannot drive the Nexus 7 2013 (`flo`, APQ8064) or the HP
TouchPad (APQ8060). This is the kernel half of both devices
([factory#256](https://github.com/Pinniped-OS/factory/issues/256), for #143
and #150). Nothing here is installed in a published image yet; the device
overlay is #259.

## The recipe

| File | What it does |
| --- | --- |
| `kernel/armhf-qcom/build.sh` | Fetches Debian's source and armmp config, applies the fragments, checks them, cross-builds, runs `dtbs_check`, prints sizes |
| `kernel/armhf-qcom/qcom.config` | The device fragment, commented option by option |
| `kernel/armhf-qcom/build-env.config` | Build settings that differ from Debian for non-device reasons |
| `kernel/armhf-qcom/check_config.py` | Fails if a fragment line is not in the final `.config`, or names a symbol the tree lacks |
| `kernel/armhf-qcom/sizes.py` | The size table, using `lk2nd-sync`'s own window check |
| `kernel/armhf-qcom/gate.Containerfile`, `gate-install.sh` | The QEMU gate's test image: published `monk:forky` with this kernel swapped in |
| `tests/dtbs-baseline/armhf-qcom/` | Accepted `dtbs_check` warnings |
| `.github/workflows/armhf-qcom-kernel.yml` | Runs all of it |

To build by hand, in the Debian base `images.toml` pins:

```
podman run --rm -v "$PWD":/w:z -w /w -e OUT=/w/out/armhf-qcom \
    docker.io/library/debian:forky@sha256:<base_digest> kernel/armhf-qcom/build.sh
```

`CONFIG_ONLY=1` stops after the config check (under a minute). A full build
needs about 15 GB in `WORK`.

## Source and version

- **Source:** Debian's `linux` source package (`apt-get source`), so the
  kernel carries Debian's patches and matches the userspace and module
  layout the image already has. Mainline at the same version would also
  work: none of the Qualcomm drivers used here is patched by Debian. Debian's
  source was chosen because the base config is Debian's, and it was built
  against Debian's tree.
- **Config:** Debian's own resolved armmp config, taken from the
  `linux-base-<abi>-armmp` package (`/usr/lib/modules/<kver>/config`), not
  rebuilt from `debian/config/`. Then `merge_config.sh` with the two
  fragments, and `make olddefconfig`.
- **Version:** by default, whatever `linux-image-armmp:armhf` resolves to in
  the pinned base after `apt-get update`, which is the kernel the next
  `monk:forky` build would install. `[bases.debian]` has no `apt_snapshot`,
  so this moves with forky. The workflow runs weekly and takes a
  `kernel_version` input to pin one. That only works while forky's archive
  still carries that version: `apt-get source` and the package lookup both
  read the live mirror, not snapshot.debian.org. When this was written that was
  `7.3.8-1`; the published `monk:forky` (built 2026-12-09) still had
  `7.3.6+deb14-armmp`. The issue text names 7.3.6 for the same reason.
- **Release name:** `<version>-armmp-qcom`, e.g. `7.3.8-armmp-qcom`. It keeps
  `armmp` because `tests/debian/boot-test.sh` checks for the armmp flavour,
  and adds `-qcom` so the package never clashes with Debian's.
- **Packaging:** the kernel's own `make bindeb-pkg`, image package only
  (`linux-image-<release>`), version `<debian version>+qcom1`.

## The device fragment

Each symbol comes from a `compatible` in `qcom-apq8064-asus-nexus7-flo.dts`
and the files it includes, or in `qcom-msm8660.dtsi` for the TouchPad,
traced to the driver's `of_match` table and its Makefile. `check_config.py`
checks that each one is defined in the tree's Kconfig and survives
`olddefconfig`. All 37 did, on Debian 7.3.8-1.

| Area | Symbols | Debian before |
| --- | --- | --- |
| SoC | `ARCH_QCOM=y`, `ARCH_QCOM_RESERVE_SMEM=y` | off |
| Clocks | `COMMON_CLK_QCOM`, `MSM_GCC_8960`, `MSM_MMCC_8960`, `MSM_GCC_8660`, `QCOM_CLK_RPM` (all `y`) | off |
| Pin control | `PINCTRL_MSM`, `PINCTRL_APQ8064`, `PINCTRL_MSM8660`, `PINCTRL_QCOM_SSBI_PMIC` (all `y`) | off |
| Buses, PMIC, power | `QCOM_GSBI`, `SERIAL_MSM`, `SERIAL_MSM_CONSOLE`, `I2C_QUP`, `MFD_QCOM_RPM`, `REGULATOR_QCOM_RPM`, `MFD_PM8XXX`, `MSM_IOMMU` (all `y`) | off |
| eMMC | `MMC_ARMMMCI=m`, `QCOM_BAM_DMA=y`, `MMC_QCOM_DML=y` | `MMC_ARMMMCI=m` only |
| Display and GPU | `DRM_MSM=m`, `DRM_MSM_MDP4`, `DRM_MSM_DSI`, `DRM_MSM_DSI_28NM_8960_PHY`, `DRM_PANEL_JDI_LT070ME05000=m` | off |
| Touch | `TOUCHSCREEN_ELAN=m` (`elan,ekth3500`, `elants_i2c`) | off |
| Fuel gauge | `BATTERY_BQ27XXX=m`, `BATTERY_BQ27XXX_I2C=m` (`ti,bq27541`) | core only |
| USB OTG | `USB_CHIPIDEA=m` with `_UDC`, `_HOST`, `_MSM`; `PHY_QCOM_USB_HS=m` | all but the PHY |
| Wi-Fi (TouchPad) | `ATH6KL=m`, `ATH6KL_SDIO=m` | already on |

Notes:

- **No `ARCH_MSM8960` or `ARCH_MSM8X60`.** Linux 7.3's `mach-qcom/Kconfig`
  has only `ARCH_QCOM` and `ARCH_QCOM_RESERVE_SMEM`. The "APQ8064/MSM8960"
  parts of #256's list are the clock and pin control drivers above.
- **`ARCH_QCOM_RESERVE_SMEM`** moves `TEXT_OFFSET` from `0x8000` to
  `0x208000` (`arch/arm/Makefile`), so the kernel does not unpack over
  shared memory in the first 2 MiB of RAM on these SoCs. It applies to every
  platform this kernel boots, QEMU `virt` included, which is why the QEMU
  gate matters.
- **USB OTG** is the ChipIdea dual-role driver: with `dr_mode = "otg"` it
  switches between host and device by the ID pin through `otg.o`, which is
  always built (`drivers/usb/chipidea/Makefile`). `CONFIG_USB_OTG` stays
  off. It adds only the HNP/SRP state machine (`USB_OTG_FSM`), which a
  tablet does not need.
- Core SoC drivers are built in, so the serial console, clocks, regulators
  and pin control work before the initramfs. Devices are modules, as Debian
  builds them. `DRM_MSM` has to be a module because Debian's `DRM` is one.
- Not included, on purpose: CPU frequency scaling (`KRAITCC`,
  `ARM_QCOM_CPUFREQ_NVMEM`), Wi-Fi and Bluetooth on `flo` (`WCN36XX` and
  the WCNSS remoteproc; `flo`'s tree has no Wi-Fi node), audio, and the
  PMIC's power key, RTC and vibrator. Add them when the overlay (#259) needs
  them.
- The GPU needs `a300_pm4.fw` and `a300_pfp.fw`, and `ath6kl` needs the
  AR6003 firmware. Those are firmware packages, not kernel options.

`build-env.config` holds the release name (`LOCALVERSION`) and turns off
debug info (`DEBUG_INFO_NONE`). Module signing stays as Debian's config
resolves it (the lockdown LSM selects it); the build signs with a throwaway
key the kernel generates, not Debian's key.

## Device trees

- `qcom/qcom-apq8064-asus-nexus7-flo.dtb`: built from the tree.
- **There is no TouchPad device tree in the kernel tree.** Linux 7.3.8's
  `arch/arm/boot/dts/qcom/` has `qcom-apq8060-dragonboard.dts` and
  `qcom-msm8660-surf.dts` for this SoC, and nothing named `tenderloin` or
  `topaz`, and `Documentation/devicetree/bindings/arm/qcom.yaml` lists
  neither. The only `topaz` under `arch/arm/boot/dts` is a Marvell switch in
  `armada-385-clearfog-gtr.dtsi`. The community tree #143 mentions is not
  upstream. `qcom/qcom-apq8060-dragonboard.dtb` is built and checked in its
  place, because it uses the same `qcom-msm8660.dtsi`.

`dtbs_check` runs through `tests/dtbs-check.sh` with `ARCH=arm` against
`tests/dtbs-baseline/armhf-qcom/`, so only a new warning fails. Regenerate
the baseline after a kernel bump with `UPDATE=1` once the new warnings are
read.

Where the DTBs land: the upstream package puts them, flat, in
`/usr/lib/linux-image-<kver>/`, as checked with `dpkg-deb -c`. Debian's own
7.3 packages put them, also flat, in `/usr/lib/modules/<kver>/dtb/`. That is
what `lk2nd-sync.conf` reads (`dtb_dirs`). The gate image links
`/usr/lib/modules/<kver>/dtb` to the package directory, so both paths
resolve. This answers the open question in
[boot-artifacts.md](boot-artifacts.md) for this kernel.

## QEMU gate

The `gate` job takes the published `monk:forky`, checks its signature with
`keys/cosign.pub`, and swaps in this kernel (`gate.Containerfile`): it
installs the package, purges Debian's armmp packages, and rebuilds the
dracut initramfs with the image's own settings. Then it runs the Debian
lane's own `tests/debian/vm-install.sh`, which boots this kernel to run
`bootc install`, and `tests/debian/boot-test.sh` under U-Boot's EFI (and
EDK2 when Ubuntu ships it). It also checks the boot log names this kernel's
release.

Why the published image and not a fresh build of `debian/Containerfile`:
the armhf image build runs under emulation for hours, and its output only
differs from the published image in the kernel. Swapping the kernel tests
the kernel and leaves `debian/` and its publisher alone.

## Sizes

lk2nd loads the kernel, initramfs and DTB into a fixed window: 124 MiB
on its msm8960 target (`flo`), 50 MiB on every other target, the TouchPad
included ([lk2nd.md](lk2nd.md)). `sizes.py` uses `check_window()` from
`lk2nd-sync`, so the table refuses what that script would.

Local build of `7.3.8-armmp-qcom` (Debian 7.3.8-1), 2026-12-12. The
zImage is 7,086,592 bytes; it moves by a few KiB from one rebuild to the
next. Debian's own 7.3.6 armmp zImage is 7,025,152.
The unpacked Image is 27,819,700 bytes and BSS 392,144 (from `System.map`).
The flo DTB is 36,671 bytes and the DragonBoard DTB 22,620. The initramfs
column is a proxy: the dracut initramfs in the published `monk:forky`,
built for Debian's own 7.3.6 kernel (14,409,483 bytes). The CI gate job
prints the same table with the initramfs rebuilt for this kernel.

| Device | lk2nd window (MiB) | zImage | DTB | initramfs | Total | Free | lk2nd-sync (headroom 0) | With unpacking |
|---|---|---|---|---|---|---|---|---|
| Nexus 7 2013 (flo) | 124.00 | 6.76 | 35.8 KiB | 13.74 | 20.54 | 103.46 | fits | fits |
| HP TouchPad | 50.00 | 6.76 | none | 13.74 | n/a | n/a | no TouchPad device tree in the kernel tree | no TouchPad device tree in the kernel tree |
| APQ8060 DragonBoard (TouchPad stand-in) | 50.00 | 6.76 | 22.1 KiB | 13.74 | 20.52 | 29.48 | fits | no: kernel needs 37395604 bytes with headroom, but only 35889152 fit below the initramfs and DTB |

Sizes in MiB unless marked. zImage, initramfs and DTB are the files lk2nd loads; the unpacked Image is 26.53 MiB, BSS 0.37 MiB and TEXT_OFFSET 0x208000, so unpacking needs about 28.90 MiB on top of the zImage.
initramfs: proxy: the published monk:forky's dracut initramfs for Debian's 7.3.6+deb14-armmp (14,409,483 bytes); the CI gate job's table, with the initramfs rebuilt for this kernel, replaces it
Nexus 7 2013 (flo): lk2nd msm8960 target
APQ8060 DragonBoard (TouchPad stand-in): same SoC file as the TouchPad; lk2nd's default 50 MiB window

What it says:

- **Nexus 7 2013:** fits the 124 MiB window with about 100 MiB to spare,
  even with the unpacking estimate.
- **TouchPad (50 MiB):** the three files fit with about 29 MiB free, so
  `lk2nd-sync` as shipped (headroom 0) accepts them. With the unpacking
  estimate, the kernel is about 1.4 MiB (1,502,356 bytes) short. That comes
  from the 2 MiB `TEXT_OFFSET` set by `ARCH_QCOM_RESERVE_SMEM`, the 26.5 MiB
  unpacked multiplatform Image and its BSS. Ways out, none tried:
  - a smaller initramfs (`hostonly`, or fewer dracut modules);
  - a TouchPad-only kernel without the other armmp platforms;
  - measuring the real need on a device and setting `headroom`.

## Not verified

- Any boot on a Nexus 7 or a TouchPad. Nothing here touched hardware.
- That the fragment is enough for a usable device: the symbols come from the
  device tree, not from a boot log.
- The QEMU gate result: it runs in CI.
- The room an ARM zImage needs to unpack itself under lk2nd. The table's
  estimate counts TEXT_OFFSET, the Image and BSS, but not the
  decompressor's own stack and heap.
