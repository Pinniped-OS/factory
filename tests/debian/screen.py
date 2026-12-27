#!/usr/bin/env python3
"""Ask a running QEMU for its screen and say how much is drawn on it.

    screen.py QMP_SOCKET FRAME.ppm

Sends `screendump` over QMP, then prints the frame's size and how many
different colours a grid of its pixels has. A text console has a handful; a
login screen has many. boot-test.sh uses it to tell that a graphical image's
login screen drew, not just that its service started (factory#179).
"""
import json
import socket
import sys


def qmp(sock_path, command, arguments, timeout=30):
    """Run one QMP command and return its "return" value."""
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        s.connect(sock_path)
        f = s.makefile("rw", encoding="utf-8", newline="\n")

        def reply():
            while True:
                line = f.readline()
                if not line:
                    raise RuntimeError("QEMU closed the QMP socket")
                msg = json.loads(line)
                if "event" in msg or "QMP" in msg:
                    continue
                if "error" in msg:
                    raise RuntimeError(f"QMP: {msg['error'].get('desc', msg['error'])}")
                return msg.get("return")

        for cmd in ({"execute": "qmp_capabilities"}, {"execute": command, "arguments": arguments}):
            f.write(json.dumps(cmd) + "\n")
            f.flush()
            result = reply()
        return result


def read_ppm(data):
    """Parse a binary PPM (P6, 8 bits a channel): (width, height, pixels)."""
    fields, pos = [], 0
    while len(fields) < 4:
        while pos < len(data) and data[pos:pos + 1].isspace():
            pos += 1
        if data[pos:pos + 1] == b"#":
            while pos < len(data) and data[pos:pos + 1] != b"\n":
                pos += 1
            continue
        start = pos
        while pos < len(data) and not data[pos:pos + 1].isspace():
            pos += 1
        if start == pos:
            raise ValueError("truncated PPM header")
        fields.append(data[start:pos])
    pos += 1  # the single whitespace byte after maxval
    if fields[0] != b"P6":
        raise ValueError(f"not a binary PPM: {fields[0]!r}")
    width, height, maxval = (int(x) for x in fields[1:])
    if maxval != 255:
        raise ValueError(f"unsupported PPM maxval {maxval}")
    pixels = data[pos:pos + width * height * 3]
    if len(pixels) != width * height * 3:
        raise ValueError("truncated PPM pixels")
    return width, height, pixels


def sampled_colours(width, height, pixels, step=8):
    """Distinct colours on a grid of every `step`th pixel each way."""
    seen = set()
    for y in range(0, height, step):
        row = y * width * 3
        for x in range(0, width, step):
            i = row + x * 3
            seen.add(pixels[i:i + 3])
    return len(seen)


def main(argv):
    if len(argv) != 3:
        sys.exit(__doc__)
    sock_path, frame = argv[1], argv[2]
    qmp(sock_path, "screendump", {"filename": frame})
    with open(frame, "rb") as f:
        width, height, pixels = read_ppm(f.read())
    print(f"{width}x{height} {sampled_colours(width, height, pixels)}")


if __name__ == "__main__":
    main(sys.argv)
