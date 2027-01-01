#!/usr/bin/env python3
"""Write Enaliarctos's icons, mouse pointers and wallpaper, and the themes' small pictures.

    make.py DESTDIR

Run by build_files/enaliarctos/20-look.sh. Almost everything is SVG. What
has to be PNG (wlmaker's dock, the wallpaper, labwc's buttons) is drawn from
SVG with GdkPixbuf, which the image has for its login window.
"""
import sys
from pathlib import Path

from icons import ICONS, INK, PAPER, SEAL, disc, path, poly, rect, svg

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "acrophoca/theme"))
import pixels  # noqa: E402

# The pointers are Acrophoca's, in this seal's black with a white edge.
pixels.PALETTE |= {"W": (0x17, 0x13, 0x1A, 255), "K": (255, 255, 255, 255), "L": (0x3B, 0x35, 0x3E, 255),
                   "E": (0xB4, 0x5A, 0x6E, 255), "G": (0x6E, 0x2A, 0x3C, 255), "M": (0xE3, 0xA9, 0xB4, 255)}
from cursors import CURSORS  # noqa: E402

PARENTS = "Adwaita,hicolor"
KINDS = {"places": "Places", "devices": "Devices", "mimetypes": "MimeTypes", "apps": "Applications",
         "categories": "Categories", "actions": "Actions", "status": "Status"}
# Pictures on the dock: wlmaker reads PNGs of this size.
DOCK = {"files": "system-file-manager", "terminal": "utilities-terminal", "web": "web-browser",
        "editor": "accessories-text-editor", "software": "system-software-install",
        "settings": "preferences-system", "trash": "user-trash", "seal": "pinniped-enaliarctos"}


def write(target, data):
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)


def png(target, data, width, height=None):
    import gi
    gi.require_version("GdkPixbuf", "2.0")
    from gi.repository import GdkPixbuf
    loader = GdkPixbuf.PixbufLoader.new_with_type("svg")
    loader.set_size(width, height or width)
    loader.write(data)
    loader.close()
    target.parent.mkdir(parents=True, exist_ok=True)
    loader.get_pixbuf().savev(str(target), "png", [], [])


def icons(root):
    drawn = {name for entries in ICONS.values() for name in entries}
    for context, entries in ICONS.items():
        for name, (body, names) in entries.items():
            write(root / f"scalable/{context}/{name}.svg", svg(body))
            names = [n for n in names if n not in drawn]
            if context in ("status", "places", "devices"):
                # Panels and side bars ask for the symbolic name. Theirs are
                # these, in colour.
                names += [f"{n}-symbolic" for n in [name, *names]]
            for alias in names:
                link = root / f"scalable/{context}/{alias}.svg"
                if not link.is_symlink():
                    link.symlink_to(f"{name}.svg")
    text = ["[Icon Theme]", "Name=Enaliarctos", "Comment=Shaded grey and garnet, for Pinniped OS Enaliarctos",
            f"Inherits={PARENTS}", "Example=folder", "Directories=" + ",".join(f"scalable/{c}" for c in ICONS), ""]
    for context in ICONS:
        text += [f"[scalable/{context}]", "Size=64", "MinSize=12", "MaxSize=512", f"Context={KINDS[context]}",
                 "Type=Scalable", ""]
    write(root / "index.theme", "\n".join(text).encode())


def cursors(root):
    for name, (frames, names) in CURSORS.items():
        write(root / "cursors" / name, pixels.xcursor(frames()))
        for alias in names:
            link = root / "cursors" / alias
            if not (link.exists() or link.is_symlink()):
                link.symlink_to(name)


def small(body, size):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 16 16">'
            f"{body}</svg>\n").encode()


CROSS = "M4,4 L12,12 M12,4 L4,12"
ARROWS = {"up": "8,3 14,13 2,13", "down": "2,3 14,3 8,13", "left": "3,8 13,2 13,14", "right": "3,2 13,8 3,14"}


def pictures(root):
    """What gtk.css and labwc's themerc name."""
    assets = root / "gtk-3.0/assets"
    shapes = {name: poly(points, "#3b353e", None) for name, points in ARROWS.items()}
    shapes |= {"check": path("M3,8 L7,12.5 L13.5,2.5", INK, 2.4), "check-off": path("M3,8 L7,12.5 L13.5,2.5", "#8d878f", 2.4),
               "dash": path("M4,8 L12,8", INK, 2.4), "close": path(CROSS, INK, 2.2), "dimple": disc(8, 8, 4, "#6b656e", None)
               + disc(8.8, 8.8, 3.2, "#e6e3e8", None) + disc(8.2, 8.2, 2.6, "#aaa6ac", None)}
    for name, lit in (("radio-off", False), ("radio-on", True)):
        shapes[name] = (disc(8, 8, 6.8, "#ffffff" if lit else "#aaa6ac", "#3b353e", 1.4)
                        + path("M3.6,11.5 A5.4,5.4 0 0 1 11.5,3.6", "#6b656e", 1.2)
                        + (disc(8, 8, 2.8, "#8f3f54", None) if lit else ""))
    for name, body in shapes.items():
        size = 9 if name in ARROWS else 12 if name.startswith("check") or name in ("close", "dash") else 14
        write(assets / f"{name}.svg", small(body, size))
        write(assets / f"{name}@2.svg", small(body, size * 2))
    # labwc frames the login window.
    button = rect(0.5, 0.5, 15, 15, "#aaa6ac", "#17131a", width=1) + path("M1.5,14 L1.5,1.5 L14,1.5", PAPER, 1)
    for state in ("active", "inactive"):
        write(root / f"labwc/close-{state}.svg", small(button + path(CROSS, INK, 2), 16))


def wallpaper():
    """Plain slate, as a workspace should be, with the seal pressed into it."""
    seal = SEAL[SEAL.index("<path"):]
    body = seal[:seal.index("/>") + 2].replace('fill="url(#g)"', 'fill="{}"').replace(f'stroke="{INK}" stroke-width="1.5"', 'stroke="none"')
    at = '<g transform="translate({} {}) scale(9)" opacity="{}">{}</g>'
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="3840" height="2160" viewBox="0 0 3840 2160">'
            '<defs><radialGradient id="v" cx=".42" cy=".38" r=".85"><stop offset="0" stop-color="#686270"/>'
            '<stop offset="1" stop-color="#3c3742"/></radialGradient></defs><rect width="3840" height="2160" fill="url(#v)"/>'
            + at.format(1626, 786, 0.45, body.format("#8b8594")) + at.format(1640, 800, 0.55, body.format("#2a2630"))
            + at.format(1633, 793, 1, body.format("#57515e")) + "</svg>").encode()


def main():
    share = Path(sys.argv[1]) / "usr/share"
    icons(share / "icons/Enaliarctos")
    cursors(share / "icons/Enaliarctos")
    pictures(share / "themes/Enaliarctos")
    every = {name: body for entries in ICONS.values() for name, (body, _) in entries.items()}
    for name, icon in DOCK.items():
        png(share / f"wlmaker/icons/enaliarctos-{name}-56x56.png", svg(every[icon]), 56)
    png(share / "backgrounds/enaliarctos/slate.png", wallpaper(), 3840, 2160)


if __name__ == "__main__":
    main()
