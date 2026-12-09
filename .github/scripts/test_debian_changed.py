"""Tests for debian_changed.py. Run from the repo root:
  python3 -m unittest discover -s .github/scripts -p test_debian_changed.py
"""

import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / ".github/scripts"))

import debian_changed  # noqa: E402

TOML = """
[defaults]
base = "fedora"
registry = "{registry}"
base_image = "quay.io/fedora/fedora-bootc"
release = "45"
base_digest = "{fedora}"
arches = ["x86_64"]

[bases.debian]
base_image = "docker.io/library/debian"
release = "forky"
base_digest = "{debian}"
arches = ["armv7"]

[images.monk]
name = "monk"

[images.monk-debian]
name = "monk"
base = "debian"
{extra}
"""


def toml(registry="ghcr.io/x", fedora="sha256:f1", debian="sha256:d1", extra=""):
    return TOML.format(registry=registry, fedora=fedora, debian=debian, extra=extra)


class Changed(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def check(self, old, new, files=("images.toml",)):
        a, b = Path(self.dir.name, "old.toml"), Path(self.dir.name, "new.toml")
        if old is not None:
            a.write_text(old)
        b.write_text(new)
        return debian_changed.changed(str(a), str(b), list(files))

    def test_fedora_digest_bump_is_not_debian(self):
        self.assertFalse(self.check(toml(), toml(fedora="sha256:f2")))

    def test_debian_digest_bump_is_debian(self):
        self.assertTrue(self.check(toml(), toml(debian="sha256:d2")))

    def test_debian_entry_setting_is_debian(self):
        self.assertTrue(self.check(toml(), toml(extra='apt_snapshot = "20261203T000000Z"')))

    def test_shared_default_is_debian(self):
        self.assertTrue(self.check(toml(), toml(registry="ghcr.io/y")))

    def test_other_watched_file_is_debian(self):
        self.assertTrue(self.check(toml(), toml(), files=["debian/Containerfile"]))
        self.assertTrue(self.check(toml(), toml(), files=["images.toml", "keys/x.pub"]))

    def test_new_images_toml_is_debian(self):
        self.assertTrue(self.check(None, toml()))

    def test_nothing_changed(self):
        self.assertFalse(self.check(toml(), toml(), files=[]))

    def test_main_prints_output_line(self):
        a = Path(self.dir.name, "a.toml")
        a.write_text(toml())
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(debian_changed.main([str(a), str(a), "images.toml"]), 0)
        self.assertEqual(out.getvalue(), "debian=false\n")


if __name__ == "__main__":
    unittest.main()
