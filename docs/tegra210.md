# Tegra210 device trees

Mainline Linux has device trees for three Tegra210 boards we care about
([#263](https://github.com/Pinniped-OS/factory/issues/263)):

| Board | DTB |
|---|---|
| Jetson Nano | `nvidia/tegra210-p3450-0000.dtb` |
| Pixel C (smaug) | `nvidia/tegra210-smaug.dtb` |
| 2017 Shield TV (darcy) | `nvidia/tegra210-p2894-0050-a08.dtb` |

## The check

The workflow `.github/workflows/dtbs-check-tegra210.yml` runs on pull requests
that touch it, its script or its baseline, and on `workflow_dispatch`. It:

1. clones the pinned mainline tag (`KERNEL_TAG`, now `v7.3`) shallow, blobless and
   sparse (about 150 MB, not the whole tree),
2. installs a pinned `dtschema`,
3. runs `make defconfig` and `make CHECK_DTBS=y` on the three DTBs,
4. compares the warnings per board with `tests/dtbs-baseline/tegra210/<board>.txt`.

A warning in the baseline is a known upstream one and doesn't fail the job.
A warning the baseline lacks fails it. A warning that went away is printed so
the baseline can shrink. The full log and per-board lists are uploaded as the
`dtbs-check-tegra210` artifact.

`tests/dtbs-check.sh` does the comparing and is not specific to Tegra: give it a
kernel tree, a baseline directory, an output directory and DTB paths. To
regenerate a baseline after bumping the tag, run it with `UPDATE=1` and review
the diff.

A `workflow_dispatch` run can take a `kernel_ref` to check another tag or
branch, such as the current Linus tree. Its warnings may then differ from the
baseline, which is the point: it shows what the next bump will bring.

## Baseline on v7.3 (dtschema 2026.9)

27 warnings in all. They are upstream problems, not ours.

| Warning | Nano | Pixel C | Shield TV |
|---|---|---|---|
| `/pcie@1003000`: no schema for `nvidia,tegra210-pcie` | 1 | 1 | 1 |
| `pci@1,0`, `pci@2,0`: `nvidia,num-lanes` has the wrong type | 2 | 2 | 2 |
| `cpu@0`: `clock-latency` without `operating-points` | 2 | 2 | 2 |
| `thermal-zones`: `cooling-maps` entry names don't match `^map` | 2 | 1 | 1 |
| `pmic@3c` (max77620): extra nodes and properties | 1 | 0 | 5 |
| `padctl@7009f000`: `role-switch-default-mode`, missing `connector` | 0 | 2 | 0 |
| **Total** | **8** | **8** | **11** |

The exact lines are in `tests/dtbs-baseline/tegra210/`.

## What is and isn't verified

- Verified locally on 2026-12-07: the same sparse clone of `v7.3`, `dtschema`
  2026.9, `make ARCH=arm64 defconfig` and the script produce the 27 warnings
  above, a second run reports no change, and a baseline with one line removed
  or one line added makes the script report it and exit 1. The workflow itself
  has been through actionlint and zizmor but has not run on GitHub yet.
- The warnings are a property of the pinned tag and `dtschema` version. A new
  `dtschema` can add warnings with no kernel change, which is why it is pinned.
- Only schema checks run. Nothing here boots these trees.

## Does Fedora 45's kernel build them?

Yes, going by its sources. The `f45` branch of Fedora's `kernel` package is on
7.3.8 and its `kernel-aarch64-fedora.config` sets `CONFIG_ARCH_TEGRA=y` and
`CONFIG_ARCH_TEGRA_210_SOC=y`, so the Tegra210 DTBs are built. The drivers the
three trees lean on are there too: `MFD_MAX77620`, `REGULATOR_MAX77620`,
`PINCTRL_MAX77620`, `PCI_TEGRA` (built in), and as modules `PHY_TEGRA_XUSB`,
`USB_XHCI_TEGRA`, `USB_TEGRA_XUDC`, `MMC_SDHCI_TEGRA`, `DRM_TEGRA`,
`TEGRA210_EMC` and the `SND_SOC_TEGRA210_*` set. `v7.3` with the upstream arm64
`defconfig` also builds all three DTBs, as the check shows.

Not verified: that the three DTB files are in a built Fedora kernel RPM. That
needs the RPM or a build, and the kernel config work is
[#249](https://github.com/Pinniped-OS/factory/issues/249).
