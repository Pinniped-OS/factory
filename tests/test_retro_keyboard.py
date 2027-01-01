"""The retro seals' on-screen keyboard: when it starts, and when it comes up
by itself. Every program the script calls is a stand-in that writes down what
it was asked."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "system_files/retro-greeter/usr/libexec/pinniped-os/retro-keyboard"
DEFAULTS = ROOT / "build_files/acrophoca/session-defaults.py"

TOUCH = "P: /devices/a\nE: ID_INPUT=1\nE: ID_INPUT_TOUCHSCREEN=1\n"
USB = "P: /devices/b\nE: ID_INPUT_KEYBOARD=1\nE: ID_BUS=usb\n"
BUTTONS = "P: /devices/c\nE: ID_INPUT_KEY=1\nE: ID_PATH=platform-gpio-keys\n"
# A USB mouse beside a keyboard with no bus: together they are no USB keyboard.
MIXED = "P: /devices/d\nE: ID_BUS=usb\nE: ID_INPUT_MOUSE=1\n\nP: /devices/e\nE: ID_INPUT_KEYBOARD=1\n"


class Keyboard(unittest.TestCase):
    def run_script(self, *args, devices="", chosen="", visible=None):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            log = tmp / "log"
            log.touch()
            (tmp / "devices").write_text(devices)
            get = f"echo 'b {visible}'" if visible else "exit 1"
            programs = {
                "udevadm": f"cat {tmp}/devices",
                "dconf": f"echo {chosen}",
                "gsettings": 'if [ "$1" = get ]; then echo false; else echo "gsettings $*" >> ' + f"{log}; fi",
                "squeekboard": f"echo squeekboard >> {log}",
                "busctl": f'case "$*" in *get-property*) {get};; *) echo "visible ${{@: -1}}" >> {log};; esac',
            }
            for name, body in programs.items():
                (tmp / name).write_text(f"#!/usr/bin/env bash\n{body}\n")
                (tmp / name).chmod(0o755)
            subprocess.run(["bash", str(SCRIPT), *args], check=True, timeout=20,
                           env={**os.environ, "PATH": f"{tmp}:{os.environ['PATH']}"})
            return sorted(log.read_text().splitlines())

    def test_no_touch_screen(self):
        self.assertEqual(self.run_script(devices=f"{USB}\n{BUTTONS}"), [])

    def test_tablet(self):
        said = self.run_script(devices=f"{TOUCH}\n{BUTTONS}")
        self.assertEqual(said, ["gsettings set org.gnome.desktop.a11y.applications screen-keyboard-enabled true",
                                "squeekboard"])

    def test_one_device_has_to_match_in_full(self):
        self.assertIn("squeekboard", self.run_script(devices=f"{TOUCH}\n{MIXED}"))
        self.assertEqual(len(self.run_script(devices=f"{TOUCH}\n{MIXED}")), 2)

    def test_laptop_with_touch(self):
        self.assertEqual(self.run_script(devices=f"{TOUCH}\n{USB}"), ["squeekboard"])

    def test_keeps_what_someone_chose(self):
        self.assertEqual(self.run_script(devices=TOUCH, chosen="false"), ["squeekboard"])

    def test_toggle(self):
        self.assertEqual(self.run_script("toggle", visible="true"), ["visible false"])
        self.assertEqual(self.run_script("toggle", visible="false"), ["visible true"])
        self.assertEqual(self.run_script("toggle"), ["squeekboard", "visible true"])


class LockCommand(unittest.TestCase):
    def test_sets_one_value(self):
        for lock in ('<property name="LockCommand" type="string" value=""/>', ""):
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp, "s.xml")
                path.write_text('<channel name="xfce4-session" version="1.0"><property name="general" type="empty">'
                                f'{lock}</property><property name="sessions" type="empty"/></channel>')
                subprocess.run(["python3", str(DEFAULTS), str(path), "gtklock --daemonize"], check=True)
                text = path.read_text()
                self.assertEqual(text.count('name="LockCommand" type="string" value="gtklock --daemonize"'), 1)
                self.assertIn('name="sessions"', text)

    def test_refuses_another_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp, "s.xml")
            path.write_text('<channel name="xsettings" version="1.0"/>')
            self.assertNotEqual(subprocess.run(["python3", str(DEFAULTS), str(path), "x"],
                                               capture_output=True).returncode, 0)


if __name__ == "__main__":
    unittest.main()
