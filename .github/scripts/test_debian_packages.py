"""Tests for debian_packages.py, offline. Run from the repo root:
  python3 -m unittest discover -s .github/scripts -p test_debian_packages.py
"""

import contextlib
import io
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / ".github/scripts"))

import debian_packages  # noqa: E402

INDEX = """Package: ostree
Version: 2025.7-1
Architecture: {arch}
Description: content-addressed filesystem
 continuation line: not a field

Package: composefs
Version: 1.0.8-3
Architecture: {arch}

Package: systemd-boot-efi
Version: 262.2-1
Architecture: {arch}

Package: dracut
Version: 110-1
Architecture: all
"""


class Parse(unittest.TestCase):
    def test_reads_versions_and_arches(self):
        index = debian_packages.parse(INDEX.format(arch="armhf"))
        self.assertEqual(index["ostree"], ("2025.7-1", "armhf"))
        self.assertEqual(index["dracut"], ("110-1", "all"))
        self.assertNotIn("continuation line", index)

    def test_all_present(self):
        self.assertEqual(debian_packages.missing(debian_packages.parse(INDEX.format(arch="arm64")), "arm64"), [])

    def test_missing_and_wrong_arch(self):
        text = INDEX.format(arch="amd64").replace("Package: composefs", "Package: composefs-tools")
        self.assertEqual(debian_packages.missing(debian_packages.parse(text), "amd64"), ["composefs"])
        self.assertEqual(
            debian_packages.missing(debian_packages.parse(INDEX.format(arch="amd64")), "arm64"),
            ["ostree", "composefs", "systemd-boot-efi"],
        )


class ImagesToml(unittest.TestCase):
    """Every arch [bases.debian] lists is looked up, by its Debian name."""

    def test_checks_every_base_arch(self):
        asked = []

        def read(release, deb):
            asked.append((release, deb))
            return INDEX.format(arch=deb)

        with contextlib.redirect_stdout(io.StringIO()):
            self.assertTrue(debian_packages.check(str(ROOT / "images.toml"), read))
        self.assertEqual(asked, [("forky", "amd64"), ("forky", "arm64"), ("forky", "armhf")])

    def test_one_gap_fails(self):
        def read(release, deb):
            text = INDEX.format(arch=deb)
            return text.replace("Package: systemd-boot-efi", "Package: x") if deb == "armhf" else text

        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertFalse(debian_packages.check(str(ROOT / "images.toml"), read))
        self.assertIn("::error::systemd-boot-efi is not built for armhf in Debian forky", out.getvalue())


if __name__ == "__main__":
    unittest.main()
