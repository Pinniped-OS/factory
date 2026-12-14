#!/usr/bin/env python3
"""The kernel, initramfs and DTB sizes against lk2nd's window (factory#256).

  sizes.py --zimage Z --image I --text-offset 0x208000 --bss N \\
      [--initramfs F] [--initramfs-note TEXT] \\
      --device 'NAME|WINDOW|DTB|NOTE' ...

Prints a Markdown table. The fit columns come from check_window() in
lk2nd-sync (factory#257), the script that will copy these files for lk2nd,
so the table refuses exactly what that script would:

  - "lk2nd-sync" uses its shipped setting, headroom 0;
  - "with unpacking" adds an estimate of the room an ARM zImage needs to
    unpack itself: it decompresses to RAM base + TEXT_OFFSET and, when that
    overlaps, first moves itself above the end of the unpacked Image. So the
    kernel needs about TEXT_OFFSET - 0x8000 + Image + BSS bytes more than
    the zImage (BSS is cleared right after the Image). The decompressor's
    own stack and heap are not counted, so this is a lower bound.

WINDOW takes lk2nd-sync's size syntax (0x07c00000, 124M). An empty DTB
path prints the row with the DTB marked missing.
"""

import argparse
import importlib.machinery
import importlib.util
import sys
from pathlib import Path

MIB = 1024 * 1024
LK2ND_SYNC = (Path(__file__).resolve().parents[2]
              / "system_files/platforms/apq8064/usr/libexec/pinniped-os/lk2nd-sync")


def load_lk2nd_sync(path=LK2ND_SYNC):
    loader = importlib.machinery.SourceFileLoader("lk2nd_sync", str(path))
    spec = importlib.util.spec_from_loader("lk2nd_sync", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def mib(size):
    return f"{size / MIB:.2f}"


def verdict(sync, window, kernel, initrd, dtb, headroom):
    config = {"window": window, "kernel_offset": 0x8000, "headroom": headroom}
    try:
        sync.check_window(config, kernel, initrd, dtb)
    except sync.Refuse as refused:
        return f"no: {refused}"
    return "fits"


def table(sync, zimage, image, text_offset, bss, initrd, initrd_note, devices):
    unpack = text_offset - 0x8000 + image.stat().st_size + bss
    initrd_size = initrd.stat().st_size if initrd else 0
    lines = [
        "| Device | lk2nd window (MiB) | zImage | DTB | initramfs | Total | Free | "
        "lk2nd-sync (headroom 0) | With unpacking |",
        "|---|---|---|---|---|---|---|---|---|",
    ]
    for name, window, dtb, note in devices:
        if dtb is None:
            lines.append(f"| {name} | {mib(window)} | {mib(zimage.stat().st_size)} | "
                         f"none | {mib(initrd_size)} | n/a | n/a | {note} | {note} |")
            continue
        total = zimage.stat().st_size + initrd_size + dtb.stat().st_size
        lines.append(
            f"| {name} | {mib(window)} | {mib(zimage.stat().st_size)} | "
            f"{dtb.stat().st_size / 1024:.1f} KiB | {mib(initrd_size)} | {mib(total)} | "
            f"{mib(window - total)} | {verdict(sync, window, zimage, initrd, dtb, 0)} | "
            f"{verdict(sync, window, zimage, initrd, dtb, unpack)} |")
    lines += [
        "",
        "Sizes in MiB unless marked. zImage, initramfs and DTB are the files lk2nd loads; "
        f"the unpacked Image is {mib(image.stat().st_size)} MiB, BSS {mib(bss)} MiB and "
        f"TEXT_OFFSET {text_offset:#x}, so unpacking needs about {mib(unpack)} MiB on top "
        "of the zImage.",
    ]
    if initrd_note:
        lines.append(f"initramfs: {initrd_note}")
    notes = [f"{name}: {note}" for name, _, dtb, note in devices if note and dtb is not None]
    lines += notes
    return "\n".join(lines) + "\n"


def parse_device(sync, text):
    try:
        name, window, dtb, note = text.split("|", 3)
    except ValueError:
        raise argparse.ArgumentTypeError(f"want NAME|WINDOW|DTB|NOTE, not {text!r}")
    return name, sync.parse_size(window), Path(dtb) if dtb else None, note


def main(argv):
    sync = load_lk2nd_sync()
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--zimage", type=Path, required=True)
    parser.add_argument("--image", type=Path, required=True)
    parser.add_argument("--text-offset", type=lambda t: int(t, 0), required=True)
    parser.add_argument("--bss", type=lambda t: int(t, 0), required=True)
    parser.add_argument("--initramfs", type=Path)
    parser.add_argument("--initramfs-note", default="")
    parser.add_argument("--device", action="append", required=True,
                        type=lambda t: parse_device(sync, t))
    args = parser.parse_args(argv)
    sys.stdout.write(table(sync, args.zimage, args.image, args.text_offset, args.bss,
                           args.initramfs, args.initramfs_note, args.device))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
