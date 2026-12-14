"""Tests for kernel/armhf-qcom's config check and size table (factory#256)."""

import importlib.util
import io
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parent
KERNEL = HERE.parent / "kernel" / "armhf-qcom"


def load(name):
    spec = importlib.util.spec_from_file_location(name, KERNEL / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


check_config = load("check_config")
sizes = load("sizes")
MIB = 1024 * 1024


class CheckConfigTest(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        (self.dir / "arch").mkdir()
        (self.dir / "arch" / "Kconfig").write_text(
            "menuconfig ARCH_QCOM\n\tbool\nconfig DRM_MSM\n\ttristate\n"
            "config TOUCHSCREEN_ELAN\n\ttristate\nconfig MODULE_SIG\n\tbool\n")

    def run_check(self, fragment, dotconfig):
        (self.dir / "frag.config").write_text(fragment)
        (self.dir / ".config").write_text(dotconfig)
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            status = check_config.main([str(self.dir), str(self.dir / ".config"),
                                        str(self.dir / "frag.config")])
        return status, err.getvalue()

    def test_all_survived(self):
        status, err = self.run_check(
            "# comment\nCONFIG_ARCH_QCOM=y\nCONFIG_DRM_MSM=m\n# CONFIG_MODULE_SIG is not set\n",
            "CONFIG_ARCH_QCOM=y\nCONFIG_DRM_MSM=m\n")
        self.assertEqual(status, 0, err)

    def test_lowered_value_fails(self):
        status, err = self.run_check("CONFIG_DRM_MSM=y\n", "CONFIG_DRM_MSM=m\n")
        self.assertEqual(status, 1)
        self.assertIn("wanted y, .config has m", err)

    def test_dropped_line_fails(self):
        status, err = self.run_check("CONFIG_TOUCHSCREEN_ELAN=m\n",
                                     "# CONFIG_TOUCHSCREEN_ELAN is not set\n")
        self.assertEqual(status, 1)
        self.assertIn("wanted m, .config has not set", err)

    def test_unset_but_selected_fails(self):
        status, err = self.run_check("# CONFIG_MODULE_SIG is not set\n", "CONFIG_MODULE_SIG=y\n")
        self.assertEqual(status, 1)
        self.assertIn("wanted not set, .config has y", err)

    def test_unknown_symbol_is_named(self):
        status, err = self.run_check("CONFIG_ARCH_MSM8960=y\n", "")
        self.assertEqual(status, 1)
        self.assertIn("CONFIG_ARCH_MSM8960: no such symbol", err)

    def test_the_shipped_fragments_parse(self):
        for name in ("qcom.config", "build-env.config"):
            wanted = check_config.parse((KERNEL / name).read_text())
            self.assertTrue(wanted, name)
            self.assertTrue(all(symbol.isupper() or "_" in symbol for symbol in wanted))


class SizesTest(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.sync = sizes.load_lk2nd_sync()

    def file(self, name, size):
        path = self.dir / name
        with open(path, "wb") as handle:
            handle.truncate(size)
        return path

    def render(self, zimage, image, initrd, window):
        dtb = self.file("board.dtb", 60 * 1024)
        devices = [("Board", window, dtb, "note"), ("No DT", window, None, "no tree")]
        return sizes.table(self.sync, self.file("zImage", zimage), self.file("Image", image),
                           0x208000, 0, self.file("initrd", initrd) if initrd else None,
                           "test initramfs", devices)

    def test_fits_both_ways(self):
        text = self.render(8 * MIB, 20 * MIB, 14 * MIB, 124 * MIB)
        row = next(line for line in text.splitlines() if line.startswith("| Board "))
        self.assertEqual(row.count("| fits"), 2, row)
        self.assertIn("| No DT |", text)
        self.assertIn("test initramfs", text)

    def test_unpacking_estimate_can_refuse(self):
        # 8 + 14 MiB fit 50 MiB as files, but not with a 26 MiB unpacked
        # kernel on top: the estimate column must say no.
        text = self.render(8 * MIB, 26 * MIB, 14 * MIB, 50 * MIB)
        row = next(line for line in text.splitlines() if line.startswith("| Board "))
        self.assertIn("| fits | no: kernel needs", row)

    def test_too_big_for_the_window(self):
        text = self.render(8 * MIB, 20 * MIB, 45 * MIB, 50 * MIB)
        row = next(line for line in text.splitlines() if line.startswith("| Board "))
        self.assertIn("no: set is", row)

    def test_device_argument(self):
        name, window, dtb, note = sizes.parse_device(self.sync, "TouchPad|0x03200000||none")
        self.assertEqual((name, window, dtb, note), ("TouchPad", 50 * MIB, None, "none"))


if __name__ == "__main__":
    unittest.main()
