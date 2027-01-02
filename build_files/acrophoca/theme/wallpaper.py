"""Acrophoca's wallpaper: quiet water over beds of rock, with fossils in them.

480x270 pixels, written at a whole-number scale, in eleven colours.
"""
from math import cos, pi, sin

from pixels import PALETTE, Canvas

# The wallpaper's own colours: Pinniped's sea, and the shale the seal's badge
# is set in, darkened so that white labels read on all of it.
WATER = {"0": (0x2A, 0x5A, 0x63), "1": (0x25, 0x52, 0x5B), "2": (0x1F, 0x49, 0x52)}
ROCK = {"3": (0x6A, 0x66, 0x50), "4": (0x5E, 0x5A, 0x46), "5": (0x52, 0x4E, 0x3D),
        "6": (0x46, 0x43, 0x35), "7": (0x3A, 0x38, 0x2D), "8": (0x82, 0x7D, 0x66), "9": (0xA6, 0xA0, 0x86)}
# A 4x4 ordered dither.
DITHER = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
FISH = """
........99..........
.9....999999999.....
.99..9...9..9..99...
..999999999999999.9.
.99..9...9..9..99...
.9....999999999.....
........99..........
"""


def shell(c, cx, cy, size, ink, back):
    """An ammonite: a spiral with ribs."""
    c.disc(cx, cy, size, back, ink)
    steps = size * 40
    for i in range(steps):
        t = i / steps * 5 * pi
        r = size * (0.12 + 0.88 * t / (5 * pi))
        c.dot(round(cx + r * cos(t)), round(cy + r * sin(t)), ink)
    for i in range(14):
        a = i * 2 * pi / 14
        for r in range(round(size * 0.72), size):
            c.dot(round(cx + r * cos(a)), round(cy + r * sin(a)), ink)


def wave(x, seed):
    return 4 * sin(x / 61 + seed) + 3 * sin(x / 29 + 2.3 * seed) + 1.5 * sin(x / 11 + seed * 5)


def wallpaper():
    for name, rgb in (WATER | ROCK).items():
        PALETTE[name] = (*rgb, 255)
    c = Canvas(480, 270)
    beds = [(188, "3"), (204, "4"), (212, "5"), (230, "4"), (239, "6"), (254, "7")]
    for x in range(480):
        tops = [round(y + wave(x, i * 1.7 + 0.5)) for i, (y, _) in enumerate(beds)]
        for y in range(270):
            level = DITHER[y % 4][x % 4] / 16
            if y < tops[0]:
                # Darker with depth, in two dithered steps.
                depth = y / 94
                c.dot(x, y, str(min(2, int(depth + level))))
                continue
            bed = max(i for i, top in enumerate(tops) if y >= top)
            colour = beds[bed][1]
            if y == tops[bed]:
                colour = "8" if bed == 0 else "7"
            elif y - tops[bed] < 4 and level < 0.25:
                colour = "7" if bed else "8"
            elif (x * 7 + y * 13) % 97 == 0:
                colour = "6"
            c.dot(x, y, colour)
    shell(c, 392, 222, 11, "8", "5")
    shell(c, 84, 243, 7, "8", "6")
    shell(c, 260, 205, 4, "8", "4")
    c.stamp(FISH.replace("9", "8"), 168, 220)
    return c
