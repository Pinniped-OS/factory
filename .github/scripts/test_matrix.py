"""Tests for the image build matrix."""

import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MATRIX = ROOT / ".github/scripts/matrix.py"


class SessionCompat(unittest.TestCase):
    def run_matrix(self, images):
        with tempfile.NamedTemporaryFile(mode="w", suffix=".toml") as f:
            f.write(images)
            f.flush()
            return subprocess.run(
                ["python3", str(MATRIX), f.name], cwd=ROOT, text=True, capture_output=True
            )

    def test_only_hooded_droidc_selects_phosh(self):
        result = self.run_matrix((ROOT / "images.toml").read_text())
        self.assertEqual(result.returncode, 0, result.stderr)
        build = json.loads(result.stdout.splitlines()[0].removeprefix("build="))["include"]
        selected = [entry for entry in build if entry["session_compat"] == "phosh"]
        self.assertEqual({entry["id"] for entry in selected}, {"hooded-droidc"})
        self.assertEqual({entry["arch"] for entry in selected}, {"aarch64", "x86_64"})
        self.assertTrue(all(entry["session_compat"] == "none" for entry in build if entry not in selected))

    def test_only_caspian_s_images_install_from_the_packages_repository(self):
        result = self.run_matrix((ROOT / "images.toml").read_text())
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        build = json.loads(lines[0].removeprefix("build="))["include"]
        merge = json.loads(lines[1].removeprefix("merge="))["include"]
        selected = [entry for entry in build if "packages" in entry]
        self.assertEqual({entry["id"] for entry in selected}, {"caspian", "caspian-droidc"})
        self.assertEqual({entry["packages"] for entry in selected}, {"repo"})
        self.assertEqual({entry["arch"] for entry in selected}, {"aarch64", "x86_64"})
        self.assertEqual({entry["tag"] for entry in selected}, {"45", "45-droidc"})
        self.assertIn("caspian", {entry["id"] for entry in merge})

    def test_rejects_packages_that_is_not_a_boolean(self):
        images = (ROOT / "images.toml").read_text().replace("packages = true", 'packages = "repo"')
        result = self.run_matrix(images)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("packages must be true or false", result.stderr)

    def test_retro_seals_boot_to_their_desktops_and_are_not_published(self):
        result = self.run_matrix((ROOT / "images.toml").read_text())
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        build = json.loads(lines[0].removeprefix("build="))["include"]
        merge = json.loads(lines[1].removeprefix("merge="))["include"]
        for image, desktop in (("acrophoca", "labwc xfce4-panel xfdesktop"), ("enaliarctos", "wlmaker waybar swaybg")):
            rows = [entry for entry in build if entry["id"] == image]
            self.assertEqual({entry["arch"] for entry in rows}, {"aarch64", "x86_64"})
            self.assertEqual({entry["desktop"] for entry in rows}, {desktop})
            self.assertEqual({entry["publish"] for entry in rows}, {False})
            self.assertNotIn(image, {entry["id"] for entry in merge})
        self.assertNotIn("desktop", next(entry for entry in build if entry["id"] == "monk"))

    def test_rejects_a_bad_desktop(self):
        good = 'desktop = ["labwc", "xfce4-panel", "xfdesktop"]'
        text = (ROOT / "images.toml").read_text()
        for bad, message in (('desktop = "labwc"', "list of process names"),
                             ('desktop = ["a; reboot"]', "list of process names"),
                             (good + '\nplatform = "droidc"\nsession = "wayland"', "bootable images on the Fedora base only")):
            with self.subTest(bad):
                result = self.run_matrix(text.replace(good, bad))
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_ribbon_droidc_is_built_and_published_like_harbor(self):
        result = self.run_matrix((ROOT / "images.toml").read_text())
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        build = json.loads(lines[0].removeprefix("build="))["include"]
        merge = json.loads(lines[1].removeprefix("merge="))["include"]
        ribbon = [entry for entry in build if entry["id"] == "ribbon-droidc"]
        self.assertEqual({entry["arch"] for entry in ribbon}, {"aarch64", "x86_64"})
        self.assertEqual({entry["session"] for entry in ribbon}, {"screencast"})
        self.assertEqual({entry["tag"] for entry in ribbon}, {"45-droidc"})
        self.assertIn("ribbon-droidc", {entry["id"] for entry in merge})

    def test_plasma_droidc_images_nest_their_sessions(self):
        result = self.run_matrix((ROOT / "images.toml").read_text())
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        build = json.loads(lines[0].removeprefix("build="))["include"]
        merge = json.loads(lines[1].removeprefix("merge="))["include"]
        for image in ("harp-droidc", "ringed-droidc", "elephant-droidc"):
            with self.subTest(image):
                entries = [entry for entry in build if entry["id"] == image]
                self.assertEqual({entry["arch"] for entry in entries}, {"aarch64", "x86_64"})
                self.assertEqual({entry["session"] for entry in entries}, {"wayland"})
                self.assertEqual({entry["tag"] for entry in entries}, {"45-droidc"})
                self.assertIn(image, {entry["id"] for entry in merge})

    def test_rejects_shim_on_other_images(self):
        images = (ROOT / "images.toml").read_text().replace(
            'session = "screencast"', 'session = "screencast"\nsession_compat = "phosh"'
        )
        result = self.run_matrix(images)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("phosh session compatibility requires hooded-droidc", result.stderr)

    def test_rpi_builds_only_on_aarch64_without_publishing(self):
        result = self.run_matrix((ROOT / "images.toml").read_text())
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        build = json.loads(lines[0].removeprefix("build="))["include"]
        merge = json.loads(lines[1].removeprefix("merge="))["include"]
        rpi = [entry for entry in build if entry["overlay"] == "rpi"]
        self.assertEqual({entry["id"] for entry in rpi}, {"monk-rpi", "harbor-rpi"})
        self.assertEqual(len(rpi), 2)
        self.assertTrue(all(entry["arch"] == "aarch64" and not entry["publish"] for entry in rpi))
        self.assertFalse(any(entry["overlay"] == "rpi" for entry in merge))

    def test_surface_builds_only_on_x86_64_without_publishing(self):
        result = self.run_matrix((ROOT / "images.toml").read_text())
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        build = json.loads(lines[0].removeprefix("build="))["include"]
        merge = json.loads(lines[1].removeprefix("merge="))["include"]
        surface = [entry for entry in build if entry["overlay"] == "surface"]
        self.assertEqual({entry["id"] for entry in surface}, {"harbor-surface", "ringed-surface"})
        self.assertEqual(len(surface), 2)
        self.assertEqual({entry["tag"] for entry in surface}, {"45-surface"})
        self.assertTrue(all(entry["arch"] == "x86_64" and not entry["publish"] for entry in surface))
        self.assertFalse(any(entry["overlay"] == "surface" for entry in merge))


if __name__ == "__main__":
    unittest.main()
