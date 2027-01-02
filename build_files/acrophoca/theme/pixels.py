"""Pixel drawing for Acrophoca's icons and cursors, with the standard library only.

Pictures are drawn on a small grid with a fixed palette and written as PNG or
as Xcursor files, at whole-number scales, so the image build needs no drawing
program and the sources stay readable in a diff.
"""
import struct
import zlib

# Pinniped's own colours (Pinniped-OS/branding, tokens/), plus the beige of
# the desktop's buttons and its two shades.
PALETTE = {
    ".": (0, 0, 0, 0),
    "K": (0x14, 0x1C, 0x1C, 255),  # ink
    "W": (0xFF, 0xFF, 0xFF, 255),
    "F": (0xD6, 0xD1, 0xBD, 255),  # face: beige case
    "L": (0xED, 0xE9, 0xDA, 255),  # light
    "S": (0x8F, 0x8A, 0x72, 255),  # shadow
    "D": (0x54, 0x51, 0x42, 255),  # deep shadow
    "A": (0x0C, 0x2A, 0x30, 255),  # kelp night
    "T": (0x1F, 0x6B, 0x62, 255),  # deep kelp
    "G": (0x2F, 0x8F, 0x83, 255),  # sea green
    "E": (0x6F, 0xC3, 0xB5, 255),  # kelp
    "M": (0xC4, 0xEA, 0xE2, 255),  # pale kelp
    "O": (0xF2, 0xA5, 0x41, 255),  # lantern
    "Y": (0xF9, 0xD9, 0x8A, 255),  # pale lantern
    "B": (0xB5, 0x68, 0x0A, 255),  # deep amber
    "R": (0xC4, 0x43, 0x3A, 255),  # coral red
    "P": (0x4C, 0x7F, 0xE0, 255),  # blue
    "C": (0xA6, 0xDC, 0xF2, 255),  # sky
    "N": (0xB0, 0x89, 0x68, 255),  # brown
}


class Canvas:
    """A grid of palette letters. Coordinates outside it are ignored."""

    def __init__(self, width, height=None):
        self.w, self.h = width, height or width
        self.px = [["."] * self.w for _ in range(self.h)]

    def dot(self, x, y, c):
        if 0 <= x < self.w and 0 <= y < self.h:
            self.px[y][x] = c

    def get(self, x, y):
        return self.px[y][x] if 0 <= x < self.w and 0 <= y < self.h else "."

    def rect(self, x0, y0, x1, y1, fill=None, line=None):
        """Both corners are inside the rectangle."""
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                edge = x in (x0, x1) or y in (y0, y1)
                if edge and line:
                    self.dot(x, y, line)
                elif fill:
                    self.dot(x, y, fill)

    def raised(self, x0, y0, x1, y1, fill="F", hi="W", lo="S", line="K"):
        self.rect(x0, y0, x1, y1, fill, line)
        self.line(x0 + 1, y0 + 1, x1 - 1, y0 + 1, hi)
        self.line(x0 + 1, y0 + 1, x0 + 1, y1 - 1, hi)
        self.line(x0 + 1, y1 - 1, x1 - 1, y1 - 1, lo)
        self.line(x1 - 1, y0 + 1, x1 - 1, y1 - 1, lo)

    def line(self, x0, y0, x1, y1, c):
        dx, dy = abs(x1 - x0), -abs(y1 - y0)
        sx, sy = (1 if x0 < x1 else -1), (1 if y0 < y1 else -1)
        err = dx + dy
        while True:
            self.dot(x0, y0, c)
            if (x0, y0) == (x1, y1):
                return
            e2 = 2 * err
            if e2 >= dy:
                err += dy
                x0 += sx
            if e2 <= dx:
                err += dx
                y0 += sy

    def poly(self, points, fill=None, line=None):
        if fill:
            for y in range(self.h):
                xs = []
                for (x0, y0), (x1, y1) in zip(points, points[1:] + points[:1]):
                    if (y0 <= y < y1) or (y1 <= y < y0):
                        xs.append(x0 + (y - y0) * (x1 - x0) / (y1 - y0))
                xs.sort()
                for a, b in zip(xs[::2], xs[1::2]):
                    for x in range(round(a), round(b) + 1):
                        self.dot(x, y, fill)
        if line:
            for (x0, y0), (x1, y1) in zip(points, points[1:] + points[:1]):
                self.line(x0, y0, x1, y1, line)

    def disc(self, cx, cy, r, fill=None, line=None):
        """Centre and radius may be halves, for an even number of pixels."""
        inside = {(x, y) for y in range(self.h) for x in range(self.w)
                  if (x - cx) ** 2 + (y - cy) ** 2 <= (r + 0.2) ** 2}
        for x, y in inside:
            edge = any(n not in inside for n in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)))
            if edge and line:
                self.dot(x, y, line)
            elif fill:
                self.dot(x, y, fill)

    def stamp(self, text, x0=0, y0=0):
        """Draw rows of palette letters; spaces and dots stay as they are."""
        for y, row in enumerate(text.strip("\n").split("\n")):
            for x, c in enumerate(row):
                if c not in " .":
                    self.dot(x0 + x, y0 + y, c)

    def paste(self, other, x0, y0):
        for y in range(other.h):
            for x in range(other.w):
                if other.px[y][x] != ".":
                    self.dot(x0 + x, y0 + y, other.px[y][x])

    def flip(self):
        new = Canvas(self.w, self.h)
        new.px = [row[::-1] for row in self.px]
        return new

    def turn(self):
        """A quarter turn clockwise."""
        new = Canvas(self.h, self.w)
        new.px = [list(row) for row in zip(*self.px[::-1])]
        return new

    def outline(self, c="K"):
        """A one-pixel line around what is drawn."""
        new = Canvas(self.w, self.h)
        for y in range(self.h):
            for x in range(self.w):
                near = (self.get(x - 1, y), self.get(x + 1, y), self.get(x, y - 1), self.get(x, y + 1))
                new.px[y][x] = self.px[y][x] if self.px[y][x] != "." else (
                    c if any(n != "." for n in near) else ".")
        return new

    def half(self):
        """Half the size: each 2x2 block becomes its most telling colour."""
        new = Canvas(self.w // 2, self.h // 2)
        for y in range(new.h):
            for x in range(new.w):
                block = [self.px[2 * y + j][2 * x + i] for j in (0, 1) for i in (0, 1)]
                solid = [c for c in block if c != "."]
                if len(solid) >= 2:
                    new.px[y][x] = max(solid, key=lambda c: (solid.count(c), c == "K"))
        return new

    def double(self):
        new = Canvas(self.w * 2, self.h * 2)
        new.px = [[c for c in row for _ in (0, 1)] for row in self.px for _ in (0, 1)]
        return new

    def rgba(self, scale=1, colours=None):
        palette = PALETTE | (colours or {})
        rows = []
        for row in self.px:
            line = b"".join(bytes(palette[c]) * scale for c in row)
            rows += [line] * scale
        return rows

    def png(self, scale=1, colours=None):
        rows = self.rgba(scale, colours)

        def chunk(kind, data):
            body = kind + data
            return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

        head = struct.pack(">IIBBBBB", self.w * scale, self.h * scale, 8, 6, 0, 0, 0)
        return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head)
                + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + r for r in rows), 9))
                + chunk(b"IEND", b""))


def xcursor(frames, scales=(1, 2, 3)):
    """An Xcursor file. frames: [(canvas, hot_x, hot_y, delay in ms)]."""
    images = []
    for scale in scales:
        for canvas, hx, hy, delay in frames:
            pixels = b"".join(
                struct.pack("<I", (a << 24) | (r << 16) | (g << 8) | b)
                for row in canvas.rgba(scale)
                for r, g, b, a in struct.iter_unpack("BBBB", row))
            size = 24 * scale  # the nominal size the theme is asked for
            head = struct.pack("<9I", 36, 0xFFFD0002, size, 1, canvas.w * scale,
                               canvas.h * scale, hx * scale, hy * scale, delay)
            images.append((size, head + pixels))
    toc_end = 16 + 12 * len(images)
    out = struct.pack("<4sIII", b"Xcur", 16, 0x10000, len(images))
    offset, toc, body = toc_end, b"", b""
    for size, data in images:
        toc += struct.pack("<III", 0xFFFD0002, size, offset)
        body += data
        offset += len(data)
    return out + toc + body
