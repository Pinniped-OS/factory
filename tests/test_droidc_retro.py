"""The retro seals' droidc overlays: what can be checked without an image."""
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parent.parent
LIBEXEC = ROOT / "system_files/platforms/droidc/usr/libexec/pinniped-os"


class Scale(unittest.TestCase):
    """What droidc-nested-start asks wlr-randr for."""

    def scale(self, width, height, scale):
        with tempfile.TemporaryDirectory() as tmp:
            for name, body in (("wlr-randr", 'echo "$@"'), ("dbus-update-activation-environment", ":")):
                tool = pathlib.Path(tmp) / name
                tool.write_text(f"#!/bin/sh\n{body}\n")
                tool.chmod(0o755)
            out = subprocess.run(
                [LIBEXEC / "droidc-nested-session", str(width), str(height), scale,
                 LIBEXEC / "droidc-nested-start", "echo", "two words"],
                env={"PATH": f"{tmp}:{os.environ['PATH']}"}, check=True, capture_output=True, text=True).stdout
        randr, command = out.splitlines()
        self.assertEqual(command, "two words")
        self.assertTrue(randr.startswith("--output WL-1 --scale "), randr)
        return randr.rsplit(" ", 1)[1]

    def test_androids_scale_to_the_nearest_half(self):
        self.assertEqual(self.scale(2560, 1600, "2"), "2")
        self.assertEqual(self.scale(2560, 1600, "2.1"), "2")
        self.assertEqual(self.scale(1600, 2560, "1.75"), "2")
        self.assertEqual(self.scale(1920, 1200, "1.5"), "1.5")

    def test_leaves_the_desktop_room(self):
        self.assertEqual(self.scale(2560, 1600, "4"), "2.5")
        self.assertEqual(self.scale(1080, 2340, "2.625"), "1.5")
        self.assertEqual(self.scale(1280, 800, "1.5"), "1")

    def test_never_under_one(self):
        self.assertEqual(self.scale(800, 480, "3"), "1")
        self.assertEqual(self.scale(1920, 1200, "0.75"), "1")


class Settings(unittest.TestCase):
    def test_wlmaker_settings_lose_the_lock(self):
        with tempfile.TemporaryDirectory() as tmp:
            for name in ("Config.plist", "RootMenu.plist"):
                shutil.copy(ROOT / "system_files/enaliarctos/etc/xdg/wlmaker" / name, tmp)
            script = ROOT / "build_files/enaliarctos/droidc/settings.py"
            subprocess.run(["python3", script, tmp], check=True)
            config = (pathlib.Path(tmp) / "Config.plist").read_text()
            menu = (pathlib.Path(tmp) / "RootMenu.plist").read_text()
            self.assertNotRegex(config + menu, "LockScreen|IdleSeconds|systemctl")
            self.assertIn("droidc-nested-start /usr/libexec/pinniped-os/enaliarctos-start", config)
            self.assertEqual(menu.count("("), menu.count(")"))
            # A second run finds nothing to change, which has to be an error.
            self.assertNotEqual(subprocess.run(["python3", script, tmp], capture_output=True).returncode, 0)

    def test_xfconf_default_keeps_the_rest(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = (ROOT / "build_files/xfconf-default.py").read_text()
            tool = pathlib.Path(tmp) / "tool.py"
            tool.write_text(source.replace('"/etc/xdg/xfce4/xfconf/xfce-perchannel-xml"', repr(tmp)))
            shutil.copy(ROOT / "system_files/acrophoca/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-desktop.xml", tmp)
            before = len(list(ET.parse(f"{tmp}/xfce4-desktop.xml").getroot().iter("property")))
            for channel, name in (("xfce4-desktop", "/desktop-icons/single-click"), ("thunar", "/misc-single-click")):
                subprocess.run(["python3", tool, channel, name, "bool", "true"], check=True, capture_output=True)
                subprocess.run(["python3", tool, channel, name, "bool", "true"], check=True, capture_output=True)
            desktop = ET.parse(f"{tmp}/xfce4-desktop.xml").getroot()
            self.assertEqual(len(list(desktop.iter("property"))), before + 1)
            node = desktop.find("property[@name='desktop-icons']/property[@name='single-click']")
            self.assertEqual((node.get("type"), node.get("value")), ("bool", "true"))
            self.assertEqual(ET.parse(f"{tmp}/thunar.xml").getroot().get("name"), "thunar")


if __name__ == "__main__":
    unittest.main()
