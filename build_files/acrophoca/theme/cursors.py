"""Acrophoca's mouse pointers, drawn from scratch on a 24-pixel grid."""
from pixels import Canvas

ARROW = """
KK..........
KWK.........
KWWK........
KWWWK.......
KWWWWK......
KWWWWWK.....
KWWWWWWK....
KWWWWWWWK...
KWWWWWWWWK..
KWWWWWWWWWK.
KWWWWWKKKKKK
KWWKWWK.....
KWK.KWWK....
KK..KWWK....
K....KWWK...
.....KWWK...
......KK....
"""
# A seal's flipper, pointing: for links and anything to press.
HAND = """
.....KK.........
....KWWK........
....KWWK........
....KWWK........
....KWWKKK......
....KWWKWWKKK...
....KWWKWWKWWKK.
.KK.KWWKWWKWWKWK
KWWKKWWWWWWWWKWK
KWWWKWWWWWWWWWWK
.KWWKWWWWWWWWWWK
..KWWWWWWWWWWWWK
..KWWWWWWWWWWWWK
...KWWWWWWWWWWK.
...KWWWWWWWWWWK.
....KWWWWWWWWK..
....KWWWWWWWWK..
....KKKKKKKKKK..
"""
BEAM = """
KKK.KKK
KWWKWWK
KKKWKKK
..KWK..
..KWK..
..KWK..
..KWK..
..KWK..
..KWK..
..KWK..
..KWK..
..KWK..
..KWK..
KKKWKKK
KWWKWWK
KKK.KKK
"""
SPREAD = """
.......K.......
......KWK......
.....KWWWK.....
....KWWWWWK....
....KKKWKKK....
......KWK......
......KWK......
......KWK......
......KWK......
......KWK......
......KWK......
....KKKWKKK....
....KWWWWWK....
.....KWWWK.....
......KWK......
.......K.......
"""
DIAGONAL = """
KKKKKKKK........
KWWWWWK.........
KWWWWK..........
KWWWK...........
KWWWWK..........
KWKKWWK.........
KK..KWWK........
K....KWWK.......
.......KWWK....K
........KWWK..KK
.........KWWKKWK
..........KWWWWK
...........KWWWK
..........KWWWWK
.........KWWWWWK
........KKKKKKKK
"""
# A ball in the water, going round: wait. Eight frames.
WAIT = 8


def picture(text, size=24, x=0, y=0):
    c = Canvas(size)
    c.stamp(text, x, y)
    return c


def still(text, hx, hy, x=0, y=0):
    return [(picture(text, x=x, y=y), hx + x, hy + y, 0)]


def cross():
    c = Canvas(24)
    for d in (-1, 1):
        c.line(11 + d, 3, 11 + d, 19, "W")
        c.line(3, 11 + d, 19, 11 + d, "W")
    c.line(11, 3, 11, 19, "K")
    c.line(3, 11, 19, 11, "K")
    return [(c, 11, 11, 0)]


def move():
    c = Canvas(24)
    c.line(11, 4, 11, 18, "W")
    c.line(4, 11, 18, 11, "W")
    for i in range(4):
        c.line(11 - i, 2 + i, 11 + i, 2 + i, "W")
        c.line(11 - i, 20 - i, 11 + i, 20 - i, "W")
        c.line(2 + i, 11 - i, 2 + i, 11 + i, "W")
        c.line(20 - i, 11 - i, 20 - i, 11 + i, "W")
    return [(c.outline(), 11, 11, 0)]


def no():
    c = Canvas(24)
    c.disc(11, 11, 9, "R", "K")
    c.disc(11, 11, 6, ".", "K")
    for y in range(24):
        for x in range(24):
            if (x - 11) ** 2 + (y - 11) ** 2 < 29:
                c.dot(x, y, ".")
    for d in (-1, 0, 1):
        c.line(6 + d, 6, 16 + d, 16, "R")
    return [(c, 11, 11, 0)]


def ball(frame, size=24, r=8):
    """A beach ball with four quarters, turned a bit for each frame."""
    c = Canvas(size)
    mid = r + 1
    c.disc(mid, mid, r, "W", "K")
    steps = [(4, 0), (4, 2), (3, 3), (2, 4), (0, 4), (-2, 4), (-3, 3), (-4, 2)]
    ax, ay = steps[frame % 8]
    for y in range(size):
        for x in range(size):
            if c.px[y][x] == "W":
                dx, dy = x - mid, y - mid
                if (dx * ax + dy * ay > 0) == (dx * -ay + dy * ax > 0):
                    c.dot(x, y, "O")
    return c


def wait():
    return [(ball(i), 9, 9, 120) for i in range(WAIT)]


def busy():
    frames = []
    for i in range(WAIT):
        c = picture(ARROW)
        c.paste(ball(i, 11, 4), 12, 9)
        frames.append((c, 0, 0, 120))
    return frames


def helps():
    c = picture(ARROW)
    c.stamp("""
.KKKK..
KPPPPK.
KPKKPPK
.K.KPPK
..KPPK.
..KPK..
...K...
..KPK..
...K...
""", 13, 2)
    return [(c, 0, 0, 0)]


def side(turns, flip=False, text=SPREAD):
    c = picture(text, 16)
    if flip:
        c = c.flip()
    for _ in range(turns):
        c = c.turn()
    big = Canvas(24)
    big.paste(c, 3, 3)
    return [(big, 10, 10, 0)]


# name: (frames, [other names toolkits and older programs ask for])
CURSORS = {
    "default": (lambda: still(ARROW, 0, 0), ["left_ptr", "arrow", "top_left_arrow", "dnd-none"]),
    "pointer": (lambda: still(HAND, 5, 0), ["hand", "hand1", "hand2", "pointing_hand", "grab", "openhand"]),
    "text": (lambda: still(BEAM, 3, 8, 6, 2), ["xterm", "ibeam", "vertical-text"]),
    "crosshair": (cross, ["cross", "tcross", "cell", "plus", "color-picker"]),
    "move": (move, ["fleur", "all-scroll", "grabbing", "closedhand", "size_all", "dnd-move"]),
    "not-allowed": (no, ["no-drop", "forbidden", "crossed_circle", "circle", "dnd-no-drop"]),
    "wait": (wait, ["watch"]),
    "progress": (busy, ["left_ptr_watch", "half-busy"]),
    "help": (helps, ["question_arrow", "whats_this", "context-menu", "copy", "alias", "dnd-copy", "dnd-link"]),
    "ns-resize": (lambda: side(0), ["n-resize", "s-resize", "row-resize", "sb_v_double_arrow", "top_side", "bottom_side", "size_ver", "split_v"]),
    "ew-resize": (lambda: side(1), ["e-resize", "w-resize", "col-resize", "sb_h_double_arrow", "left_side", "right_side", "size_hor", "split_h"]),
    "nwse-resize": (lambda: side(0, text=DIAGONAL), ["nw-resize", "se-resize", "top_left_corner", "bottom_right_corner", "size_fdiag"]),
    "nesw-resize": (lambda: side(0, True, DIAGONAL), ["ne-resize", "sw-resize", "top_right_corner", "bottom_left_corner", "size_bdiag"]),
}
