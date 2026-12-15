#!/usr/bin/env python3
"""Look at screenshots the droidc gate takes (tests/droidc-gate.sh).

The gate captures the host compositor with `grim -t ppm`, which is raw RGB, so
this needs nothing beyond the standard library.

  frame.py stats FILE.ppm [MAX_DOMINANT]
      Prints JSON: size, the share of the commonest colour, how many colours
      there are, mean and spread of brightness. Exits 1 when the frame looks
      blank: one colour almost everywhere, or hardly any colours. A crashed
      GNOME Shell ("Oh no! Something has gone wrong"), a black bridge window
      and a compositor showing nothing all look like that. An app's own
      window passes MAX_DOMINANT 1 so only the colour count decides: an
      empty document is nearly all white and still a working window.

  frame.py diff BEFORE.ppm AFTER.ppm [MIN]
      Prints JSON with the share of pixels that changed. Exits 1 when less
      than MIN (default 0.03) changed: a window that opened must show.

  frame.py png FILE.ppm OUT.png
      Writes the frame as a PNG, for the uploaded artifact.

  frame.py ascii FILE.ppm [COLUMNS]
      Prints the frame as a coarse grid of brightness characters, so a log
      shows roughly what was on screen when the artifact can't be opened.

Pixels are sampled on a grid (every STEP-th row and column), which is plenty
for these questions and keeps a phone-sized frame fast.
"""

import json
import struct
import sys
import zlib

STEP = 3
# A frame is blank when one colour covers more than this share of it...
MAX_DOMINANT = 0.99
# ...or it has fewer distinct colours (5 bits per channel) than this.
MIN_COLOURS = 16


def read_ppm(path):
    with open(path, "rb") as f:
        data = f.read()
    # P6\n<w> <h>\n<max>\n<rgb...>, with comments allowed between fields.
    fields, pos = [], 0
    while len(fields) < 4:
        while data[pos : pos + 1].isspace():
            pos += 1
        if data[pos : pos + 1] == b"#":
            pos = data.index(b"\n", pos) + 1
            continue
        end = pos
        while not data[end : end + 1].isspace():
            end += 1
        fields.append(data[pos:end])
        pos = end
    pos += 1  # the single whitespace byte before the raster
    if fields[0] != b"P6" or int(fields[3]) != 255:
        sys.exit(f"{path}: not an 8-bit P6 PPM")
    w, h = int(fields[1]), int(fields[2])
    raster = data[pos : pos + w * h * 3]
    if len(raster) != w * h * 3:
        sys.exit(f"{path}: truncated ({len(raster)} of {w * h * 3} bytes)")
    return w, h, raster


def samples(w, h, raster):
    for y in range(0, h, STEP):
        row = y * w * 3
        for x in range(0, w, STEP):
            i = row + x * 3
            yield raster[i], raster[i + 1], raster[i + 2]


def stats(path, max_dominant=MAX_DOMINANT):
    w, h, raster = read_ppm(path)
    counts = {}
    n = 0
    total = 0.0
    total_sq = 0.0
    for r, g, b in samples(w, h, raster):
        key = (r >> 3, g >> 3, b >> 3)
        counts[key] = counts.get(key, 0) + 1
        lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        total += lum
        total_sq += lum * lum
        n += 1
    mean = total / n
    spread = max(total_sq / n - mean * mean, 0.0) ** 0.5
    dominant = max(counts.values()) / n
    out = {
        "file": path,
        "width": w,
        "height": h,
        "dominant": round(dominant, 4),
        "colours": len(counts),
        "mean": round(mean, 1),
        "spread": round(spread, 1),
    }
    out["blank"] = dominant > max_dominant or len(counts) < MIN_COLOURS
    return out


def diff(before, after, minimum):
    wa, ha, a = read_ppm(before)
    wb, hb, b = read_ppm(after)
    # The view can move by a pixel or two between shots: compare the overlap.
    w, h = min(wa, wb), min(ha, hb)
    changed = n = 0
    for y in range(0, h, STEP):
        ra, rb = y * wa * 3, y * wb * 3
        for x in range(0, w, STEP):
            i, j = ra + x * 3, rb + x * 3
            d = abs(a[i] - b[j]) + abs(a[i + 1] - b[j + 1]) + abs(a[i + 2] - b[j + 2])
            changed += d > 48
            n += 1
    share = changed / n
    return {"before": before, "after": after, "changed": round(share, 4), "min": minimum, "ok": share >= minimum}


def png(src, dst):
    w, h, raster = read_ppm(src)
    rows = b"".join(b"\x00" + raster[y * w * 3 : (y + 1) * w * 3] for y in range(h))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    with open(dst, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(rows, 6)))
        f.write(chunk(b"IEND", b""))


def ascii_art(path, columns=36):
    w, h, raster = read_ppm(path)
    ramp = " .:-=+*#%@"
    cell = max(w // columns, 1)
    rows = []
    for top in range(0, h - cell + 1, cell * 2):  # characters are about twice as tall as wide
        line = []
        for left in range(0, w - cell + 1, cell):
            total = n = 0
            for y in range(top, min(top + cell * 2, h), 4):
                row = y * w * 3
                for x in range(left, left + cell, 4):
                    i = row + x * 3
                    total += 0.2126 * raster[i] + 0.7152 * raster[i + 1] + 0.0722 * raster[i + 2]
                    n += 1
            line.append(ramp[min(int(total / n / 256 * len(ramp)), len(ramp) - 1)])
        rows.append("|" + "".join(line) + "|")
    return "\n".join(rows)


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "stats":
        out = stats(sys.argv[2], float(sys.argv[3]) if len(sys.argv) > 3 else MAX_DOMINANT)
        print(json.dumps(out))
        sys.exit(1 if out["blank"] else 0)
    if len(sys.argv) >= 4 and sys.argv[1] == "diff":
        minimum = float(sys.argv[4]) if len(sys.argv) > 4 else 0.03
        out = diff(sys.argv[2], sys.argv[3], minimum)
        print(json.dumps(out))
        sys.exit(0 if out["ok"] else 1)
    if len(sys.argv) in (3, 4) and sys.argv[1] == "ascii":
        print(ascii_art(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 36))
        return
    if len(sys.argv) == 4 and sys.argv[1] == "png":
        png(sys.argv[2], sys.argv[3])
        return
    sys.exit(__doc__)


if __name__ == "__main__":
    main()
