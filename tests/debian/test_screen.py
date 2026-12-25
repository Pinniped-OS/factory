#!/usr/bin/env python3
"""Tests for screen.py, and the fake QMP server boot-test-firmware.sh uses.

    python3 -m unittest discover -s tests/debian -p test_screen.py -v
    python3 tests/debian/test_screen.py serve SOCKET console|desktop
"""
import json
import os
import socket
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screen  # noqa: E402


def ppm(width, height, colour_of):
    body = bytearray()
    for y in range(height):
        for x in range(width):
            body += bytes(colour_of(x, y))
    return b"P6\n%d %d\n255\n" % (width, height) + bytes(body)


def console_frame():
    """Black with a little grey text, as a getty on the framebuffer."""
    return ppm(64, 48, lambda x, y: (170, 170, 170) if y < 8 and x % 16 == 0 else (0, 0, 0))


def desktop_frame():
    return ppm(64, 48, lambda x, y: (x * 4 % 256, y * 5 % 256, (x + y) % 256))


def serve(sock_path, kind, ready=None, once=False):
    """A QMP server that answers screendump by writing a canned frame."""
    frame = desktop_frame() if kind == "desktop" else console_frame()
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as srv:
        srv.bind(sock_path)
        srv.listen(4)
        if ready:
            ready.set()
        while True:
            conn, _ = srv.accept()
            with conn, conn.makefile("rw", encoding="utf-8", newline="\n") as f:
                f.write(json.dumps({"QMP": {"version": {}, "capabilities": []}}) + "\n")
                f.flush()
                for line in f:
                    msg = json.loads(line)
                    if msg["execute"] == "screendump":
                        if kind == "refuse":
                            f.write(json.dumps({"error": {"class": "GenericError", "desc": "no display"}}) + "\n")
                            f.flush()
                            continue
                        with open(msg["arguments"]["filename"], "wb") as out:
                            out.write(frame)
                        f.write(json.dumps({"event": "STOP"}) + "\n")
                    f.write(json.dumps({"return": {}}) + "\n")
                    f.flush()
            if once:
                return


class PpmTest(unittest.TestCase):
    def test_reads_size_and_pixels(self):
        w, h, px = screen.read_ppm(b"P6\n# made by QEMU\n2 1\n255\n\x01\x02\x03\x04\x05\x06")
        self.assertEqual((w, h, px), (2, 1, b"\x01\x02\x03\x04\x05\x06"))

    def test_rejects_other_formats_and_short_files(self):
        with self.assertRaises(ValueError):
            screen.read_ppm(b"P3\n1 1\n255\n1 2 3\n")
        with self.assertRaises(ValueError):
            screen.read_ppm(b"P6\n2 2\n255\n\x00\x00\x00")
        with self.assertRaises(ValueError):
            screen.read_ppm(b"P6\n2 2\n65535\n" + bytes(24))

    def test_a_console_has_few_colours_and_a_desktop_many(self):
        self.assertLessEqual(screen.sampled_colours(*screen.read_ppm(console_frame())), 2)
        self.assertGreater(screen.sampled_colours(*screen.read_ppm(desktop_frame())), 16)


class QmpTest(unittest.TestCase):
    def run_main(self, kind):
        with tempfile.TemporaryDirectory() as work:
            sock, frame = os.path.join(work, "qmp.sock"), os.path.join(work, "frame.ppm")
            ready = threading.Event()
            threading.Thread(target=serve, args=(sock, kind, ready, True), daemon=True).start()
            self.assertTrue(ready.wait(5))
            screen.qmp(sock, "screendump", {"filename": frame})
            with open(frame, "rb") as f:
                return screen.sampled_colours(*screen.read_ppm(f.read()))

    def test_screendump_through_qmp_skipping_events(self):
        self.assertGreater(self.run_main("desktop"), 16)
        self.assertLessEqual(self.run_main("console"), 2)

    def test_a_qmp_error_is_raised(self):
        with self.assertRaisesRegex(RuntimeError, "no display"):
            self.run_main("refuse")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "serve":
        serve(sys.argv[2], sys.argv[3])
    else:
        unittest.main()
