# Hardware

Which tag to use on a given device, where it isn't simply the generic
`<image>:45`.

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
