"""Screenshots from QEMU's screendump (PPM): compare regions, write PNG."""
import struct
import zlib


def read_ppm(path):
    with open(path, "rb") as f:
        data = f.read()
    parts = data.split(None, 4)
    assert parts[0] == b"P6", "not a P6 PPM"
    width, height = int(parts[1]), int(parts[2])
    start = len(data) - width * height * 3
    return width, height, data[start:]


def region_diff(a, b, top, bottom):
    """Fraction of pixels that differ between two shots in rows top..bottom (0..1)."""
    wa, ha, pa = read_ppm(a)
    wb, hb, pb = read_ppm(b)
    if (wa, ha) != (wb, hb):
        return 1.0
    y0, y1 = int(ha * top), int(ha * bottom)
    diff = 0
    for y in range(y0, y1):
        ra = pa[y * wa * 3:(y + 1) * wa * 3]
        rb = pb[y * wa * 3:(y + 1) * wa * 3]
        if ra != rb:
            for x in range(wa):
                if ra[x * 3:x * 3 + 3] != rb[x * 3:x * 3 + 3]:
                    diff += 1
    return diff / ((y1 - y0) * wa)


def lit_fraction(path, top, bottom):
    """Fraction of pixels in the rows that aren't black."""
    w, h, px = read_ppm(path)
    y0, y1 = int(h * top), int(h * bottom)
    lit = sum(1 for y in range(y0, y1) for x in range(w)
              if px[(y * w + x) * 3:(y * w + x) * 3 + 3] != b"\0\0\0")
    return lit / ((y1 - y0) * w)


def write_png(ppm, png):
    w, h, px = read_ppm(ppm)
    raw = b"".join(b"\0" + px[y * w * 3:(y + 1) * w * 3] for y in range(h))

    def chunk(kind, body):
        c = struct.pack(">I", len(body)) + kind + body
        return c + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)

    with open(png, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))
