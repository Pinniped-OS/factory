"""The retro seals' theme generators: each writes what the themes and desktop files
name, the same every time, and nothing malformed."""

import re
import struct
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MAKE = ROOT / "build_files/acrophoca/theme/make.py"
FILES = ROOT / "system_files/acrophoca"


def make(target):
    subprocess.run([sys.executable, "-B", str(MAKE), str(target)], check=True)


class Theme(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name)
        make(cls.root)
        cls.icons = cls.root / "usr/share/icons/Acrophoca"

    def test_same_every_time(self):
        with tempfile.TemporaryDirectory() as again:
            make(again)
            subprocess.run(["diff", "-r", "--no-dereference", str(self.root), again], check=True)

    def test_pictures(self):
        for path in self.root.rglob("*.png"):
            if path.is_symlink():
                continue
            data = path.read_bytes()
            width, height = struct.unpack(">II", data[16:24])
            start = data.index(b"IDAT")
            size = struct.unpack(">I", data[start - 4:start])[0]
            self.assertEqual(len(zlib.decompress(data[start + 4:start + 4 + size])), height * (width * 4 + 1), path)
            folder = path.relative_to(self.root).parts
            if "icons" in folder:
                wanted = int(folder[4].split("x")[0])
                self.assertEqual((width, height), (wanted, wanted), path)

    def test_index_lists_every_directory(self):
        text = (self.icons / "index.theme").read_text()
        listed = re.search(r"^Directories=(.*)$", text, re.M)[1].split(",")
        there = {str(p.parent.relative_to(self.icons)) for p in self.icons.rglob("*.png")}
        self.assertEqual(set(listed), there)
        for name in listed:
            self.assertIn(f"[{name}]", text)

    def test_cursors(self):
        for name in ("default", "left_ptr", "pointer", "text", "wait", "ew-resize", "nwse-resize"):
            data = (self.icons / "cursors" / name).read_bytes()
            magic, header, _, count = struct.unpack("<4sIII", data[:16])
            self.assertEqual((magic, header), (b"Xcur", 16))
            for i in range(count):
                kind, size, offset = struct.unpack("<III", data[16 + 12 * i:28 + 12 * i])
                head = struct.unpack("<9I", data[offset:offset + 36])
                self.assertEqual((head[1], head[2]), (kind, size))
                width, height, hot_x, hot_y = head[4:8]
                self.assertTrue(hot_x < width and hot_y < height, name)
                self.assertLessEqual(offset + 36 + 4 * width * height, len(data))

    def test_themes_name_pictures_that_exist(self):
        drawn = self.root / "usr/share/themes/Acrophoca"
        css = (FILES / "usr/share/themes/Acrophoca/gtk-3.0/gtk.css").read_text()
        for picture in set(re.findall(r'url\("([^"]+)"\)', css)):
            self.assertTrue((drawn / "gtk-3.0" / picture).is_file(), picture)
        for button in ("close", "max", "max_toggled", "iconify"):
            self.assertTrue((drawn / f"labwc/{button}-active.png").is_file(), button)

    def test_settings_name_what_is_shipped(self):
        seal = (FILES / "usr/share/pinniped-os/retro-greeter/seal.conf").read_text()
        wallpaper = re.search(r"^RETRO_GREETER_WALLPAPER=(.*)$", seal, re.M)[1]
        self.assertTrue((self.root / wallpaper.lstrip("/")).is_file())
        panel = (FILES / "etc/xdg/xfce4/panel/default.xml").read_text()
        icon = re.search(r'name="button-icon" type="string" value="([^"]+)"', panel)[1]
        self.assertTrue((self.icons / f"16x16/places/{icon}.png").is_file())


class Enaliarctos(unittest.TestCase):
    """Its generator without the pictures that need GdkPixbuf."""

    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name)
        cls.files = ROOT / "system_files/enaliarctos"
        code = ("import make, sys, pathlib; r = pathlib.Path(sys.argv[1]); make.icons(r / 'icons'); "
                "make.cursors(r / 'icons'); make.pictures(r / 'theme'); (r / 'wallpaper.svg').write_bytes(make.wallpaper()); "
                "(r / 'dock').write_text('\\n'.join(make.DOCK))")
        subprocess.run([sys.executable, "-B", "-c", code, str(cls.root)], check=True,
                       cwd=ROOT / "build_files/enaliarctos/theme")

    def test_pictures_are_whole(self):
        for path in self.root.rglob("*.svg"):
            self.assertTrue(path.exists(), f"{path} is a broken link")
            ET.fromstring(path.read_bytes())
            self.assertNotIn(b"nan", path.read_bytes())

    def test_same_icons_as_acrophoca(self):
        """What one seal draws, the other does too, so no icon falls back in only one."""
        def names(root):
            return {p.name.split(".")[0] for p in root.rglob("*") if p.suffix in (".png", ".svg")}
        with tempfile.TemporaryDirectory() as tmp:
            make(tmp)
            other = names(Path(tmp, "usr/share/icons/Acrophoca/16x16"))
        own = names(self.root / "icons")
        # Plain glyphs on buttons come from Adwaita here, and Xfce's own parts aren't used.
        missing = {n for n in other - own if not n.endswith("-symbolic") and not re.search("acrophoca|panel|powermanager|power-manager|xfce4-battery|xfwm4|publicshare-open", n)}
        self.assertEqual(missing, set())

    def test_themes_name_pictures_that_exist(self):
        css = (self.files / "usr/share/themes/Enaliarctos/gtk-3.0/gtk.css").read_text()
        for picture in set(re.findall(r'url\("([^"]+)"\)', css)):
            self.assertTrue((self.root / "theme/gtk-3.0" / picture).is_file(), picture)

    def test_dock_pictures_are_drawn(self):
        state = (self.files / "etc/xdg/wlmaker/State.plist").read_text()
        drawn = {f"enaliarctos-{name}-56x56.png" for name in (self.root / "dock").read_text().split()}
        named = set(re.findall(r'Icon = "([^"]+)"', state))
        self.assertTrue(named)
        self.assertLessEqual(named, drawn)


if __name__ == "__main__":
    unittest.main()
