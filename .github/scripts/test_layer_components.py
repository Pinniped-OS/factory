"""Tests for layer_components.py, on a small made-up Debian filesystem."""

import hashlib
import os
import tempfile
import unittest
from pathlib import Path

import layer_components


def md5(text: str) -> str:
    return hashlib.md5(text.encode()).hexdigest()


class LayerComponents(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        try:
            os.setxattr(self.root, layer_components.ATTR, b"x")
            os.removexattr(self.root, layer_components.ATTR)
        except OSError:
            self.skipTest("no user extended attributes on the temporary directory")
        (self.root / "usr/lib").mkdir(parents=True)
        # Merged /usr, with an absolute link as an image can have.
        (self.root / "lib").symlink_to("/usr/lib")

    def write(self, path: str, text: str, when: int = 1000) -> Path:
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)
        os.utime(file, (when, when))
        return file

    def dpkg(self, sums: dict[str, dict[str, str]], status: str) -> None:
        self.write("var/lib/dpkg/status", status)
        for package, files in sums.items():
            self.write(f"var/lib/dpkg/info/{package}.md5sums",
                       "".join(f"{md5(text)}  {path}\n" for path, text in files.items()))

    def component(self, path: str) -> str | None:
        try:
            return os.getxattr(self.root / path, layer_components.ATTR).decode()
        except OSError:
            return None

    def test_files_are_marked_with_their_source_package(self):
        self.write("usr/lib/libc.so", "libc")
        self.write("usr/bin/bash", "bash")
        self.write("usr/bin/stray", "nobody's")
        self.dpkg(
            # dpkg lists libc under /lib, which is a link on merged-/usr.
            {"libc6:arm64": {"lib/libc.so": "libc"}, "bash": {"usr/bin/bash": "bash"}},
            "Package: libc6\nStatus: install ok installed\nArchitecture: arm64\nSource: glibc (2.42-1)\n\n"
            "Package: bash\nStatus: install ok installed\nArchitecture: arm64\n",
        )
        self.assertEqual(layer_components.mark(str(self.root))["marked"], 2)
        self.assertEqual(self.component("usr/lib/libc.so"), "deb-glibc")
        self.assertEqual(self.component("usr/bin/bash"), "deb-bash")
        self.assertIsNone(self.component("usr/bin/stray"))

    def test_a_file_the_build_changed_is_left_out(self):
        self.write("etc/bash.bashrc", "shipped, and a line of ours")
        self.write("etc/profile", "as shipped")
        self.dpkg({}, "Package: bash\nStatus: install ok installed\nArchitecture: arm64\n"
                  f"Conffiles:\n /etc/bash.bashrc {md5('shipped')}\n /etc/profile {md5('as shipped')}\n")
        counts = layer_components.mark(str(self.root))
        self.assertEqual((counts["marked"], counts["changed"]), (1, 1))
        self.assertIsNone(self.component("etc/bash.bashrc"))
        self.assertEqual(self.component("etc/profile"), "deb-bash")

    def test_a_removed_package_owns_nothing(self):
        self.write("etc/old.conf", "old")
        self.dpkg({}, "Package: old\nStatus: deinstall ok config-files\nArchitecture: arm64\n"
                  f"Conffiles:\n /etc/old.conf {md5('old')}\n")
        self.assertEqual(layer_components.mark(str(self.root))["marked"], 0)

    def test_bytecode_takes_its_modules_time(self):
        self.write("usr/lib/python3/a.py", "a", when=1000)
        self.write("usr/lib/python3/__pycache__/a.cpython-314.pyc", "compiled", when=2000)
        self.write("usr/lib/python3/__pycache__/b.cpython-314.pyc", "no module", when=2000)
        self.dpkg({"python3-a": {"usr/lib/python3/a.py": "a"}},
                  "Package: python3-a\nStatus: install ok installed\nArchitecture: all\n")
        self.assertEqual(layer_components.mark(str(self.root))["bytecode"], 1)
        compiled = "usr/lib/python3/__pycache__/a.cpython-314.pyc"
        self.assertEqual(self.component(compiled), "pyc-python3-a")
        self.assertEqual((self.root / compiled).stat().st_mtime, 1000)
        self.assertIsNone(self.component("usr/lib/python3/__pycache__/b.cpython-314.pyc"))

    def test_the_version_is_apart_on_any_image(self):
        self.write("usr/bin/bash", "bash")
        self.write("usr/lib/os-release", "IMAGE_VERSION=45.20261231")
        counts = layer_components.mark(str(self.root))
        self.assertEqual((counts["version"], counts["marked"]), (1, 0))
        self.assertEqual(self.component("usr/lib/os-release"), "pinniped-version")
        self.assertIsNone(self.component("usr/bin/bash"))


if __name__ == "__main__":
    unittest.main()
