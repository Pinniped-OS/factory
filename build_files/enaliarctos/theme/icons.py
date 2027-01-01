"""Enaliarctos's icons: shaded grey objects with a touch of garnet, as SVG.

Drawn from scratch on a 64x64 field, lit from the top left. ICONS maps each
picture to the freedesktop names it answers to. What isn't here comes from
the theme's parents.
"""
import math

# Pinniped's garnet for this seal (Pinniped-OS/branding), and greys with a
# little of it in them.
INK, DEEP, SHADE, MID, FACE, LIGHT, PAPER = (
    "#17131a", "#3b353e", "#6b656e", "#8d878f", "#aaa6ac", "#d2cfd4", "#ffffff")
GARNET, WINE, ROSE = "#b45a6e", "#6e2a3c", "#e3a9b4"

DEFS = "".join(
    f'<linearGradient id="{name}" x1="0" y1="0" x2="{x}" y2="{y}">'
    f'<stop offset="0" stop-color="{a}"/><stop offset="1" stop-color="{b}"/></linearGradient>'
    for name, x, y, a, b in [
        ("m", 1, 1, "#e6e3e8", "#8d878f"),   # metal
        ("n", 1, 1, "#8d878f", "#4a434d"),   # metal in shade
        ("t", 0, 1, "#f4f2f5", "#c3bfc6"),   # a lit top
        ("d", 1, 1, "#57505a", "#1f1a22"),   # dark case
        ("p", 1, 1, "#ffffff", "#dcd9de"),   # paper
        ("s", 0, 1, "#3a2530", "#150e13"),   # a screen that is on
        ("g", 1, 1, "#d98394", "#7d3346"),   # garnet
        ("w", 1, 1, "#8f3f54", "#4b1c29"),   # wine
        ("b", 1, 1, "#c9c4cc", "#7a747d"),   # card
    ])


def edge(line, width):
    return f' stroke="{line}" stroke-width="{width}" stroke-linejoin="round"' if line else ""


def poly(points, fill, line=INK, width=1.5):
    return f'<polygon points="{points}" fill="{fill}"{edge(line, width)}/>'


def rect(x, y, w, h, fill, line=INK, r=0, width=1.5):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{fill}"{edge(line, width)}/>'


def disc(x, y, r, fill, line=INK, width=1.5, ry=None):
    return f'<ellipse cx="{x}" cy="{y}" rx="{r}" ry="{ry or r}" fill="{fill}"{edge(line, width)}/>'


def path(d, line=INK, width=2, fill="none"):
    return (f'<path d="{d}" fill="{fill}" stroke="{line}" stroke-width="{width}" '
            'stroke-linecap="round" stroke-linejoin="round"/>')


def shadow(x, y, rx, ry=4):
    return f'<ellipse cx="{x}" cy="{y}" rx="{rx}" ry="{ry}" fill="{INK}" opacity="0.25"/>'


def moved(body, x, y, scale=1):
    return f'<g transform="translate({x} {y}) scale({scale})">{body}</g>'


def turned(body, angle, x=32, y=32):
    return f'<g transform="rotate({angle} {x} {y})">{body}</g>'


def folder(mark="", opened=False):
    """Card, seen a little from above."""
    back = poly("6,18 10,12 26,12 30,18 58,18 58,52 6,52", "url(#n)")
    if opened:
        front = (poly("12,20 52,16 54,40 14,44", "url(#p)", SHADE, 1)
                 + poly("3,54 12,28 62,28 55,54", "url(#m)") + path("M13,30 L59,30", PAPER, 1.5))
    else:
        front = poly("4,24 60,24 57,54 7,54", "url(#m)") + path("M6,26 L58,26", PAPER, 1.5)
    return shadow(33, 55, 28) + back + front + mark


def sheet(body=""):
    return (shadow(34, 58, 22, 3) + poly("14,6 42,6 52,16 52,58 14,58", "url(#p)")
            + poly("42,6 42,16 52,16", LIGHT) + body)


def lines(x0, x1, ys, colour=SHADE, width=2):
    return "".join(path(f"M{x0},{y} L{x1 - (6 if i % 3 == 2 else 0)},{y}", colour, width)
                   for i, y in enumerate(ys))


def cube(cx, cy, r, left="url(#m)"):
    """A box seen from a corner."""
    h = r * 0.5
    return (poly(f"{cx},{cy - r} {cx + r},{cy - h} {cx},{cy} {cx - r},{cy - h}", "url(#t)")
            + poly(f"{cx - r},{cy - h} {cx},{cy} {cx},{cy + r} {cx - r},{cy + h}", left)
            + poly(f"{cx + r},{cy - h} {cx},{cy} {cx},{cy + r} {cx + r},{cy + h}", "url(#n)"))


def screen(inside):
    """A monitor on its foot."""
    return (shadow(32, 57, 22, 4) + poly("24,48 40,48 44,57 20,57", "url(#n)")
            + rect(5, 7, 54, 42, "url(#d)", r=3) + rect(10, 12, 44, 31, "url(#s)", DEEP, width=1) + inside)


def slab(inside=""):
    """A flat box with a front: a drive."""
    return (shadow(32, 50, 28) + poly("12,18 52,18 60,34 4,34", "url(#m)") + rect(4, 34, 56, 15, "url(#n)")
            + disc(53, 41, 2.2, GARNET, INK, 1) + inside)


def gear(x, y, r, teeth=8):
    points = []
    for i in range(teeth * 4):
        a = (i + 0.5) * math.pi / (teeth * 2)
        far = r if (i // 2) % 2 == 0 else r * 0.74
        points.append(f"{x + far * math.cos(a):.1f},{y + far * math.sin(a):.1f}")
    return poly(" ".join(points), "url(#m)") + disc(x, y, r * 0.3, PAPER)


def badge(fill, body):
    return (shadow(32, 58, 20, 3) + disc(32, 32, 25, fill) + path("M14,22 C19,13 27,10 34,10.5", PAPER, 2.5)
            + body)


def speaker(waves):
    cone = poly("8,24 20,24 34,10 34,54 20,40 8,40", "url(#m)", width=2.5)
    arcs = ["M41,25 C45,29 45,35 41,39", "M47,19 C54,27 54,37 47,45", "M53,13 C63,24 63,40 53,51"]
    if waves is None:
        return cone + path("M42,25 L56,39 M56,25 L42,39", GARNET, 5)
    return cone + "".join(path(arc, DEEP, 4.5) for arc in arcs[:waves])


def battery(level, charging=False):
    body = rect(5, 18, 50, 28, "url(#p)", r=2, width=3) + rect(55, 26, 5, 12, INK, None)
    body += rect(9, 22, round(42 * level / 100), 20, "url(#g)" if level <= 30 else "url(#n)", None)
    bolt = poly("33,8 18,35 29,35 25,56 43,27 32,27", "url(#p)", INK, 2.5)
    return body + (bolt if charging else "")


def wifi(bars):
    return "".join(
        rect(6 + 14 * i, 44 - 12 * i, 10, 12 + 12 * i, "url(#d)" if i < bars else LIGHT,
             INK if i < bars else MID, width=2)
        for i in range(4))


def plug(connected=True):
    return ("".join(rect(x, y, 30, 24, "url(#d)", width=2) + rect(x + 4, y + 4, 22, 15, "url(#p)", None)
                    for x, y in ((8, 8), (26, 30)))
            + ("" if connected else path("M8,44 L22,58 M22,44 L8,58", GARNET, 5)))


# Marks that go on a folder's front.
HOUSE = poly("22,42 33,31 44,42", "url(#g)") + rect(25, 41, 16, 10, "url(#p)") + rect(31, 44, 4, 7, WINE, None)
PAGE = rect(25, 30, 15, 20, "url(#p)", width=1) + lines(28, 37, (35, 39, 43), width=1.5)
PICTURE = (rect(21, 31, 24, 18, "url(#p)", width=1) + poly("23,47 30,38 35,43 39,39 43,47", SHADE, None)
           + disc(39, 36, 2.5, GARNET, None))
NOTE = (path("M28,46 L28,33 L40,31 L40,44", INK, 2.5) + disc(25.5, 46, 3, GARNET, INK, 1)
        + disc(37.5, 44, 3, GARNET, INK, 1))
FILM = (rect(21, 32, 24, 17, "url(#d)", width=1) + rect(25, 38, 16, 5, GARNET, None)
        + "".join(rect(23 + 5 * i, y, 3, 2.5, LIGHT, None) for i in range(5) for y in (33.5, 45)))
DOWN = poly("29,31 37,31 37,40 43,40 33,50 23,40 29,40", "url(#g)")
SHARE = (path("M28.5,39.5 L36.5,36.5 M28.5,42.5 L36.5,45.5") + disc(25, 41, 4, "url(#g)", width=1)
         + disc(40, 35, 4, "url(#p)", width=1) + disc(40, 47, 4, "url(#p)", width=1))
STAR = poly("33,30 35.8,37.3 43.5,37.7 37.5,42.6 39.5,50 33,45.8 26.5,50 28.5,42.6 22.5,37.7 30.2,37.3",
            "url(#g)", width=1)
PLUS = path("M33,33 L33,49 M25,41 L41,41", WINE, 5)

# The seal, in profile. This one stands on its feet, as Enaliarctos could.
SEAL = (shadow(33, 54, 26, 4)
        + path("M6,49 C9,42 14,40 19,36 C25,31 29,28 33,22 C36,13 45,9 51,14 C55,17 58,18 60,21 C58,25 52,25 49,26 "
               "C47,33 48,39 50,45 L56,52 L44,52 C38,51 33,50 27,50 L20,54 L10,54 C12,51 11,50 6,49 Z",
               INK, 1.5, "url(#g)")
        + path("M22,40 C28,37 33,31 36,25", ROSE) + disc(50, 18, 1.6, INK, None)
        + path("M45,43 C43,47 42,49 44,52", WINE, 1.5) + path("M54,22 L59,26 M52,23.5 L55,28", DEEP, 1))
GLOBE = (shadow(32, 58, 20, 3) + disc(32, 32, 25, "url(#m)")
         + path("M14,24 C20,16 28,17 30,22 C31,27 24,28 23,33 C22,38 17,36 13,33 Z", WINE, 1, "url(#g)")
         + path("M36,15 C43,12 50,18 53,24 C50,28 44,25 42,29 C39,32 35,27 37,23 Z", WINE, 1, "url(#g)")
         + path("M34,38 C40,35 48,38 47,43 C45,49 40,52 36,54 C33,49 31,43 34,38 Z", WINE, 1, "url(#g)")
         + path("M16,17 C22,11 28,9.5 32,9.5", PAPER))
LENS = (shadow(36, 57, 20, 3) + path("M39,39 L55,55", INK, 9) + path("M40,40 L54.5,54.5", GARNET, 5.5)
        + disc(26, 26, 18, "url(#m)") + disc(26, 26, 13, "#efe9ef", DEEP, 1.2)
        + path("M18,26 C18,21 21,18 26,18", PAPER, 3))
SHACKLE = "M21,30 L21,20 C21,6 43,6 43,20 L43,30"
LOCK = (shadow(32, 57, 20, 3) + path(SHACKLE, INK, 8) + path(SHACKLE, LIGHT, 4)
        + rect(13, 28, 38, 28, "url(#g)", r=2) + disc(32, 39, 4, INK, None)
        + poly("30,40 34,40 35.5,49 28.5,49", INK, None))
PENCIL = turned(rect(28, 6, 9, 36, "url(#g)") + rect(28, 3, 9, 6, "url(#p)") + poly("28,42 37,42 32.5,53", "url(#p)")
                + poly("31,49 34,49 32.5,53", INK, None), 38, 32, 30)
BOOK = (shadow(33, 56, 24, 3) + poly("12,12 46,6 54,12 54,50 20,57 12,51", "url(#w)")
        + poly("16,13 46,8 51,12 20,18", "url(#p)", SHADE, 1) + poly("12,12 20,18 20,57 12,51", "url(#g)")
        + poly("20,18 54,12 54,50 20,57", "url(#g)"))
PRINTER = (shadow(32, 55, 28) + poly("18,6 46,6 46,26 18,26", "url(#p)") + lines(23, 42, (11, 15, 19), width=1.5)
           + poly("10,24 54,24 60,34 4,34", "url(#t)") + rect(4, 34, 56, 18, "url(#n)")
           + rect(14, 41, 36, 4, INK, None) + disc(54, 38, 1.8, GARNET, None))
CALCULATOR = (shadow(33, 58, 20, 3) + rect(12, 5, 40, 53, "url(#d)", r=3) + rect(17, 10, 30, 11, "#d9cfc6", width=1)
              + path("M36,13 L36,18 M40,13 L40,18 M44,13 L44,18", INK, 1.5)
              + "".join(rect(17 + 8 * i, 26 + 8 * j, 6, 5.5, GARNET if i == 3 else LIGHT, None)
                        for i in range(4) for j in range(4)))
KEYBOARD = (shadow(32, 48, 30) + poly("8,20 56,20 62,42 2,42", "url(#m)") + rect(2, 42, 60, 5, "url(#n)")
            + "".join(rect(10.5 + 5 * i - j, 23 + 5 * j, 3.6, 3.4, PAPER, SHADE, width=0.6)
                      for j in range(3) for i in range(9)) + rect(18, 38, 27, 2.6, PAPER, SHADE, width=0.6))
MOUSE = (path("M32,20 C30,8 44,12 46,4", INK, 2.5) + shadow(33, 57, 17, 3) + rect(17, 18, 30, 39, "url(#m)", r=13)
         + path("M17.5,33 L46.5,33 M32,18.5 L32,33", INK, 1.5) + rect(30, 22, 4, 8, GARNET, r=2, width=1))
DISC = (shadow(32, 57, 20, 3) + disc(32, 32, 26, "url(#m)")
        + path("M32,32 L13,15 A26,26 0 0 1 24,7.5 Z", ROSE, 0, ROSE)
        + path("M32,32 L51,49 A26,26 0 0 1 40,56.5 Z", ROSE, 0, ROSE)
        + disc(32, 32, 9, LIGHT, SHADE, 1) + disc(32, 32, 3.5, PAPER))
FLOPPY = (shadow(33, 58, 24, 3) + poly("7,7 53,7 58,12 58,57 7,57", "url(#d)") + rect(18, 7, 28, 16, "url(#m)", width=1)
          + rect(36, 9, 6, 11, INK, None) + rect(14, 30, 36, 27, "url(#p)", width=1)
          + lines(18, 46, (37, 43, 49), GARNET))
CAMERA = (shadow(32, 54, 28) + rect(22, 10, 20, 9, "url(#n)") + rect(5, 17, 54, 35, "url(#d)", r=3)
          + rect(5, 24, 54, 20, "url(#n)", None) + disc(32, 34, 14, "url(#m)") + disc(32, 34, 9, "url(#s)")
          + path("M27,33 C27,30 29,28.5 32,28.5", ROSE) + disc(52, 21.5, 2, GARNET, None))
BIN_FRONT = (poly("14,16 50,16 46,57 18,57", "url(#m)")
             + "".join(path(f"M{21 + 5.5 * i},22 L{22.5 + 4.7 * i},53", DEEP, 1.5) for i in range(5)))
BIN = (shadow(32, 57, 20, 4) + BIN_FRONT + disc(32, 16, 19, "url(#n)", ry=5)
       + disc(32, 16, 15, "url(#d)", DEEP, 1, ry=3.2))
BIN_FULL = (shadow(32, 57, 20, 4) + disc(32, 16, 19, "url(#n)", ry=5)
            + poly("17,18 23,4 35,6 36,18", "url(#p)", SHADE, 1) + poly("33,18 38,5 48,10 46,18", LIGHT, SHADE, 1)
            + poly("22,19 28,9 41,12 42,19", "url(#p)", SHADE, 1) + BIN_FRONT + path("M14,16 L50,16", INK, 3))
SHOPPING = (shadow(32, 57, 22, 3) + path("M22,24 C22,5 42,5 42,24", INK, 4) + poly("10,20 54,20 50,57 14,57", "url(#g)")
            + path("M12,23 L52,23", ROSE) + path("M24,42 L32,34 L40,42 L32,50 Z", PAPER, 3))
MAIL = (shadow(32, 51, 28) + rect(5, 14, 54, 36, "url(#p)") + path("M6,15 L32,37 L58,15", INK, 2, "url(#m)")
        + rect(45, 40, 10, 7, GARNET, None))
CALENDAR = (shadow(33, 57, 24, 3) + rect(9, 10, 46, 46, "url(#p)") + rect(9, 10, 46, 12, "url(#g)")
            + "".join(rect(14 + 8 * i, 27 + 8 * j, 5, 5, WINE if (i, j) == (2, 1) else LIGHT, None)
                      for i in range(5) for j in range(3)) + path("M19,6 L19,14 M45,6 L45,14", INK, 4))
BELL = (shadow(32, 57, 20, 3) + disc(32, 9, 3.5, "url(#n)")
        + path("M10,48 C18,40 14,24 20,16 C24,9 40,9 44,16 C50,24 46,40 54,48 Z", INK, 2, "url(#m)")
        + disc(32, 52, 5, "url(#g)"))
NETWORK = (path("M18,28 L18,38 L46,38 L46,28 M32,38 L32,44", INK, 3)
           + "".join(rect(x, y, 22, 17, "url(#d)") + rect(x + 3, y + 3, 16, 10, "url(#g)", None)
                     for x, y in ((6, 11), (36, 11), (21, 43))))
WARNING = (shadow(32, 58, 26, 3) + poly("32,5 60,56 4,56", "url(#p)", INK, 3) + path("M32,22 L32,38", WINE, 7)
           + disc(32, 48, 4, WINE, None))
PARCEL = (shadow(32, 54, 26) + cube(32, 32, 25, left="url(#b)")
          + poly("15,11.5 23,8.5 48,21 48,33 40,37 40,24", "url(#g)", WINE, 1))
CHEST = (shadow(34, 58, 24, 3) + poly("10,10 42,10 54,4 22,4", "url(#t)") + poly("42,10 54,4 54,50 42,57", "url(#n)")
         + rect(10, 10, 32, 47, "url(#m)")
         + "".join(rect(13, 13 + 15 * i, 26, 12, "url(#b)", width=1) + rect(22, 17 + 15 * i, 8, 3, "url(#g)", width=1)
                   for i in range(3)))
SOUND = sheet(path("M27,44 L27,26 L43,23 L43,40", INK, 3) + disc(23.5, 44, 4, GARNET) + disc(39.5, 40, 4, GARNET))
VIDEO = (shadow(32, 54, 28) + rect(5, 10, 54, 43, "url(#d)")
         + "".join(rect(8 + 8.5 * i, y, 5, 4.5, LIGHT, None) for i in range(6) for y in (13, 45.5))
         + rect(9, 21, 46, 21, "url(#g)", None) + poly("27,25 27,38 39,31.5", PAPER, None))
LANDSCAPE = poly("11,46 25,26 34,37 41,30 53,46", "url(#n)", None) + disc(43, 23, 4, GARNET, None)
FRAMED = shadow(33, 54, 27) + rect(5, 11, 54, 41, "url(#m)") + rect(10, 16, 44, 31, PAPER, SHADE, width=1) + LANDSCAPE
SLIDERS = "".join(path(f"M{18 + 14 * i},18 L{18 + 14 * i},46", INK, 3)
                  + rect(12.5 + 14 * i, y, 11, 7, "url(#g)", width=1.2) for i, y in enumerate((22, 36, 28)))


def panel(inside):
    return (shadow(33, 57, 26, 3) + rect(6, 9, 52, 46, "url(#m)", r=2) + rect(10, 13, 44, 38, FACE, SHADE, width=1)
            + inside)


DESKTOP = (shadow(33, 57, 26, 3) + rect(6, 9, 52, 46, "url(#m)") + rect(10, 13, 44, 38, "url(#d)", None)
           + "".join(rect(43, 14 + 11.5 * i, 10, 10, "url(#g)" if i == 0 else "url(#m)", INK, width=1) for i in range(3))
           + rect(14, 18, 24, 20, PAPER, width=1) + rect(14, 18, 24, 5, INK, None))
SWATCHES = (shadow(33, 54, 26)
            + path("M32,8 C50,8 60,20 58,32 C56,42 47,38 42,40 C36,43 42,51 35,54 C20,57 6,46 6,31 C6,17 18,8 32,8 Z",
                   INK, 1.5, "url(#m)")
            + "".join(disc(x, y, 4.5, c, DEEP, 1) for x, y, c in
                      ((20, 22, GARNET), (33, 16, PAPER), (46, 22, DEEP), (16, 35, WINE), (25, 45, ROSE))))
LIMBS = "M12,27 L32,29 L52,27 M32,29 L32,40 L22,57 M32,40 L42,57"
PERSON = disc(32, 15, 9, "url(#g)") + path(LIMBS, INK, 9) + path(LIMBS, GARNET, 5.5)
DOOR = (shadow(36, 57, 22, 3) + rect(20, 6, 34, 50, "url(#d)") + poly("20,6 42,12 42,61 20,56", "url(#m)")
        + disc(38, 36, 2, INK, None) + poly("3,28 14,28 14,21 27,32 14,43 14,36 3,36", "url(#g)"))
DOOR_IN = (shadow(36, 57, 22, 3) + rect(20, 6, 34, 50, "url(#d)") + poly("54,6 40,12 40,61 54,56", "url(#m)")
           + poly("5,28 20,28 20,21 34,32 20,43 20,36 5,36", "url(#g)"))
QUESTION = path("M24,25 C24,15 41,15 41,25 C41,32 32,32 32,38", PAPER, 5.5) + disc(32, 47, 3.3, PAPER, None)
DICE = (shadow(32, 56, 22, 3) + cube(32, 32, 24)
        + "".join(disc(x, y, 2.6, WINE, None, ry=1.6) for x, y in ((32, 20), (22, 20), (42, 20)))
        + "".join(disc(x, y, 2.6, WINE, None) for x, y in ((20, 36), (45, 36), (41, 44))))

# {context: {name: (picture, [other names])}}
ICONS = {
    "places": {
        "folder": (folder(), ["inode-directory"]),
        "folder-open": (folder(opened=True), ["folder-drag-accept"]),
        "user-home": (folder(HOUSE), ["folder-home", "go-home"]),
        "folder-documents": (folder(PAGE), []),
        "folder-pictures": (folder(PICTURE), []),
        "folder-music": (folder(NOTE), []),
        "folder-videos": (folder(FILM), []),
        "folder-download": (folder(DOWN), ["folder-downloads"]),
        "folder-publicshare": (folder(SHARE), ["folder-remote"]),
        "folder-templates": (folder(STAR), ["user-bookmarks"]),
        "user-desktop": (DESKTOP, ["desktop"]),
        "user-trash": (BIN, []),
        "user-trash-full": (BIN_FULL, []),
        "network-workgroup": (NETWORK, ["network-server"]),
        "pinniped-enaliarctos": (SEAL, ["start-here"]),
    },
    "devices": {
        "computer": (screen(path("M16,20 L30,20 M16,26 L38,26 M16,32 L26,32", ROSE, 2.5)),
                     ["computer-laptop", "video-display"]),
        "drive-harddisk": (slab(path("M9,41 L36,41", INK, 2.5)), ["drive-harddisk-system", "drive-multidisk"]),
        "drive-removable-media": (slab(poly("22,31 32,20 42,31", "url(#g)") + rect(22, 38.5, 22, 5, INK, None)),
                                  ["drive-harddisk-usb", "media-removable"]),
        "media-optical": (DISC, ["drive-optical", "media-optical-cd", "media-optical-dvd"]),
        "media-floppy": (FLOPPY, []),
        "printer": (PRINTER, []),
        "input-keyboard": (KEYBOARD, []),
        "input-mouse": (MOUSE, []),
        "camera-photo": (CAMERA, []),
    },
    "mimetypes": {
        "text-x-generic": (sheet(lines(20, 46, (22, 28, 34, 40, 46, 52))),
                           ["text-plain", "x-office-document", "application-pdf", "text-x-script"]),
        "text-html": (sheet(moved(GLOBE, 17, 22, 0.5)), []),
        "image-x-generic": (sheet(rect(19, 21, 28, 27, PAPER, SHADE, width=1)
                                  + poly("20,47 29,32 35,40 40,35 46,47", "url(#n)", None)
                                  + disc(40, 27, 3.5, GARNET, None)), []),
        "audio-x-generic": (SOUND, []),
        "video-x-generic": (VIDEO, []),
        "package-x-generic": (PARCEL, ["application-x-archive"]),
        "application-x-executable": (cube(32, 32, 26, left="url(#g)"), ["application-x-generic"]),
    },
    "apps": {
        "utilities-terminal": (screen(path("M15,19 L22,25 L15,31", ROSE, 3) + path("M26,32 L36,32", ROSE, 3)),
                               ["org.xfce.terminal", "org.xfce.terminalemulator", "xfce-terminal"]),
        "system-file-manager": (CHEST, ["org.xfce.thunar", "org.xfce.filemanager", "Thunar"]),
        "web-browser": (GLOBE, ["org.xfce.webbrowser", "internet-web-browser"]),
        "accessories-text-editor": (sheet(lines(20, 46, (22, 28, 34, 40))) + PENCIL, ["org.xfce.mousepad"]),
        "accessories-calculator": (CALCULATOR, ["galculator"]),
        "preferences-system": (panel(SLIDERS), ["org.xfce.settings.manager", "preferences-desktop"]),
        "preferences-desktop-display": (screen(gear(32, 27.5, 12)),
                                        ["org.xfce.settings.display", "preferences-desktop-theme",
                                         "org.xfce.settings.appearance", "wdisplays"]),
        "preferences-desktop-wallpaper": (FRAMED, ["org.xfce.xfdesktop"]),
        "system-search": (LENS, ["org.xfce.appfinder", "edit-find"]),
        "help-browser": (badge("url(#g)", QUESTION), ["system-help", "help-contents"]),
        "utilities-system-monitor": (screen(path("M12,37 L20,37 L25,20 L32,40 L37,28 L41,34 L52,34", ROSE, 2.5)),
                                     ["org.xfce.taskmanager"]),
        "multimedia-photo-viewer": (FRAMED, ["org.xfce.ristretto"]),
        "applets-screenshooter": (CAMERA, ["org.xfce.screenshooter"]),
        "system-software-install": (SHOPPING, ["io.github.kolunmi.Bazaar"]),
        "preferences-system-network": (NETWORK, ["nm-device-wired-settings", "nm-connection-editor"]),
        "preferences-desktop-keyboard": (KEYBOARD, ["org.xfce.settings.keyboard"]),
        "preferences-desktop-peripherals": (MOUSE, ["org.xfce.settings.mouse", "input-mouse-settings"]),
        "preferences-color": (SWATCHES, ["org.xfce.settings.color"]),
        "preferences-desktop-accessibility": (PERSON, ["org.xfce.settings.accessibility"]),
        "preferences-desktop-default-applications": (
            cube(20, 42, 15) + cube(44, 42, 15) + cube(32, 20, 15, left="url(#g)"),
            ["org.xfce.settings.default-applications"]),
        "org.xfce.settings.editor": (panel(lines(15, 47, (20, 26, 32, 38, 44))), []),
        "multimedia-volume-control": (speaker(2), ["org.pulseaudio.pavucontrol"]),
        "internet-mail": (MAIL, ["org.xfce.mailreader", "mail-client"]),
        "office-calendar": (CALENDAR, ["x-office-calendar"]),
        "document-viewer": (BOOK, ["atril", "evince"]),
        "application-default-icon": (cube(32, 32, 26, left="url(#g)"), []),
    },
    "categories": {
        "applications-accessories": (CALCULATOR, ["applications-utilities"]),
        "applications-graphics": (FRAMED, []),
        "applications-internet": (GLOBE, []),
        "applications-multimedia": (VIDEO, []),
        "applications-office": (sheet(lines(20, 46, (22, 28, 34, 40, 46, 52))), []),
        "applications-development": (screen(path("M15,19 L22,25 L15,31 M26,32 L36,32", ROSE, 3)), []),
        "applications-system": (panel(SLIDERS), ["preferences-other"]),
        "applications-games": (DICE, []),
        "applications-other": (cube(32, 32, 26, left="url(#g)"), []),
    },
    "actions": {
        "system-run": (cube(32, 32, 26, left="url(#g)"), []),
        "system-shutdown": (badge("url(#g)", path("M24,22 C14,30 18,46 32,46 C46,46 50,30 40,22 M32,15 L32,31", PAPER, 5)),
                            ["xfsm-shutdown"]),
        "system-log-out": (DOOR, ["xfsm-logout", "application-exit"]),
        "system-users": (DOOR_IN, ["org.xfce.session", "xfce4-session"]),
        "system-lock-screen": (LOCK, ["xfsm-lock"]),
        "system-suspend": (badge("url(#d)", path("M38,15 C25,17 20,31 27,40 C33,48 44,46 48,40 C38,41 30,29 38,15 Z",
                                                 PAPER, 1, "url(#p)")),
                           ["xfsm-suspend", "system-hibernate", "xfsm-hibernate"]),
        "system-reboot": (badge("url(#n)", path("M45,26 C40,16 24,16 19,27 C15,38 24,47 33,46 C39,45.5 43,42 45,37", PAPER, 5)
                                + poly("50,14 50,31 35,27", PAPER, None)), ["xfsm-reboot"]),
        "document-save": (FLOPPY, []),
        "folder-new": (folder(PLUS), []),
    },
    "status": {
        "dialog-information": (badge("url(#n)", disc(32, 19, 4, PAPER, None)
                                     + path("M28,28 L32,28 L32,46 M26,46 L38,46", PAPER, 5)), []),
        "dialog-question": (badge("url(#n)", QUESTION), []),
        "dialog-warning": (WARNING, []),
        "dialog-error": (badge("url(#g)", path("M23,23 L41,41 M41,23 L23,41", PAPER, 6.5)), []),
        "dialog-password": (LOCK, []),
        "audio-volume-high": (speaker(3), []),
        "audio-volume-medium": (speaker(2), []),
        "audio-volume-low": (speaker(1), []),
        "audio-volume-muted": (speaker(None), []),
        "network-wired": (plug(), ["network-idle", "network-transmit-receive"]),
        "network-offline": (plug(False), ["network-wired-disconnected"]),
        "network-wireless-signal-excellent": (wifi(4), ["network-wireless", "network-wireless-connected"]),
        "network-wireless-signal-good": (wifi(3), []),
        "network-wireless-signal-ok": (wifi(2), []),
        "network-wireless-signal-weak": (wifi(1), []),
        "network-wireless-signal-none": (wifi(0), ["network-wireless-offline"]),
        "battery-full": (battery(100), ["battery"]),
        "battery-good": (battery(70), []),
        "battery-low": (battery(30), []),
        "battery-caution": (battery(12), ["battery-empty"]),
        "battery-full-charging": (battery(100, True), ["battery-full-charged"]),
        "battery-good-charging": (battery(70, True), []),
        "battery-low-charging": (battery(30, True), ["battery-caution-charging"]),
        "notification-new": (BELL, ["org.xfce.notification", "notifications", "xfce4-notifyd"]),
    },
}


def svg(body):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 64 64">'
            f"<defs>{DEFS}</defs>{body}</svg>\n").encode()
