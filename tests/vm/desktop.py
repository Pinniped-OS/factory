#!/usr/bin/env python3
"""Drive a running QEMU's screen and keyboard over QMP, for boot.sh's desktop
checks.

    desktop.py SOCKET shot FILE.png    save the screen, print "WxH COLOURS"
    desktop.py SOCKET type TEXT        type letters, digits, spaces and -
    desktop.py SOCKET key KEY[-KEY...] press keys together: ret, alt-f4

COLOURS is how many different colours a grid of the screen's pixels has: a
text console has a handful, a drawn desktop many more (tests/debian/screen.py,
which this shares its QMP and picture reading with).
"""
import struct
import sys
import tempfile
import time
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "debian"))
import screen  # noqa: E402


def png(width, height, pixels):
    """An 8-bit RGB PNG from a PPM's pixels."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    row = width * 3
    lines = b"".join(b"\0" + pixels[i:i + row] for i in range(0, row * height, row))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(lines, 9)) + chunk(b"IEND", b""))


def qcodes(text):
    """QEMU's names for the keys that type text on a US keyboard."""
    for letter in text:
        if letter.isascii() and letter.isalnum():
            yield (["shift"] if letter.isupper() else []) + [letter.lower()]
        elif letter in " -":
            yield [{" ": "spc", "-": "minus"}[letter]]
        else:
            raise ValueError(f"can't type {letter!r}")


def press(sock, keys):
    screen.qmp(sock, "send-key", {"keys": [{"type": "qcode", "data": k} for k in keys]})
    time.sleep(0.15)  # send-key holds the keys for 0.1 s and returns at once


def main(argv):
    if len(argv) != 4:
        sys.exit(__doc__)
    sock, command, value = argv[1:]
    if command == "shot":
        with tempfile.TemporaryDirectory() as tmp:
            frame = Path(tmp) / "frame.ppm"
            screen.qmp(sock, "screendump", {"filename": str(frame)})
            width, height, pixels = screen.read_ppm(frame.read_bytes())
        Path(value).write_bytes(png(width, height, pixels))
        print(f"{width}x{height} {screen.sampled_colours(width, height, pixels)}")
    elif command == "type":
        for keys in qcodes(value):
            press(sock, keys)
    elif command == "key":
        press(sock, value.split("-"))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
