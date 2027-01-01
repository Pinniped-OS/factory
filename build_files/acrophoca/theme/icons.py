"""Acrophoca's icons: small pictures of ordinary things, drawn from scratch.

Every function returns a 32x32 Canvas; a 16x16 one is drawn by hand where
halving the big one doesn't read. ICONS maps each to the freedesktop icon
names it answers to. What isn't here comes from the theme's parents.
"""
from pixels import Canvas


def sheet(c, x0, y0, x1, y1, fold=6, fill="W"):
    """A sheet of paper with a folded corner."""
    c.poly([(x0, y0), (x1 - fold, y0), (x1, y0 + fold), (x1, y1), (x0, y1)], fill, "K")
    c.poly([(x1 - fold, y0), (x1, y0 + fold), (x1 - fold, y0 + fold)], "F", "K")
    c.line(x0 + 1, y1 - 1, x1 - 1, y1 - 1, "S")
    c.line(x1 - 1, y0 + fold + 1, x1 - 1, y1 - 1, "S")


def folder(opened=False):
    c = Canvas(32)
    c.poly([(2, 9), (4, 6), (12, 6), (14, 9), (28, 9), (28, 26), (2, 26)], "G", "K")
    if opened:
        c.rect(5, 11, 25, 20, "W", "S")
        c.poly([(2, 27), (7, 14), (31, 14), (27, 27)], "E", "K")
        c.line(8, 15, 29, 15, "M")
        c.line(8, 15, 4, 25, "M")
    else:
        c.rect(2, 11, 29, 27, "E", "K")
        c.line(3, 12, 28, 12, "M")
        c.line(3, 12, 3, 26, "M")
        c.line(4, 26, 28, 26, "G")
        c.line(28, 13, 28, 26, "G")
    return c


def folder16(opened=False):
    c = Canvas(16)
    c.poly([(1, 4), (2, 3), (6, 3), (7, 4), (14, 4), (14, 13), (1, 13)], "G", "K")
    c.rect(1, 6, 14, 13, "E", "K")
    c.line(2, 7, 13, 7, "M")
    c.line(2, 7, 2, 12, "M")
    return c


def on_folder(draw):
    def icon():
        c = folder()
        draw(c)
        return c
    return icon


def home_mark(c):
    c.poly([(10, 21), (15, 15), (16, 15), (21, 21)], "W", "K")
    c.rect(12, 20, 19, 25, "W", "K")
    c.rect(15, 22, 16, 25, "B")


def page_mark(c):
    sheet(c, 12, 14, 20, 25, 3)
    for y in (18, 20, 22):
        c.line(14, y, 18, y, "S")


def picture_mark(c):
    c.rect(9, 15, 22, 25, "C", "K")
    c.poly([(10, 24), (14, 19), (17, 22), (19, 20), (21, 24)], "T")
    c.rect(18, 17, 19, 18, "O")


def note_mark(c):
    c.line(13, 15, 13, 23, "K")
    c.line(19, 14, 19, 22, "K")
    c.rect(13, 14, 19, 15, "K")
    c.disc(12, 23, 1.5, "K")
    c.disc(18, 22, 1.5, "K")


def film_mark(c):
    c.rect(9, 15, 22, 25, "A", "K")
    for x in range(10, 22, 3):
        c.rect(x, 16, x + 1, 17, "W")
        c.rect(x, 23, x + 1, 24, "W")
    c.rect(10, 19, 21, 21, "C")


def down_mark(c):
    c.poly([(13, 14), (18, 14), (18, 19), (22, 19), (16, 25), (15, 25), (9, 19), (13, 19)], "O", "K")


def share_mark(c):
    for x, y in ((11, 20), (20, 16), (20, 24)):
        c.line(11, 20, x, y, "K")
    for x, y in ((11, 20), (20, 16), (20, 24)):
        c.disc(x, y, 2, "O", "K")


def star_mark(c):
    c.poly([(15, 14), (17, 18), (22, 18), (18, 21), (20, 25), (15, 23), (11, 25), (13, 21), (9, 18), (14, 18)], "O", "K")


def computer():
    c = Canvas(32)
    c.raised(4, 2, 27, 20)
    c.rect(7, 5, 24, 17, "A", "K")
    c.line(7, 18, 24, 18, "S")
    c.line(9, 7, 13, 7, "E")
    c.line(9, 9, 17, 9, "E")
    c.dot(9, 11, "O")
    c.rect(24, 19, 25, 19, "E")
    c.raised(2, 21, 29, 28)
    c.rect(17, 24, 26, 25, "K")
    c.rect(5, 24, 6, 25, "E")
    c.line(3, 29, 28, 29, "D")
    return c


def computer16():
    c = Canvas(16)
    c.raised(2, 1, 13, 10)
    c.rect(4, 3, 11, 8, "A", "K")
    c.line(5, 5, 7, 5, "E")
    c.raised(1, 11, 14, 14)
    c.line(9, 13, 12, 13, "K")
    return c


def network():
    c = Canvas(32)
    small = Canvas(16)
    small.raised(0, 0, 15, 10)
    small.rect(2, 2, 13, 8, "A", "K")
    small.line(4, 4, 7, 4, "E")
    small.raised(0, 11, 15, 14)
    c.line(8, 15, 8, 26, "K")
    c.line(8, 26, 15, 26, "K")
    c.line(9, 15, 9, 25, "O")
    c.line(9, 25, 15, 25, "O")
    c.paste(small, 1, 1)
    c.paste(small, 15, 15)
    return c


def drive(kind="disk"):
    c = Canvas(32)
    c.poly([(5, 11), (26, 11), (30, 18), (1, 18)], "L", "K")
    c.raised(1, 18, 30, 26)
    c.rect(24, 21, 26, 22, "E", None)
    c.line(4, 22, 17, 22, "K")
    c.line(4, 23, 17, 23, "W")
    if kind == "usb":
        c.poly([(13, 2), (18, 2), (18, 6), (21, 6), (16, 11), (15, 11), (10, 6), (13, 6)], "O", "K")
    return c


def disc_icon():
    c = Canvas(32)
    c.disc(15.5, 15.5, 13, "C", "K")
    c.poly([(15, 15), (21, 3), (27, 9)], "W")
    c.poly([(15, 15), (4, 22), (9, 27)], "W")
    c.poly([(16, 16), (26, 21), (21, 27)], "M")
    c.disc(15.5, 15.5, 4.5, "L", "S")
    c.disc(15.5, 15.5, 2, "S", "K")
    return c


def floppy():
    c = Canvas(32)
    c.poly([(3, 3), (26, 3), (28, 5), (28, 28), (3, 28)], "T", "K")
    c.rect(9, 3, 22, 12, "F", "K")
    c.rect(17, 5, 20, 10, "A")
    c.rect(7, 16, 24, 28, "W", "K")
    for y in (19, 22, 25):
        c.line(10, y, 21, y, "S")
    return c


def floppy16():
    c = Canvas(16)
    c.rect(1, 1, 14, 14, "T", "K")
    c.dot(14, 1, ".")
    c.rect(4, 1, 11, 6, "F", "K")
    c.rect(9, 3, 9, 4, "A")
    c.rect(4, 8, 11, 14, "W", "K")
    c.line(6, 10, 9, 10, "S")
    c.line(6, 12, 9, 12, "S")
    return c


def trash(full=False):
    c = Canvas(32)
    if full:
        sheet(c, 9, 1, 17, 10, 3)
        c.poly([(15, 9), (20, 2), (25, 6), (23, 10)], "Y", "K")
    c.poly([(6, 9), (25, 9), (23, 29), (8, 29)], "F", "K")
    for x in (10, 13, 16, 19, 22):
        c.line(x, 12, x + (x < 16) - (x > 16), 27, "S")
        c.line(x - 1, 12, x - 1 + (x < 16) - (x > 16), 27, "W")
    c.rect(4, 7, 27, 10, "L", "K")
    if not full:
        c.rect(12, 4, 19, 7, None, "K")
    return c


def terminal():
    c = Canvas(32)
    c.raised(2, 4, 29, 27)
    c.rect(4, 6, 27, 8, "T")
    c.rect(4, 10, 27, 25, "A", "K")
    c.line(7, 13, 10, 16, "W")
    c.line(10, 16, 7, 19, "W")
    c.line(8, 13, 11, 16, "W")
    c.line(11, 16, 8, 19, "W")
    c.rect(13, 19, 18, 20, "E")
    return c


def text_page(lines=True):
    c = Canvas(32)
    sheet(c, 6, 2, 25, 29)
    if lines:
        for y in range(11, 27, 3):
            c.line(9, y, 22 if y % 2 else 19, y, "D")
        c.line(9, 8, 15, 8, "D")
    return c


def editor():
    c = Canvas(32)
    c.rect(4, 4, 23, 29, "W", "K")
    for x in range(6, 23, 3):
        c.rect(x, 2, x + 1, 5, "S", None)
        c.dot(x, 2, "K")
    for y in range(9, 27, 3):
        c.line(7, y, 20, y, "C")
    c.poly([(26, 7), (30, 11), (17, 24), (13, 20)], "O", "K")
    c.poly([(13, 20), (17, 24), (11, 26)], "Y", "K")
    c.poly([(25, 8), (28, 5), (31, 9), (29, 12)], "R", "K")
    return c


def picture():
    c = Canvas(32)
    sheet(c, 4, 2, 27, 29)
    c.rect(7, 10, 24, 25, "C", "K")
    c.disc(20, 14, 2, "O")
    c.poly([(8, 24), (13, 16), (18, 22), (20, 20), (23, 24)], "T")
    c.line(8, 24, 23, 24, "G")
    return c


def sound():
    c = text_page(False)
    c.rect(12, 11, 20, 13, "K")
    c.line(12, 11, 12, 23, "K")
    c.line(20, 11, 20, 21, "K")
    c.disc(11, 23, 2, "K")
    c.disc(19, 21, 2, "K")
    return c


def video():
    c = Canvas(32)
    c.rect(3, 6, 28, 26, "A", "K")
    for x in range(5, 28, 4):
        c.rect(x, 8, x + 1, 9, "W")
        c.rect(x, 23, x + 1, 24, "W")
    c.rect(6, 11, 25, 21, "C", "K")
    c.poly([(13, 12), (20, 16), (13, 20)], "O", "K")
    return c


def package():
    c = Canvas(32)
    c.poly([(2, 10), (16, 4), (30, 10), (16, 16)], "Y", "K")
    c.poly([(2, 10), (16, 16), (16, 29), (2, 23)], "O", "K")
    c.poly([(16, 16), (30, 10), (30, 23), (16, 29)], "B", "K")
    c.poly([(8, 7), (22, 13), (25, 12), (11, 6)], "L", "K")
    return c


def program():
    c = Canvas(32)
    c.raised(2, 5, 29, 26)
    c.rect(4, 7, 27, 10, "T")
    for x in (21, 25):
        c.rect(x, 8, x + 1, 9, "F")
    c.rect(4, 12, 27, 24, "W", "S")
    return c


def program16():
    c = Canvas(16)
    c.raised(1, 2, 14, 13)
    c.rect(2, 3, 13, 5, "T")
    c.dot(12, 4, "W")
    c.dot(10, 4, "W")
    c.rect(3, 7, 12, 11, "W", "S")
    return c


def globe():
    c = Canvas(32)
    c.disc(15.5, 15.5, 13, "P", "K")
    c.poly([(7, 7), (13, 5), (17, 8), (14, 12), (10, 13), (9, 17), (5, 14)], "E")
    c.poly([(11, 18), (16, 18), (18, 21), (14, 27), (12, 24)], "E")
    c.poly([(20, 9), (25, 9), (27, 14), (27, 19), (23, 21), (20, 17), (22, 13)], "E")
    c.line(8, 6, 11, 4, "W")
    return c


def files():
    """A file cabinet: the file manager."""
    c = Canvas(32)
    c.raised(5, 2, 26, 29)
    for y in (4, 12, 20):
        c.raised(7, y, 24, y + 7, "L")
        c.rect(13, y + 3, 18, y + 4, "S", None)
        c.line(13, y + 4, 18, y + 4, "K")
    return c


def calculator():
    c = Canvas(32)
    c.raised(5, 2, 26, 29)
    c.rect(8, 5, 23, 10, "M", "K")
    c.line(19, 7, 19, 8, "K")
    c.line(21, 7, 21, 8, "K")
    for j, y in enumerate((13, 17, 21, 25)):
        for i, x in enumerate((8, 12, 16, 20)):
            c.rect(x, y, x + 2, y + 2, "O" if i == 3 else "W", "D")
            c.dot(x + 1, y + 1, "O" if i == 3 else "W")
    return c


def settings():
    """A panel of switches and a dial."""
    c = Canvas(32)
    c.raised(2, 4, 29, 27)
    for x, up in ((6, True), (12, False)):
        c.rect(x, 8, x + 3, 22, "K")
        y = 9 if up else 16
        c.rect(x, y, x + 3, y + 5, "O" if up else "E", "K")
    c.disc(22, 14, 5, "L", "K")
    c.line(22, 14, 25, 11, "R")
    c.line(19, 22, 26, 22, "S")
    c.line(19, 23, 26, 23, "W")
    return c


def display_settings():
    c = computer()
    for i, colour in enumerate("RYEP"):
        c.rect(8 + 4 * i, 6, 11 + 4 * i, 16, colour)
    return c


def keyboard():
    c = Canvas(32)
    c.poly([(3, 10), (28, 10), (31, 24), (0, 24)], "F", "K")
    for j, y in enumerate((12, 15, 18)):
        for x in range(4 - j, 27 + j, 4):
            c.rect(x, y, x + 2, y + 1, "W", None)
            c.line(x, y + 2, x + 2, y + 2, "S")
    c.rect(9, 21, 22, 22, "W", None)
    return c


def mouse():
    c = Canvas(32)
    c.line(16, 1, 16, 8, "K")
    c.disc(16, 20, 10, "F", "K")
    c.rect(7, 12, 25, 19, "L", "K")
    c.line(16, 12, 16, 19, "K")
    c.line(8, 13, 15, 13, "W")
    c.line(17, 13, 24, 13, "W")
    return c


def search():
    c = Canvas(32)
    c.line(18, 18, 28, 28, "K")
    for d in (0, 1, 2):
        c.line(18 + d, 20 - d, 27 + d, 29 - d, "B" if d == 1 else "K")
    c.disc(12, 12, 9, "S", "K")
    c.disc(12, 12, 7, "C", "K")
    c.line(8, 10, 10, 8, "W")
    c.line(8, 11, 11, 8, "W")
    return c


def help_book():
    c = Canvas(32)
    c.poly([(5, 4), (22, 4), (26, 7), (26, 28), (8, 28), (5, 25)], "T", "K")
    c.poly([(5, 25), (8, 28), (26, 28), (23, 25)], "W", "K")
    c.stamp("""
..YYYY..
.YY..YY.
.....YY.
....YY..
...YY...
...YY...
........
...YY...
...YY...
""", 10, 8)
    return c


def printer():
    c = Canvas(32)
    c.rect(8, 2, 23, 13, "W", "K")
    for y in (5, 8):
        c.line(11, y, 20, y, "S")
    c.raised(2, 12, 29, 22)
    c.rect(24, 15, 26, 16, "E")
    c.rect(7, 20, 24, 29, "W", "K")
    for y in (23, 26):
        c.line(10, y, 21, y, "S")
    return c


def power():
    c = Canvas(32)
    c.raised(3, 3, 28, 28)
    c.disc(15.5, 16.5, 8, "R")
    c.disc(15.5, 16.5, 5, "F")
    c.rect(12, 7, 19, 13, "F")
    c.rect(14, 7, 17, 16, "R")
    return c


def door():
    c = Canvas(32)
    c.rect(9, 2, 26, 29, "A", "K")
    c.poly([(9, 2), (20, 6), (20, 31), (9, 29)], "N", "K")
    c.disc(17, 18, 1, "Y", "K")
    c.poly([(1, 13), (7, 13), (7, 9), (14, 16), (7, 23), (7, 19), (1, 19)], "O", "K")
    return c


def padlock():
    c = Canvas(32)
    c.disc(15.5, 11, 8, "S", "K")
    c.disc(15.5, 11, 5, ".", "K")
    c.disc(15.5, 11, 4, None, None)
    for y in range(7, 14):
        for x in range(12, 20):
            c.dot(x, y, ".")
    c.rect(6, 14, 25, 28, "O", "K")
    c.line(7, 15, 24, 15, "Y")
    c.line(7, 15, 7, 27, "Y")
    c.disc(15.5, 19, 1.5, "K")
    c.rect(15, 20, 16, 24, "K")
    return c


def moon():
    c = Canvas(32)
    c.disc(15, 16, 12, "Y", "K")
    for y in range(32):
        for x in range(32):
            if (x - 21) ** 2 + (y - 12) ** 2 <= 100:
                c.dot(x, y, ".")
            elif (x - 21) ** 2 + (y - 12) ** 2 <= 124 and c.get(x, y) != ".":
                c.dot(x, y, "K")
    return c


def restart():
    c = Canvas(32)
    c.disc(15.5, 16, 12, "G", "K")
    c.disc(15.5, 16, 7, "F", "K")
    for y in range(7, 25):
        for x in range(9, 24):
            if (x - 15.5) ** 2 + (y - 16) ** 2 <= 42:
                c.dot(x, y, ".")
    c.rect(17, 2, 28, 12, ".")
    c.poly([(16, 1), (16, 14), (25, 8)], "G", "K")
    return c


def seal_sprite():
    """Acrophoca, the long-necked seal: the desktop's own mark, 16x16."""
    c = Canvas(16)
    c.stamp("""
................
....KKKK........
...KEEEEK.......
..KEEKEEEK......
.KMEEEEEEK......
.KKKKEEEEK......
....KEEEK.......
....KEEEK.......
....KMEEK.......
...KMEEEEKK.....
...KMEEEEEEKK..K
..KKMMEEEEEEEKKK
.KGKMMMEEEEEEEGK
.KGGKMMMMEEEEKKK
..KKKKKKKKKKKK.K
................
""")
    return c


def seal():
    return seal_sprite().double()


def shop():
    """The app store: a shopping bag."""
    c = Canvas(32)
    c.disc(15.5, 10, 6, ".", "K")
    c.rect(4, 10, 27, 29, "O", "K")
    c.line(5, 11, 26, 11, "Y")
    c.line(5, 11, 5, 28, "Y")
    c.line(26, 12, 26, 28, "B")
    c.paste(seal_sprite(), 8, 13)
    return c


def info():
    c = Canvas(32)
    c.disc(15.5, 15.5, 13, "P", "K")
    c.line(8, 6, 11, 4, "C")
    c.rect(14, 7, 17, 10, "W")
    c.rect(14, 13, 17, 24, "W")
    return c


def question():
    c = Canvas(32)
    c.disc(15.5, 15.5, 13, "G", "K")
    c.line(8, 6, 11, 4, "M")
    c.stamp("""
..WWWWWW..
.WWWWWWWW.
WWWW..WWWW
WWW....WWW
......WWWW
.....WWWW.
....WWWW..
....WWW...
....WWW...
..........
..........
....WWW...
....WWW...
....WWW...
""", 11, 8)
    return c


def warning():
    c = Canvas(32)
    c.poly([(15, 2), (16, 2), (30, 28), (1, 28)], "O", "K")
    c.line(15, 4, 3, 27, "Y")
    c.rect(14, 10, 17, 19, "K")
    c.rect(14, 22, 17, 25, "K")
    return c


def error():
    c = Canvas(32)
    c.disc(15.5, 15.5, 13, "R", "K")
    for d in (-1, 0, 1):
        c.line(10 + d, 10, 21 + d, 21, "W")
        c.line(21 + d, 10, 10 + d, 21, "W")
    return c


def desktop():
    c = Canvas(32)
    c.rect(2, 3, 29, 28, "D", "K")
    c.raised(2, 23, 29, 28)
    c.rect(4, 25, 9, 26, "E")
    c.rect(5, 6, 9, 10, "Y", "K")
    c.rect(5, 14, 9, 18, "E", "K")
    c.raised(13, 7, 26, 18)
    c.rect(14, 8, 25, 10, "T")
    return c


def chart():
    """The task manager: a meter with a falling and rising line."""
    c = Canvas(32)
    c.raised(2, 4, 29, 27)
    c.rect(4, 6, 27, 25, "A", "K")
    for x in range(8, 27, 4):
        c.line(x, 7, x, 24, "T")
    for y in range(10, 25, 4):
        c.line(5, y, 26, y, "T")
    points = [(5, 20), (9, 18), (12, 11), (15, 21), (19, 15), (22, 17), (26, 9)]
    for a, b in zip(points, points[1:]):
        c.line(*a, *b, "E")
    return c


def camera():
    c = Canvas(32)
    c.raised(2, 9, 29, 26)
    c.raised(10, 5, 21, 10)
    c.disc(15.5, 17.5, 6.5, "S", "K")
    c.disc(15.5, 17.5, 4, "C", "K")
    c.rect(13, 15, 14, 16, "W")
    c.rect(24, 12, 26, 13, "O")
    return c


def speaker(waves):
    c = Canvas(16)
    c.poly([(1, 5), (3, 5), (7, 1), (7, 14), (3, 10), (1, 10)], "F", "K")
    c.line(4, 5, 4, 10, "K")
    if waves is None:
        c.line(10, 5, 14, 9, "R")
        c.line(14, 5, 10, 9, "R")
        return c
    if waves > 0:
        c.line(9, 6, 9, 9, "K")
    if waves > 1:
        c.line(11, 4, 11, 11, "K")
    if waves > 2:
        c.line(13, 2, 13, 13, "K")
    return c


def battery(level, charging=False):
    c = Canvas(16)
    c.rect(1, 4, 13, 11, "W", "K")
    c.rect(14, 6, 14, 9, "K")
    colour = "R" if level < 20 else "O" if level < 40 else "G"
    width = round(level / 10)
    if width:
        c.rect(2, 5, 1 + width + (level >= 100), 10, colour)
    if charging:
        c.stamp("""
....KK..
...KYK..
..KYYKKK
.KYYYYYK
KKKYYYK.
..KYYK..
..KYK...
..KK....
""", 4, 4)
    return c


def wifi(bars):
    c = Canvas(16)
    for i in range(4):
        x, top = 1 + 4 * i, 11 - 3 * i
        c.rect(x, top, x + 2, 14, "G" if i < bars else "L", "K" if i < bars else "S")
    return c


def wired(connected=True):
    c = Canvas(16)
    c.raised(0, 0, 9, 7)
    c.rect(2, 2, 7, 5, "E" if connected else "D")
    c.raised(6, 7, 15, 14)
    c.rect(8, 9, 13, 12, "E" if connected else "D")
    if not connected:
        c.line(1, 10, 5, 14, "R")
        c.line(5, 10, 1, 14, "R")
    return c


def bell():
    c = Canvas(16)
    c.poly([(7, 1), (8, 1), (11, 4), (12, 10), (14, 12), (1, 12), (3, 10), (4, 4)], "O", "K")
    c.line(5, 5, 4, 10, "Y")
    c.rect(6, 13, 9, 14, "K")
    return c


def task_bar():
    c = Canvas(32)
    c.raised(1, 11, 30, 21)
    c.paste(seal_sprite().half(), 3, 12)
    c.raised(13, 13, 19, 19, "L")
    c.raised(20, 13, 26, 19)
    c.rect(28, 14, 28, 18, "S")
    return c


def swatches():
    """Strips of colour, fanned out: color profiles."""
    c = Canvas(32)
    for i, colour in enumerate("RYEP"):
        x = 2 + 6 * i
        c.poly([(x, 4 + i), (x + 9, 4 + i), (x + 9, 27 - i), (x, 27 - i)], "W", "K")
        c.rect(x + 2, 6 + i, x + 7, 18 - i, colour, "K")
    return c


def big_battery():
    c = Canvas(32)
    c.rect(12, 2, 19, 5, "F", "K")
    c.raised(7, 5, 24, 29)
    c.rect(9, 7, 22, 16, "D", "K")
    c.rect(9, 17, 22, 27, "E", "K")
    c.line(10, 18, 10, 26, "M")
    c.poly([(17, 9), (12, 19), (15, 19), (13, 26), (20, 15), (16, 15)], "O", "K")
    return c


def person():
    """Arms and legs wide: accessibility."""
    c = Canvas(32)
    c.disc(15.5, 15.5, 14, "P", "K")
    c.disc(15.5, 7.5, 2.5, "W")
    c.rect(6, 11, 25, 13, "W")
    c.rect(13, 11, 18, 19, "W")
    for d in range(3):
        c.line(13 + d, 19, 10 + d, 26, "W")
        c.line(18 - d, 19, 21 - d, 26, "W")
    return c


def program_group():
    c = Canvas(32)
    for x, y, icon in ((1, 1, globe), (17, 1, editor), (1, 17, files), (17, 17, terminal)):
        c.raised(x - 1, y - 1, x + 14, y + 14)
        small = icon().half()
        for j in range(2, 14):
            for i in range(2, 14):
                if small.px[j + 1][i + 1] != ".":
                    c.dot(x - 1 + i, y - 1 + j, small.px[j + 1][i + 1])
    return c


def log_in():
    c = door()
    for y in range(8, 25):
        for x in range(0, 15):
            if c.px[y][x] in "OK" and x < 15:
                c.dot(x, y, ".")
    c.line(9, 2, 9, 29, "K")
    for y in range(8, 25):
        for x in range(10, 15):
            c.dot(x, y, "N")
    c.poly([(1, 13), (7, 13), (7, 9), (14, 16), (7, 23), (7, 19), (1, 19)], "E", "K")
    return c


def value_list():
    c = text_page(False)
    for y in range(9, 27, 5):
        c.rect(9, y, 12, y + 2, "O", "K")
        c.line(15, y + 1, 22, y + 1, "D")
    return c


def envelope():
    c = Canvas(32)
    c.rect(2, 7, 29, 25, "W", "K")
    c.line(3, 24, 28, 24, "S")
    c.line(3, 8, 15, 18, "K")
    c.line(28, 8, 16, 18, "K")
    c.line(3, 24, 11, 15, "S")
    c.line(28, 24, 20, 15, "S")
    return c


def calendar():
    c = Canvas(32)
    c.rect(3, 5, 28, 28, "W", "K")
    c.rect(3, 5, 28, 11, "R", "K")
    for x in (8, 22):
        c.rect(x, 2, x + 1, 7, "S", "K")
    for y in (14, 18, 22):
        for x in range(6, 26, 4):
            c.rect(x, y, x + 2, y + 2, "O" if (x, y) == (14, 18) else "F")
    return c


def book():
    c = Canvas(32)
    c.poly([(5, 4), (22, 4), (26, 7), (26, 28), (8, 28), (5, 25)], "R", "K")
    c.poly([(5, 25), (8, 28), (26, 28), (23, 25)], "W", "K")
    c.rect(10, 9, 19, 13, "Y", "K")
    return c


# directory: {context: {icon: (big, small, [names])}}. A missing small one is
# the big one halved; a missing big one means the icon is only drawn at 16.
ICONS = {
    "places": {
        "folder": (folder, folder16, ["inode-directory", "folder-publicshare-open"]),
        "folder-open": (lambda: folder(True), None, ["folder-drag-accept"]),
        "user-home": (on_folder(home_mark), None, ["folder-home", "go-home"]),
        "folder-documents": (on_folder(page_mark), None, []),
        "folder-pictures": (on_folder(picture_mark), None, []),
        "folder-music": (on_folder(note_mark), None, []),
        "folder-videos": (on_folder(film_mark), None, []),
        "folder-download": (on_folder(down_mark), None, ["folder-downloads"]),
        "folder-publicshare": (on_folder(share_mark), None, ["folder-remote"]),
        "folder-templates": (on_folder(star_mark), None, ["user-bookmarks"]),
        "user-desktop": (desktop, None, ["desktop"]),
        "user-trash": (trash, None, []),
        "user-trash-full": (lambda: trash(True), None, []),
        "network-workgroup": (network, None, ["network-server"]),
        "pinniped-acrophoca": (seal, seal_sprite, ["start-here", "xfce4-panel-menu", "org.xfce.panel.applicationsmenu"]),
    },
    "devices": {
        "computer": (computer, computer16, ["computer-laptop", "video-display"]),
        "drive-harddisk": (drive, None, ["drive-harddisk-system", "drive-multidisk"]),
        "drive-removable-media": (lambda: drive("usb"), None, ["drive-harddisk-usb", "media-removable"]),
        "media-optical": (disc_icon, None, ["drive-optical", "media-optical-cd", "media-optical-dvd"]),
        "media-floppy": (floppy, floppy16, []),
        "printer": (printer, None, []),
        "input-keyboard": (keyboard, None, []),
        "input-mouse": (mouse, None, []),
        "camera-photo": (camera, None, []),
    },
    "mimetypes": {
        "text-x-generic": (text_page, None, ["text-plain", "x-office-document", "application-pdf", "text-x-script"]),
        "text-html": (globe, None, []),
        "image-x-generic": (picture, None, []),
        "audio-x-generic": (sound, None, []),
        "video-x-generic": (video, None, []),
        "package-x-generic": (package, None, ["application-x-archive"]),
        "application-x-executable": (program, program16, ["application-x-generic"]),
    },
    "apps": {
        "utilities-terminal": (terminal, None, ["org.xfce.terminal", "org.xfce.terminalemulator", "xfce-terminal"]),
        "system-file-manager": (files, None, ["org.xfce.thunar", "org.xfce.filemanager", "Thunar"]),
        "web-browser": (globe, None, ["org.xfce.webbrowser", "internet-web-browser"]),
        "accessories-text-editor": (editor, None, ["org.xfce.mousepad"]),
        "accessories-calculator": (calculator, None, ["galculator"]),
        "preferences-system": (settings, None, ["org.xfce.settings.manager", "preferences-desktop"]),
        "preferences-desktop-display": (display_settings, None, ["org.xfce.settings.display", "preferences-desktop-wallpaper", "org.xfce.xfdesktop", "preferences-desktop-theme", "org.xfce.settings.appearance"]),
        "preferences-desktop-keyboard": (keyboard, None, ["org.xfce.settings.keyboard"]),
        "preferences-desktop-peripherals": (mouse, None, ["org.xfce.settings.mouse", "input-mouse-settings"]),
        "system-search": (search, None, ["org.xfce.appfinder", "edit-find"]),
        "help-browser": (help_book, None, ["system-help", "help-contents"]),
        "utilities-system-monitor": (chart, None, ["org.xfce.taskmanager"]),
        "multimedia-photo-viewer": (picture, None, ["org.xfce.ristretto"]),
        "applets-screenshooter": (camera, None, ["org.xfce.screenshooter"]),
        "system-software-install": (shop, None, ["io.github.kolunmi.Bazaar"]),
        "preferences-system-network": (network, None, ["nm-device-wired-settings"]),
        "org.xfce.panel": (task_bar, None, ["xfce4-panel", "preferences-desktop-panel"]),
        "preferences-color": (swatches, None, ["org.xfce.settings.color"]),
        "org.xfce.powermanager": (big_battery, None, ["xfce4-power-manager-settings", "xfce4-battery", "org.xfce.powermanager.settings"]),
        "preferences-desktop-accessibility": (person, None, ["org.xfce.settings.accessibility"]),
        "preferences-desktop-default-applications": (program_group, None, ["org.xfce.settings.default-applications"]),
        "org.xfce.session": (log_in, None, ["xfce4-session"]),
        "org.xfce.settings.editor": (value_list, None, []),
        "internet-mail": (envelope, None, ["org.xfce.mailreader", "mail-client"]),
        "office-calendar": (calendar, None, ["x-office-calendar"]),
        "document-viewer": (book, None, ["atril", "evince"]),
        "xfwm4-default": (program, program16, ["application-default-icon"]),
    },
    "categories": {
        "applications-accessories": (calculator, None, ["applications-utilities"]),
        "applications-graphics": (picture, None, []),
        "applications-internet": (globe, None, []),
        "applications-multimedia": (video, None, []),
        "applications-office": (text_page, None, []),
        "applications-development": (terminal, None, []),
        "applications-system": (settings, None, ["preferences-other"]),
        "applications-games": (on_folder(star_mark), None, []),
        "applications-other": (program, program16, []),
    },
    "actions": {
        "system-run": (program, program16, []),
        "system-shutdown": (power, None, ["xfsm-shutdown"]),
        "system-log-out": (door, None, ["xfsm-logout", "application-exit"]),
        "system-lock-screen": (padlock, None, ["xfsm-lock"]),
        "system-suspend": (moon, None, ["xfsm-suspend", "system-hibernate", "xfsm-hibernate"]),
        "system-reboot": (restart, None, ["xfsm-reboot"]),
        "document-save": (floppy, floppy16, []),
        "folder-new": (on_folder(star_mark), None, []),
    },
    "status": {
        "dialog-information": (info, None, []),
        "dialog-question": (question, None, []),
        "dialog-warning": (warning, None, []),
        "dialog-error": (error, None, []),
        "dialog-password": (padlock, None, []),
        "audio-volume-high": (None, lambda: speaker(3), []),
        "audio-volume-medium": (None, lambda: speaker(2), []),
        "audio-volume-low": (None, lambda: speaker(1), []),
        "audio-volume-muted": (None, lambda: speaker(None), []),
        "network-wired": (None, wired, ["network-idle", "network-transmit-receive"]),
        "network-offline": (None, lambda: wired(False), ["network-wired-disconnected"]),
        "network-wireless-signal-excellent": (None, lambda: wifi(4), ["network-wireless", "network-wireless-connected"]),
        "network-wireless-signal-good": (None, lambda: wifi(3), []),
        "network-wireless-signal-ok": (None, lambda: wifi(2), []),
        "network-wireless-signal-weak": (None, lambda: wifi(1), []),
        "network-wireless-signal-none": (None, lambda: wifi(0), ["network-wireless-offline"]),
        "battery-full": (None, lambda: battery(100), ["battery"]),
        "battery-good": (None, lambda: battery(70), []),
        "battery-low": (None, lambda: battery(30), []),
        "battery-caution": (None, lambda: battery(10), ["battery-empty"]),
        "battery-full-charging": (None, lambda: battery(100, True), ["battery-full-charged"]),
        "battery-good-charging": (None, lambda: battery(70, True), []),
        "battery-low-charging": (None, lambda: battery(30, True), ["battery-caution-charging"]),
        "notification-new": (None, bell, ["org.xfce.notification", "notifications", "xfce4-notifyd"]),
    },
}
