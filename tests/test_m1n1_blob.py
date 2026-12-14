"""The m1n1 blob builder (tools/idevice/pinniped-m1n1-blob), factory#277.

Every input is synthetic: a fake m1n1 (a block of filler bytes), a fake arm64
Image header, hand-built device trees and cpio archives. Nothing here is an
Apple file or comes from Hoolock. The tests check the layout m1n1 parses
(docs/idevice-m1n1-blob.md), the alignment of the payload, the size limits,
and the checksums in the manifest.

The ostree fixture follows the paths and options ostree writes
(ostree-sysroot-deploy.c at 91a4ea84: lines 2102-2150 for the BLS keys and
ostree= karg; get_kernel_from_tree_usrlib_modules for the boot checksum).
"""

import gzip
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "tools", "idevice", "pinniped-m1n1-blob")

_loader = importlib.machinery.SourceFileLoader("m1n1_blob", SCRIPT)
_spec = importlib.util.spec_from_loader("m1n1_blob", _loader)
blob_mod = importlib.util.module_from_spec(_spec)
_loader.exec_module(blob_mod)

M1N1_SIZE = 0x8000  # two 16 KiB pages of filler


def zstd_compress(data):
    """zstd bytes from Python 3.14 or the zstd command, else None."""
    try:
        from compression import zstd

        return zstd.compress(data)
    except ImportError:
        pass
    tool = shutil.which("zstd")
    if not tool:
        return None
    return subprocess.run(
        [tool, "-q", "-c"], input=data, capture_output=True, check=True
    ).stdout


def fake_m1n1(size=M1N1_SIZE):
    return bytes((i * 7 + 3) & 0xFF for i in range(size))


def fake_image(page_size="16k", body=b"pinniped test kernel " * 200):
    """An arm64 Image header (Documentation/arch/arm64/booting.rst) + body."""
    flags = {"4k": 1, "16k": 2}[page_size] << 1
    size = 64 + len(body)
    hdr = struct.pack(
        "<II QQQ QQQ 4s I",
        0x14000000,  # code0: a branch
        0,
        0,  # text_offset
        size,  # image_size
        flags,
        0,
        0,
        0,
        b"ARM\x64",
        0,
    )
    assert len(hdr) == 64
    return hdr + body


def fake_zboot(image):
    """An EFI zboot wrapper with a gzip payload, as Linux's zboot-header.S."""
    payload = gzip.compress(image, mtime=0)
    hdr = bytearray(0x100)
    hdr[0:2] = b"MZ"
    hdr[4:8] = b"zimg"
    struct.pack_into("<II", hdr, 8, len(hdr), len(payload))
    hdr[24:28] = b"gzip"
    return bytes(hdr) + payload


def fake_dtb(compatible, extra_prop=b""):
    """A minimal flattened device tree: a root node with one compatible."""
    strings = b"compatible\0"
    value = b"".join(c.encode() + b"\0" for c in compatible)
    st = struct.pack(">I", 1) + b"\0\0\0\0"  # BEGIN_NODE "" (padded)
    st += struct.pack(">III", 3, len(value), 0) + value + b"\0" * (-len(value) % 4)
    st += extra_prop
    st += struct.pack(">II", 2, 9)  # END_NODE, END
    off_rsv = 40
    rsv = b"\0" * 16
    off_struct = off_rsv + len(rsv)
    off_strings = off_struct + len(st)
    total = off_strings + len(strings)
    hdr = struct.pack(
        ">10I",
        0xD00DFEED,
        total,
        off_struct,
        off_strings,
        off_rsv,
        17,
        16,
        0,
        len(strings),
        len(st),
    )
    return hdr + rsv + st + strings


def cpio(entries):
    """A newc cpio archive (cpio(5)) with the given (name, data) files."""
    out = b""
    for ino, (name, data) in enumerate(entries + [("TRAILER!!!", b"")], 1):
        nb = name.encode() + b"\0"
        mode = 0o100644 if name != "TRAILER!!!" else 0
        fields = [ino, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(nb), 0]
        hdr = b"070701" + b"".join(b"%08X" % f for f in fields)
        out += hdr + nb + b"\0" * (-(len(hdr) + len(nb)) % 4)
        out += data + b"\0" * (-len(data) % 4)
    return out


def cpio_names(raw):
    """File names in a run of newc archives, in order."""
    names, p = [], 0
    while p < len(raw):
        if raw[p] == 0:
            p += 1
            continue
        hdr = raw[p : p + 110]
        filesize, namesize = int(hdr[54:62], 16), int(hdr[94:102], 16)
        name = raw[p + 110 : p + 110 + namesize - 1].decode()
        p += (110 + namesize + 3) & ~3
        p += (filesize + 3) & ~3
        if name != "TRAILER!!!":
            names.append(name)
    return names


def walk_like_m1n1(payload):
    """Split a payload the way m1n1's load_one_payload walks it.

    Written from the format, for the test: a variable runs to its newline, a
    DTB to its header's totalsize, a gzip stream to its end. Returns a list
    of (kind, bytes) and stops at four zero bytes.
    """
    parts, p = [], 0
    while True:
        head = payload[p : p + 4]
        if head == b"\0\0\0\0":
            parts.append(("end", b""))
            return parts, p + 4
        if head == b"\xd0\x0d\xfe\xed":
            (size,) = struct.unpack_from(">I", payload, p + 4)
            parts.append(("dtb", payload[p : p + size]))
            p += size
        elif head[:2] == b"\x1f\x8b":
            d = zlib.decompressobj(wbits=31)
            raw = d.decompress(payload[p:])
            assert d.eof
            parts.append(("gzip", raw))
            p = len(payload) - len(d.unused_data)
        else:
            eq = payload.index(b"=", p, p + 65)
            nl = payload.index(b"\n", eq, eq + 1026)
            parts.append(("var", payload[p:nl]))
            p = nl + 1


class Fixture:
    """Files for one build in a temporary directory."""

    def __init__(self, tmp):
        self.tmp = tmp
        self.m1n1 = self.write("m1n1.bin", fake_m1n1())
        self.image = fake_image()
        self.kernel = self.write("Image.gz", gzip.compress(self.image, mtime=0))
        self.cpio = cpio([("init", b"#!/bin/sh\necho hi\n"), ("etc/x", b"x")])
        self.initramfs = self.write("initramfs.gz", gzip.compress(self.cpio, mtime=0))
        self.dtbs = [
            self.write("t8015-d22.dtb", fake_dtb(["apple,d22", "apple,t8015"])),
            self.write("t8015-d20.dtb", fake_dtb(["apple,d20", "apple,t8015"])),
        ]
        self.out = os.path.join(tmp, "blob.bin")

    def write(self, name, data):
        path = os.path.join(self.tmp, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
        return path

    def args(self, *extra, cmdline="console=ttySAC0 quiet"):
        a = ["--m1n1", self.m1n1, "-o", self.out, "--kernel", self.kernel,
             "--initramfs", self.initramfs, "--cmdline", cmdline]
        for d in self.dtbs:
            a += ["--dtb", d]
        return a + list(extra)


def build(args):
    return blob_mod.build(blob_mod.parse_args(args))


class Base(unittest.TestCase):
    def setUp(self):
        self._td = tempfile.TemporaryDirectory()
        self.fx = Fixture(self._td.name)

    def tearDown(self):
        self._td.cleanup()

    def assertBlobError(self, args, text):
        with self.assertRaises(blob_mod.BlobError) as cm:
            build(args)
        self.assertIn(text, str(cm.exception))


class Layout(Base):
    def test_parts_in_order_and_back_to_back(self):
        blob, man = build(self.fx.args())
        segs = man["segments"]
        self.assertEqual(
            [s["kind"] for s in segs],
            ["m1n1", "variable", "dtb", "dtb", "kernel-gzip", "initramfs-gzip",
             "terminator"],
        )
        # No gaps: each part starts where the previous one ended.
        offset = 0
        for s in segs:
            self.assertEqual(s["offset"], offset, s["name"])
            offset += s["size"]
        self.assertEqual(offset, len(blob))

    def test_m1n1_untouched_at_start(self):
        blob, _ = build(self.fx.args())
        self.assertEqual(blob[:M1N1_SIZE], fake_m1n1())

    def test_m1n1_parses_every_part(self):
        blob, _ = build(self.fx.args())
        parts, end = walk_like_m1n1(blob[M1N1_SIZE:])
        self.assertEqual(end, len(blob) - M1N1_SIZE)
        kinds = [k for k, _ in parts]
        self.assertEqual(kinds, ["var", "dtb", "dtb", "gzip", "gzip", "end"])
        self.assertEqual(parts[0][1], b"chosen.bootargs=console=ttySAC0 quiet")
        with open(self.fx.dtbs[0], "rb") as f:
            self.assertEqual(parts[1][1], f.read())
        self.assertEqual(parts[3][1], self.fx.image)
        self.assertEqual(cpio_names(parts[4][1]), ["init", "etc/x"])

    def test_kernel_is_decompressed_then_one_gzip(self):
        # A gzip input is unpacked and packed again, so the result is the
        # same whatever compression the input used.
        a, _ = build(self.fx.args())
        self.fx.kernel = self.fx.write("Image", self.fx.image)
        b, _ = build(self.fx.args())
        self.assertEqual(a, b)

    def test_efi_zboot_kernel(self):
        self.fx.kernel = self.fx.write("vmlinuz", fake_zboot(self.fx.image))
        blob, man = build(self.fx.args())
        self.assertEqual(man["kernel"]["format"], "efi-zboot+gzip")
        parts, _ = walk_like_m1n1(blob[M1N1_SIZE:])
        self.assertEqual(parts[3][1], self.fx.image)

    def test_extra_cpio_joins_the_initramfs_stream(self):
        extra = self.fx.write("firmware.cpio", cpio([("vendorfw/test.bin", b"t")]))
        blob, man = build(self.fx.args("--extra-cpio", extra))
        parts, _ = walk_like_m1n1(blob[M1N1_SIZE:])
        gz = [p for k, p in parts if k == "gzip"]
        # Still one initramfs stream: m1n1 keeps only the last cpio it finds.
        self.assertEqual(len(gz), 2)
        self.assertEqual(cpio_names(gz[1]), ["init", "etc/x", "vendorfw/test.bin"])
        self.assertEqual(
            [a["source"] for a in man["initramfs"]["archives"]],
            ["initramfs", "firmware.cpio"],
        )

    @unittest.skipIf(zstd_compress(b"x") is None, "needs Python 3.14 or zstd")
    def test_fedora_shaped_initramfs(self):
        # dracut on Fedora 45 writes a zstd archive, then zero padding and a
        # small gzip archive (seen in monk:45's initramfs.img).
        tail = gzip.compress(cpio([("etc/tail", b"t")]), mtime=0)
        data = zstd_compress(self.fx.cpio) + b"\0" * 5 + tail
        self.fx.initramfs = self.fx.write("initramfs.img", data)
        blob, man = build(self.fx.args())
        parts, _ = walk_like_m1n1(blob[M1N1_SIZE:])
        self.assertEqual(cpio_names(parts[4][1]), ["init", "etc/x", "etc/tail"])
        self.assertEqual(
            [a["format"] for a in man["initramfs"]["archives"]],
            ["zstd+cpio", "gzip+cpio"],
        )

    @unittest.skipIf(zstd_compress(b"x") is None, "needs Python 3.14 or zstd")
    def test_zstd_frame_length(self):
        for data in (b"", b"a", os.urandom(300000), b"abc" * 100000):
            frame = zstd_compress(data)
            self.assertEqual(blob_mod.zstd_frame_length(frame + b"junk"), len(frame))


class Alignment(Base):
    def test_payload_starts_on_16k(self):
        _, man = build(self.fx.args())
        var = man["segments"][1]
        self.assertEqual(var["offset"] % 0x4000, 0)
        self.assertEqual(var["offset"], M1N1_SIZE)

    def test_unaligned_m1n1_refused(self):
        self.fx.m1n1 = self.fx.write("m1n1-odd.bin", fake_m1n1(M1N1_SIZE + 100))
        self.assertBlobError(self.fx.args(), "not a multiple of 0x4000")

    def test_no_zero_padding_inside_payload(self):
        # Four zero bytes end m1n1's walk, so none may appear between parts.
        blob, man = build(self.fx.args())
        for s in man["segments"][1:-1]:
            self.assertNotEqual(blob[s["offset"] : s["offset"] + 4], b"\0\0\0\0")
        self.assertEqual(blob[-4:], b"\0\0\0\0")


class Sizes(Base):
    def test_sizes_add_up(self):
        blob, man = build(self.fx.args())
        segs = man["segments"]
        self.assertEqual(sum(s["size"] for s in segs), len(blob))
        self.assertEqual(man["blob"]["size"], len(blob))
        self.assertEqual(man["blob"]["payload_size"], len(blob) - M1N1_SIZE)
        self.assertEqual(man["m1n1"]["size"], M1N1_SIZE)
        self.assertEqual(man["kernel"]["image_size"], len(self.fx.image))
        self.assertEqual(man["initramfs"]["uncompressed_size"], len(self.fx.cpio))

    def test_payload_limit(self):
        _, man = build(self.fx.args())
        limit = man["blob"]["payload_size"]
        build(self.fx.args("--max-payload", str(limit)))
        self.assertBlobError(
            self.fx.args("--max-payload", str(limit - 1)), "m1n1 loads at most"
        )

    def test_headroom_in_manifest(self):
        _, man = build(self.fx.args())
        b = man["blob"]
        self.assertEqual(b["max_payload"], 64 * 1024 * 1024)
        self.assertEqual(b["headroom"], b["max_payload"] - b["payload_size"])
        _, man = build(self.fx.args("--max-payload", str(b["payload_size"])))
        self.assertEqual(man["blob"]["headroom"], 0)

    def test_over_limit_says_by_how_much(self):
        _, man = build(self.fx.args())
        limit = man["blob"]["payload_size"] - 1000
        with self.assertRaises(blob_mod.BlobError) as cm:
            build(self.fx.args("--max-payload", str(limit)))
        msg = str(cm.exception)
        self.assertIn("over by 1000 bytes", msg)
        # Every part but m1n1 is listed with its size.
        for s in man["segments"][1:]:
            self.assertIn(f"{s['name']} {s['size']}", msg)

    def test_default_limit_is_64_mib(self):
        self.assertEqual(blob_mod.MAX_PAYLOAD, 64 * 1024 * 1024)

    def test_cmdline_limit(self):
        build(self.fx.args(cmdline="a" * 1024))
        self.assertBlobError(self.fx.args(cmdline="a" * 1025), "at most 1024")

    def test_cmdline_one_printable_line(self):
        self.assertBlobError(self.fx.args(cmdline="a\nb"), "one line")
        self.assertBlobError(self.fx.args(cmdline="café"), "printable ASCII")

    def test_dtb_size_must_match_header(self):
        self.fx.dtbs = [self.fx.write("bad.dtb", fake_dtb(["apple,x"]) + b"\0" * 8)]
        self.assertBlobError(self.fx.args(), "header says")


class Checksums(Base):
    def test_manifest_hashes_match(self):
        blob, man = build(self.fx.args())
        self.assertEqual(man["blob"]["sha256"], hashlib.sha256(blob).hexdigest())
        for s in man["segments"]:
            part = blob[s["offset"] : s["offset"] + s["size"]]
            self.assertEqual(hashlib.sha256(part).hexdigest(), s["sha256"], s["name"])
        self.assertEqual(man["m1n1"]["sha256"], hashlib.sha256(fake_m1n1()).hexdigest())

    def test_reproducible(self):
        a, _ = build(self.fx.args())
        b, _ = build(self.fx.args())
        self.assertEqual(a, b)

    def test_cli_writes_blob_and_manifest(self):
        r = subprocess.run(
            [sys.executable, SCRIPT] + self.fx.args(),
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(self.fx.out, "rb") as f:
            digest = hashlib.sha256(f.read()).hexdigest()
        self.assertEqual(r.stdout.split()[0], digest)
        with open(self.fx.out + ".json", encoding="utf-8") as f:
            man = json.load(f)
        self.assertEqual(man["blob"]["sha256"], digest)
        self.assertIn(f"headroom {man['blob']['headroom']} bytes", r.stderr)

    def test_cli_error_exits_1(self):
        r = subprocess.run(
            [sys.executable, SCRIPT] + self.fx.args("--max-payload", "10"),
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(r.returncode, 1)
        self.assertIn("m1n1 loads at most", r.stderr)
        self.assertFalse(os.path.exists(self.fx.out))


class Checks(Base):
    def test_page_size(self):
        build(self.fx.args("--page-size", "16k"))
        self.assertBlobError(self.fx.args("--page-size", "4k"), "16k pages")

    def test_not_a_kernel(self):
        self.fx.kernel = self.fx.write("junk", gzip.compress(b"no header here" * 10))
        self.assertBlobError(self.fx.args(), "not an arm64 Image")

    def test_needs_a_dtb(self):
        self.fx.dtbs = []
        self.assertBlobError(self.fx.args(), "no device tree")

    def test_dtb_compatibles_in_manifest(self):
        _, man = build(self.fx.args())
        self.assertEqual(
            man["dtbs"][0],
            {"name": "t8015-d22.dtb", "compatible": ["apple,d22", "apple,t8015"]},
        )


class OstreeEntry(Base):
    """A /boot laid out the way ostree writes it with --bootloader none."""

    OS = "default"

    def make_boot(self, csum=None):
        boot = os.path.join(self._td.name, "boot")
        kver = "7.3.6-300.fc45.aarch64"
        kernel = gzip.compress(self.fx.image, mtime=0)
        initrd = gzip.compress(self.fx.cpio, mtime=0)
        dtb_files = {
            "apple/t8015-d22.dtb": fake_dtb(["apple,d22", "apple,t8015"]),
            "apple/t8010-d10.dtb": fake_dtb(["apple,d10", "apple,t8010"]),
            "qcom/other.dtb": fake_dtb(["qcom,other"]),
        }
        h = hashlib.sha256(kernel + initrd)
        for name in sorted(dtb_files):  # apple/... then qcom/..., byte order
            h.update(dtb_files[name])
        real = h.hexdigest()
        csum = csum or real
        d = f"ostree/{self.OS}-{csum}"
        self.fx.write(f"boot/{d}/vmlinuz-{kver}", kernel)
        self.fx.write(f"boot/{d}/initramfs-{kver}.img", initrd)
        for name, data in dtb_files.items():
            self.fx.write(f"boot/{d}/dtb/{name}", data)
        options = f"root=UUID=0000 rw ostree=/ostree/boot.1/{self.OS}/{csum}/0"
        entry = self.fx.write(
            "boot/loader/entries/ostree-1.conf",
            (
                "title Pinniped OS 45 (ostree:0)\n"
                "version 1\n"
                f"options {options}\n"
                f"linux /boot/{d}/vmlinuz-{kver}\n"
                f"initrd /boot/{d}/initramfs-{kver}.img\n"
                f"fdtdir /boot/{d}/dtb\n"
            ).encode(),
        )
        return boot, entry, real

    def args(self, boot, entry, *extra):
        return ["--m1n1", self.fx.m1n1, "-o", self.fx.out,
                "--bls-entry", entry, "--boot-dir", boot] + list(extra)

    def test_builds_from_entry(self):
        boot, entry, csum = self.make_boot()
        blob, man = build(self.args(boot, entry))
        self.assertEqual(man["ostree"]["bootcsum"], csum)
        self.assertTrue(man["ostree"]["bootcsum_verified"])
        self.assertIn(f"ostree=/ostree/boot.1/{self.OS}/{csum}/0", man["cmdline"])
        # Default glob takes apple/*.dtb only, sorted.
        self.assertEqual(
            [d["name"] for d in man["dtbs"]], ["t8010-d10.dtb", "t8015-d22.dtb"]
        )
        parts, _ = walk_like_m1n1(blob[M1N1_SIZE:])
        self.assertTrue(parts[0][1].startswith(b"chosen.bootargs=root=UUID=0000"))

    def test_boot_partition_or_root(self):
        # Entry paths say /boot/ostree/... (bootc sets sysroot.bootprefix).
        # A separate /boot partition holds ostree/...; a root holds boot/...
        boot, entry, _ = self.make_boot()
        _, a = build(self.args(boot, entry))
        _, b = build(self.args(self._td.name, entry))
        self.assertEqual(a["blob"], b["blob"])

    def test_mismatched_files_refused(self):
        boot, entry, _ = self.make_boot(csum="0" * 64)
        self.assertBlobError(self.args(boot, entry), "different deployments")
        _, man = build(self.args(boot, entry, "--no-verify-bootcsum"))
        self.assertFalse(man["ostree"]["bootcsum_verified"])

    def test_cmdline_flag_refused_with_entry(self):
        boot, entry, _ = self.make_boot()
        with self.assertRaises(SystemExit):
            with open(os.devnull, "w") as null:
                stderr, sys.stderr = sys.stderr, null
                try:
                    blob_mod.parse_args(self.args(boot, entry, "--cmdline", "x"))
                finally:
                    sys.stderr = stderr


if __name__ == "__main__":
    unittest.main()
