"""desktop.py against a stand-in for QEMU's QMP socket."""

import json
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
import zlib
from pathlib import Path

SCRIPT = Path(__file__).with_name("desktop.py")
WIDTH, HEIGHT = 64, 48


class Qemu(threading.Thread):
    """Answers each connection's two commands and remembers the second."""

    def __init__(self, path):
        super().__init__(daemon=True)
        self.commands = []
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(path)
        self.server.listen()

    def run(self):
        while True:
            conn, _ = self.server.accept()
            with conn, conn.makefile("rw") as f:
                f.write('{"QMP": {}}\n')
                f.flush()
                for line in f:
                    message = json.loads(line)
                    if message["execute"] == "screendump":
                        pixels = bytes(i % 251 for i in range(WIDTH * HEIGHT * 3))
                        Path(message["arguments"]["filename"]).write_bytes(
                            b"P6\n%d %d\n255\n" % (WIDTH, HEIGHT) + pixels)
                    if message["execute"] != "qmp_capabilities":
                        self.commands.append(message)
                    f.write('{"return": {}}\n')
                    f.flush()


class Desktop(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.qemu = Qemu(str(self.dir / "qmp.sock"))
        self.qemu.start()

    def run_script(self, *args):
        return subprocess.run([sys.executable, str(SCRIPT), str(self.dir / "qmp.sock"), *args],
                              text=True, capture_output=True, timeout=30)

    def keys(self):
        return [[k["data"] for k in c["arguments"]["keys"]] for c in self.qemu.commands]

    def test_type(self):
        self.assertEqual(self.run_script("type", "aB 1").returncode, 0)
        self.assertEqual(self.keys(), [["a"], ["shift", "b"], ["spc"], ["1"]])

    def test_type_unknown(self):
        result = self.run_script("type", "é")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.qemu.commands, [])

    def test_key(self):
        self.assertEqual(self.run_script("key", "alt-f4").returncode, 0)
        self.assertEqual(self.keys(), [["alt", "f4"]])

    def test_shot(self):
        result = self.run_script("shot", str(self.dir / "shot.png"))
        self.assertEqual(result.returncode, 0, result.stderr)
        size, colours = result.stdout.split()
        self.assertEqual(size, f"{WIDTH}x{HEIGHT}")
        self.assertGreater(int(colours), 16)
        data = (self.dir / "shot.png").read_bytes()
        self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
        self.assertEqual(struct.unpack(">II", data[16:24]), (WIDTH, HEIGHT))
        start = data.index(b"IDAT")
        size = struct.unpack(">I", data[start - 4:start])[0]
        self.assertEqual(len(zlib.decompress(data[start + 4:start + 4 + size])), HEIGHT * (WIDTH * 3 + 1))


if __name__ == "__main__":
    unittest.main()
