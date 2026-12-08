"""The initramfs size report and the -idevice dracut drop-in, factory#298.

Synthetic fixtures only: made-up cpio archives and a fake arm64 Image from
test_m1n1_blob. Nothing here is an Apple file or comes from Hoolock. The
report is checked for its grouping and its compressed sizes; the xz stream is
checked against the shape m1n1's minlzlib accepts (docs/idevice-m1n1-blob.md).
The drop-in is checked as shell, not by running dracut: that happens in
.github/workflows/idevice-bootc-none.yml.
"""

import gzip
import importlib.machinery
import importlib.util
import json
import lzma
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

from test_m1n1_blob import cpio, fake_image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "tools", "idevice", "initramfs-report")
DROPIN_DIR = os.path.join(
    ROOT, "system_files", "platforms", "idevice", "usr", "lib", "dracut",
    "dracut.conf.d",
)

_loader = importlib.machinery.SourceFileLoader("initramfs_report", SCRIPT)
_spec = importlib.util.spec_from_loader("initramfs_report", _loader)
rep = importlib.util.module_from_spec(_spec)
_loader.exec_module(rep)

KVER = "7.3.6-300.fc45.aarch64"


def fixture_cpio():
    mod = f"usr/lib/modules/{KVER}"
    return cpio([
        ("init", b"#!/bin/sh\n"),
        ("usr/bin/bash", b"b" * 3000),
        ("usr/lib/systemd/systemd", b"s" * 2000),
        (f"{mod}/kernel/drivers/gpu/drm/amd/amdgpu.ko.xz", b"g" * 9000),
        (f"{mod}/kernel/drivers/nvme/host/nvme-apple.ko.xz", b"n" * 500),
        (f"{mod}/kernel/fs/xfs/xfs.ko.xz", b"x" * 1500),
        (f"{mod}/modules.dep", b"d" * 100),
        ("usr/lib/firmware/amdgpu/gc.bin.xz", b"f" * 7000),
        ("usr/lib/firmware/qcom/a.mbn", b"q" * 100),
        ("usr/lib/dracut/modules.txt", b"base\nostree\nbootc\n"),
    ])


class Report(unittest.TestCase):
    def setUp(self):
        self._td = tempfile.TemporaryDirectory()
        self.tmp = self._td.name
        tail = cpio([("etc/cmdline.d/x.conf", b"rd.x=1\n")])
        data = gzip.compress(fixture_cpio(), mtime=0) + b"\0" * 3 + tail
        self.initramfs = os.path.join(self.tmp, "initramfs.img")
        with open(self.initramfs, "wb") as f:
            f.write(data)
        self.kernel = os.path.join(self.tmp, "Image")
        with open(self.kernel, "wb") as f:
            f.write(fake_image())

    def tearDown(self):
        self._td.cleanup()

    def test_groups_and_classes(self):
        r = rep.report(self.initramfs, compress=False)
        groups = {(g["class"], g["group"]): g["size"] for g in r["groups"]}
        self.assertEqual(groups[("modules", "drivers/gpu/drm")], 9000)
        self.assertEqual(groups[("modules", "drivers/nvme/host")], 500)
        self.assertEqual(groups[("modules", "fs/xfs")], 1500)
        self.assertEqual(groups[("modules", "(not under kernel/)")], 100)
        self.assertEqual(groups[("firmware", "amdgpu")], 7000)
        self.assertEqual(groups[("firmware", "qcom")], 100)
        self.assertEqual(groups[("other", "usr/bin")], 3000)
        self.assertEqual(groups[("other", "usr/lib/systemd")], 2000)
        self.assertEqual(r["classes"]["modules"]["size"], 11100)
        self.assertEqual(r["initramfs"]["kernel_modules"], 3)
        # Largest first.
        self.assertEqual(r["groups"][0]["group"], "drivers/gpu/drm")
        self.assertEqual(r["largest"][0]["name"].split("/")[-1], "amdgpu.ko.xz")

    def test_archives_and_dracut_modules(self):
        r = rep.report(self.initramfs, compress=False)
        self.assertEqual(
            [a["format"] for a in r["archives"]], ["gzip+cpio", "cpio"]
        )
        # Small archives list their entries, so the summary shows them.
        self.assertEqual(r["archives"][1]["names"], ["etc/cmdline.d/x.conf"])
        self.assertEqual(r["dracut_modules"], ["base", "ostree", "bootc"])

    def test_compressed_sizes_match_the_blob_tool(self):
        r = rep.report(self.initramfs, self.kernel)
        c = r["initramfs"]["compressed"]
        with open(self.initramfs, "rb") as f:
            raws, _ = rep.blob.unpack_initramfs(f.read())
        iraw = b"".join(x + b"\0" * (-len(x) % 4) for x in raws)
        self.assertEqual(c["raw"], len(iraw))
        self.assertEqual(c["gzip"], len(rep.blob.gzip_once(iraw)))
        self.assertEqual(r["kernel"]["compressed"]["raw"], len(fake_image()))
        self.assertEqual(r["kernel"]["page_size"], "16k")

    def test_cli(self):
        js = os.path.join(self.tmp, "r.json")
        paths = os.path.join(self.tmp, "paths.txt")
        out = subprocess.run(
            [sys.executable, SCRIPT, self.initramfs, "--json", js,
             "--paths", paths, "--no-compress"],
            capture_output=True, text=True, check=True,
        ).stdout
        self.assertIn("top firmware groups:", out)
        self.assertIn("dracut modules (3): base ostree bootc", out)
        with open(js, encoding="utf-8") as f:
            self.assertNotIn("_all_files", json.load(f))
        with open(paths, encoding="utf-8") as f:
            lines = f.read().splitlines()
        self.assertIn(f"500\tusr/lib/modules/{KVER}/kernel/drivers/nvme/host/nvme-apple.ko.xz", lines)


class XzForM1n1(unittest.TestCase):
    """The xz stream shape m1n1's minlzlib accepts (xzstream.c, 1c6e5d89)."""

    def test_shape(self):
        # An empty input gives a stream with no block; an initramfs is never empty.
        for data in (b"a", os.urandom(200000), b"abc" * 100000):
            xz = rep.xz_for_m1n1(data)
            rep.check_xz_for_m1n1(xz)
            self.assertEqual(lzma.decompress(xz), data)

    def test_rejects_other_shapes(self):
        data = b"pinniped " * 1000
        crc64 = lzma.compress(data, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC64)
        with self.assertRaises(rep.blob.BlobError):
            rep.check_xz_for_m1n1(crc64)
        bcj = lzma.compress(
            data, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC32,
            filters=[{"id": lzma.FILTER_ARM}, {"id": lzma.FILTER_LZMA2}],
        )
        with self.assertRaises(rep.blob.BlobError):
            rep.check_xz_for_m1n1(bcj)
        with self.assertRaises(rep.blob.BlobError):
            rep.check_xz_for_m1n1(gzip.compress(data))


@unittest.skipIf(shutil.which("bash") is None, "needs bash")
class DropIn(unittest.TestCase):
    """The dracut drop-in parses as shell and keeps what a boot needs."""

    # Named in the base image's add_dracutmodules (20-bootc-base.conf).
    REQUIRED = ("kernel-modules", "dracut-systemd", "systemd-initrd", "base",
                "ostree", "bootc")

    def values(self, *files):
        paths = [os.path.join(DROPIN_DIR, f) for f in files]
        script = "".join(f'. "{p}"\n' for p in paths)
        script += (
            'printf "%s\\n" "${drivers-}" "${filesystems-}" '
            '"${omit_dracutmodules-}" "${add_drivers-}" "${hostonly-}"\n'
        )
        out = subprocess.run(
            ["bash", "-euc", script], capture_output=True, text=True, check=True
        ).stdout.split("\n")
        return [x.split() for x in out[:5]]

    def test_files(self):
        self.assertEqual(
            sorted(os.listdir(DROPIN_DIR)),
            ["90-pinniped-idevice.conf", "91-pinniped-idevice-no-netroot.conf"],
        )

    def test_exclusive_drivers_and_filesystems(self):
        drivers, fs, omit, add, hostonly = self.values(
            "90-pinniped-idevice.conf", "91-pinniped-idevice-no-netroot.conf"
        )
        # A non-empty drivers list is what turns off the generic module set.
        self.assertIn("nvme-apple", drivers)
        self.assertIn("dwc2", drivers)
        self.assertEqual(add, [])
        self.assertEqual(hostonly, [])  # left to the base image (hostonly=no)
        self.assertEqual(sorted(fs), ["erofs", "ext4", "overlay", "xfs"])
        self.assertEqual(len(drivers), len(set(drivers)))
        for mod in self.REQUIRED:
            self.assertNotIn(mod, omit)
        for mod in ("plymouth", "drm", "lvm", "crypt", "network", "nfs"):
            self.assertIn(mod, omit)

    def test_netroot_file_only_adds_network_omits(self):
        base = self.values("90-pinniped-idevice.conf")
        both = self.values(
            "90-pinniped-idevice.conf", "91-pinniped-idevice-no-netroot.conf"
        )
        self.assertEqual(base[0], both[0])
        self.assertEqual(base[1], both[1])
        self.assertNotIn("network", base[2])
        self.assertEqual(both[2][: len(base[2])], base[2])


if __name__ == "__main__":
    unittest.main()
