#!/usr/bin/env python3
"""Write Acrophoca's icons, mouse pointers, wallpaper and the themes' small pictures.

    make.py DESTDIR

Everything under DESTDIR/usr/share/icons/Acrophoca, and the pictures the GTK
and labwc themes in system_files/acrophoca/usr/share/themes/Acrophoca/ name.
Run by build_files/acrophoca/20-look.sh; needs only Python.
"""
import os
import sys
from pathlib import Path

from cursors import CURSORS
from glyphs import glyphs
from icons import ICONS
from pixels import Canvas, xcursor
from wallpaper import wallpaper

# What the theme falls back to for icons it doesn't draw.
PARENTS = "Tango,elementary-xfce,Adwaita,hicolor"


def centred(canvas, size):
    """The picture in the middle of a larger square, never stretched."""
    out = Canvas(size)
    out.paste(canvas, (size - canvas.w) // 2, (size - canvas.h) // 2)
    return out


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def link(path, target):
    """A relative link beside its target. A name already drawn wins."""
    if not (path.exists() or path.is_symlink()):
        path.symlink_to(target)


def icons(root):
    drawn, aliases, dirs = set(), [], {}
    for context, entries in ICONS.items():
        for name, (big, small, names) in entries.items():
            little = small() if small else big().half()
            versions = {16: (little, 1), 22: (centred(little, 22), 1), 24: (centred(little, 24), 1)}
            if big:
                large = big()
                versions |= {32: (large, 1), 48: (centred(large, 48), 1), 64: (large, 2), 128: (large, 4)}
            else:
                versions |= {32: (little, 2), 48: (centred(little.double(), 48), 1), 64: (little, 4)}
            for size, (canvas, scale) in versions.items():
                write(root / f"{size}x{size}/{context}/{name}.png", canvas.png(scale))
                dirs[f"{size}x{size}/{context}"] = (size, context)
            drawn.add(name)
            aliases += [(context, alias, name, versions) for alias in names]
            # Panels, applets and side bars ask for the symbolic name. Theirs
            # are drawn here in colour, as the rest of the desktop is.
            if context in ("status", "places", "devices"):
                aliases.append((context, f"{name}-symbolic", name, versions))
                aliases += [(context, f"{alias}-symbolic", name, versions) for alias in names]
    for context, alias, name, versions in aliases:
        if alias in drawn:
            continue
        for size in versions:
            link(root / f"{size}x{size}/{context}/{alias}.png", f"{name}.png")
    for name, (canvas, names) in glyphs().items():
        for size, (picture, scale) in {16: (canvas, 1), 24: (centred(canvas, 24), 1), 32: (canvas, 2),
                                       48: (centred(canvas, 24), 2)}.items():
            # GTK paints a .symbolic.png in the colour of the text beside it.
            data = picture.png(scale, {"K": (0, 0, 0, 255)})
            write(root / f"{size}x{size}/actions/{name}-symbolic.symbolic.png", data)
            for alias in names:
                link(root / f"{size}x{size}/actions/{alias}-symbolic.symbolic.png", f"{name}-symbolic.symbolic.png")
    kinds = {"places": "Places", "devices": "Devices", "mimetypes": "MimeTypes", "apps": "Applications",
             "categories": "Categories", "actions": "Actions", "status": "Status"}
    order = sorted(dirs, key=lambda d: (dirs[d][0], d))
    text = ["[Icon Theme]", "Name=Acrophoca", "Comment=Small pictures for Pinniped OS Acrophoca",
            f"Inherits={PARENTS}", "Example=folder", "Directories=" + ",".join(order), ""]
    for name in order:
        size, context = dirs[name]
        text += [f"[{name}]", f"Size={size}", f"Context={kinds[context]}", "Type=Fixed", ""]
    write(root / "index.theme", "\n".join(text).encode())


def cursors(root):
    for name, (frames, names) in CURSORS.items():
        write(root / "cursors" / name, xcursor(frames()))
        for alias in names:
            link(root / "cursors" / alias, name)


def button(glyph, pressed=False, off=False):
    """A title bar button, 16x14."""
    c = Canvas(16, 14)
    c.rect(0, 0, 15, 13, "F")
    top, bottom = ("K", "W") if pressed else ("W", "K")
    c.line(0, 0, 14, 0, top)
    c.line(0, 0, 0, 12, top)
    c.line(0, 13, 15, 13, bottom)
    c.line(15, 0, 15, 13, bottom)
    if not pressed:
        c.line(1, 12, 14, 12, "S")
        c.line(14, 1, 14, 12, "S")
    d = 1 if pressed else 0
    ink = "S" if off else "K"
    if off:
        glyph(c, d + 1, "W")
    glyph(c, d, ink)
    return c


def g_close(c, d, ink):
    for i in (0, 1):
        c.line(4 + i + d, 3 + d, 10 + i + d, 9 + d, ink)
        c.line(10 + i + d, 3 + d, 4 + i + d, 9 + d, ink)


def g_max(c, d, ink):
    c.rect(3 + d, 2 + d, 11 + d, 10 + d, None, ink)
    c.line(3 + d, 3 + d, 11 + d, 3 + d, ink)


def g_restore(c, d, ink):
    c.rect(5 + d, 2 + d, 11 + d, 7 + d, None, ink)
    c.line(5 + d, 3 + d, 11 + d, 3 + d, ink)
    c.rect(3 + d, 5 + d, 9 + d, 10 + d, "F", ink)
    c.line(3 + d, 6 + d, 9 + d, 6 + d, ink)


def g_iconify(c, d, ink):
    c.rect(4 + d, 9 + d, 9 + d, 10 + d, ink)


def arrow(direction, ink="K"):
    """A small solid arrow in a 7x7 box, for scroll bars and lists."""
    c = Canvas(7)
    for i in range(4):
        c.line(i, 2 + i, 6 - i, 2 + i, ink)
    for _ in range({"down": 0, "left": 1, "up": 2, "right": 3}[direction]):
        c = c.turn()
    return c


def check(ink="K"):
    c = Canvas(7)
    for x, y in ((0, 2), (1, 3), (2, 4), (3, 3), (4, 2), (5, 1), (6, 0)):
        c.line(x, y, x, y + 2, ink)
    return c


def radio(on, off=False):
    c = Canvas(12)
    c.disc(5.5, 5.5, 5.5, "W", "S")
    inner = Canvas(12)
    inner.disc(5.5, 5.5, 4.5, "F" if off else "W", "D")
    c.paste(inner, 0, 0)
    for y in range(12):  # lit from the top left: the far edge is light
        for x in range(12):
            if x + y > 11 and c.px[y][x] in "SD":
                c.px[y][x] = "W" if c.px[y][x] == "S" else "F"
    if on:
        c.disc(5.5, 5.5, 1.5, "S" if off else "K")
    return c


def theme(root):
    def both(path, canvas):
        write(root / f"{path}.png", canvas.png())
        write(root / f"{path}@2.png", canvas.png(2))

    for name in ("up", "down", "left", "right"):
        both(f"gtk-3.0/assets/{name}", arrow(name))
        both(f"gtk-3.0/assets/{name}-off", arrow(name, "S"))
        both(f"gtk-3.0/assets/{name}-lit", arrow(name, "W"))
    both("gtk-3.0/assets/check", check())
    both("gtk-3.0/assets/check-off", check("S"))
    both("gtk-3.0/assets/check-lit", check("W"))
    for on in (False, True):
        word = "on" if on else "off"
        both(f"gtk-3.0/assets/radio-{word}", radio(on))
        both(f"gtk-3.0/assets/radio-{word}-off", radio(on, True))
    # Every other pixel: the track of a scroll bar.
    track = Canvas(2)
    track.stamp("WF\nFW")
    both("gtk-3.0/assets/track", track)
    for name, glyph in (("close", g_close), ("maximize", g_max), ("restore", g_restore), ("minimize", g_iconify)):
        both(f"gtk-3.0/assets/{name}", button(glyph))
        both(f"gtk-3.0/assets/{name}-pressed", button(glyph, True))

    # labwc scales these for a scaled display, so they are drawn at 4x.
    for name, glyph in (("close", g_close), ("max", g_max), ("max_toggled", g_restore), ("iconify", g_iconify)):
        for state in ("active", "inactive"):
            write(root / f"labwc/{name}-{state}.png", button(glyph).png(4))
            write(root / f"labwc/{name}_hover-{state}.png", button(glyph).png(4))


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    share = Path(sys.argv[1]) / "usr/share"
    icons(share / "icons/Acrophoca")
    cursors(share / "icons/Acrophoca")
    theme(share / "themes/Acrophoca")
    write(share / "backgrounds/acrophoca/strata.png", wallpaper().png(8))
    for path, _, names in os.walk(share / "icons/Acrophoca"):
        for name in names:
            if not (Path(path) / name).exists():
                sys.exit(f"broken link: {path}/{name}")


if __name__ == "__main__":
    main()
