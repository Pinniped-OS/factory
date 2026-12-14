"""The fastfetch preset and its Pinniped mark (system_files/shared).

The preset and the logo file are checked as files. If fastfetch is on PATH, it
also renders the preset against a fake os-release, in colour and without.
"""

import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHARED = ROOT / "system_files/shared"
PRESET = SHARED / "usr/share/fastfetch/presets/pinniped.jsonc"
LOGO = SHARED / "usr/share/pinniped-os/fastfetch-logo.txt"
DEFAULT = SHARED / "etc/xdg/fastfetch/config.jsonc"

# Brand tokens (branding repo, tokens/tokens.json): Foam and Sea Green.
FOAM = "38;2;234;244;241"  # #EAF4F1
SEA_GREEN = "38;2;47;143;131"  # #2F8F83


def load_jsonc(path):
    """Strip whole-line // comments, which is all the preset uses."""
    text = "\n".join(
        line for line in path.read_text().splitlines() if not line.lstrip().startswith("//")
    )
    return json.loads(text)


class PresetFiles(unittest.TestCase):
    def setUp(self):
        self.preset = load_jsonc(PRESET)
        self.logo = self.preset["logo"]

    def test_logo_is_the_branding_art_in_foam_and_sea_green(self):
        self.assertEqual(self.logo["type"], "file")
        self.assertEqual(self.logo["color"], {"1": FOAM, "2": SEA_GREEN})
        # The shipped path is absolute; the file lives in system_files/shared.
        source = self.logo["source"]
        self.assertTrue(source.startswith("/usr/share/"), source)
        self.assertEqual(SHARED / source.lstrip("/"), LOGO)
        self.assertTrue(LOGO.is_file())

    def test_logo_placeholders_have_colours(self):
        text = LOGO.read_text()
        used = set(re.findall(r"\$(\d)", text))
        self.assertEqual(used, set(self.logo["color"]))

    def test_logo_fits_a_narrow_terminal(self):
        rows = re.sub(r"\$\d", "", LOGO.read_text()).splitlines()
        width = max(len(row) for row in rows)
        pad = self.logo.get("padding", {}).get("right", 0)
        # Leave 40 of 80 columns for the module text.
        self.assertLessEqual(width + pad, 40)

    def test_os_module_is_listed(self):
        # The OS module prints PRETTY_NAME from os-release.
        self.assertIn("os", self.preset["modules"])

    def test_default_config_points_at_the_preset(self):
        self.assertTrue(DEFAULT.is_symlink())
        self.assertEqual(DEFAULT.resolve(), PRESET.resolve())
        # The link must also work once installed under /.
        target = os.path.normpath(os.path.join("/etc/xdg/fastfetch", os.readlink(DEFAULT)))
        self.assertEqual(target, "/usr/share/fastfetch/presets/pinniped.jsonc")


@unittest.skipUnless(shutil.which("fastfetch"), "fastfetch is not installed")
class Render(unittest.TestCase):
    def render(self, env_extra, pipe):
        env = dict(os.environ, **env_extra)
        # The preset's logo path is absolute, so the test copy points at the repo file.
        cfg = load_jsonc(PRESET)
        cfg["logo"]["source"] = str(LOGO)
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir) / "pinniped.jsonc"
            tmp.write_text(json.dumps(cfg))
            args = ["fastfetch", "-c", str(tmp), "--structure", "OS"]
            if pipe:
                args.append("--pipe")
            return subprocess.run(
                args, env=env, text=True, capture_output=True, check=True
            ).stdout

    def test_plain_output_has_the_mark(self):
        out = self.render({}, pipe=True)
        self.assertIn("▄▄████▄▄", out)
        self.assertNotIn("\x1b", out)

    def test_no_color_has_no_escapes(self):
        out = self.render({"NO_COLOR": "1"}, pipe=False)
        self.assertIn("▄▄████▄▄", out)
        self.assertNotIn("\x1b", out)


if __name__ == "__main__":
    unittest.main()
