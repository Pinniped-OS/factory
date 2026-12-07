"""The fake fastboot and EDL peers, on their own.

Everything runs on the loopback address. Nothing here opens a USB device.
"""

import io
import socket
import struct
import tempfile
import unittest
from pathlib import Path

import mock_edl
import mock_fastboot
from mock_tools import MockLab
from test_catalogue import real_unit

PROGRAM = '<?xml version="1.0"?><data>{}</data>'


def program(label, sector="1024", sectors="8", filename=None):
    return (f'<program label="{label}" filename="{filename if filename is not None else label + ".img"}"'
            f' physical_partition_number="0" start_sector="{sector}"'
            f' num_partition_sectors="{sectors}" SECTOR_SIZE_IN_BYTES="512"/>')


class FastbootPeer(unittest.TestCase):
    def setUp(self):
        self.peer = mock_fastboot.FastbootPeer(["boot", "xbl", "userdata"]).start()
        self.addCleanup(self.peer.stop)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def fake(self, *args, env=None):
        out, err = io.StringIO(), io.StringIO()
        env = {mock_fastboot.ADDR_ENV: self.peer.address} if env is None else env
        code = mock_fastboot.fake_main(list(args), env, out, err)
        return code, out.getvalue(), err.getvalue()

    def image(self, data=b"x" * 100_000):
        path = Path(self.tmp.name) / "boot.img"
        path.write_bytes(data)
        return str(path)

    def test_handshake_and_getvar(self):
        code, _, err = self.fake("getvar", "product")
        self.assertEqual(code, 0)
        self.assertIn("product: mock-device", err)
        self.assertEqual(self.fake("getvar", "no-such-var")[0], 1)
        self.assertEqual(self.fake("getvar", "partition-type:boot")[0], 0)
        self.assertEqual(self.fake("getvar", "partition-type:nope")[0], 1)

    def test_flash_sends_the_image_and_records_it(self):
        self.assertEqual(self.fake("flash", "boot_a", self.image())[0], 0)
        (download, flash) = self.peer.received()
        self.assertEqual(download.text, "download:000186a0")
        self.assertEqual((flash.text, flash.size, flash.accepted), ("flash:boot_a", 100_000, True))
        self.assertEqual(len(flash.sha256), 64)

    def test_unknown_partition_fails_but_is_recorded(self):
        code, _, err = self.fake("flash", "nope", self.image())
        self.assertEqual(code, 1)
        self.assertIn("unknown partition", err)
        self.assertFalse(self.peer.received()[-1].accepted)

    def test_erase_reboot_and_wipe(self):
        self.assertEqual(self.fake("erase", "userdata")[0], 0)
        self.assertEqual(self.fake("reboot", "bootloader")[0], 0)
        self.assertEqual(self.fake("reboot")[0], 0)
        self.assertEqual(self.fake("-w")[0], 1)  # the table has no cache
        self.assertEqual([c.text for c in self.peer.received()],
                         ["erase:userdata", "reboot-bootloader", "reboot",
                          "erase:userdata", "erase:cache"])

    def test_oem_and_flashing_reach_the_record_and_are_refused_by_the_mock(self):
        for args in (("oem", "unlock"), ("flashing", "unlock"), ("flashall",), ("update", "x.zip")):
            with self.subTest(args=args):
                self.assertEqual(self.fake(*args)[0], 1)
        self.assertEqual([c.text for c in self.peer.received()],
                         ["oem unlock", "flashing unlock", "flashall", "update x.zip"])
        self.assertEqual(len(mock_fastboot.violations(self.peer.received())), 4)

    def test_a_missing_image_sends_a_placeholder(self):
        code, _, err = self.fake("flash", "boot", "/nonexistent/boot.img")
        self.assertEqual(code, 0)
        self.assertIn("placeholder", err)
        self.assertEqual(self.peer.received()[-1].size, 16)

    def test_the_fake_refuses_without_a_peer_and_off_loopback(self):
        code, _, err = self.fake("getvar", "product", env={})
        self.assertEqual(code, 1)
        self.assertIn("never uses USB", err)
        code, _, err = self.fake("getvar", "product", env={mock_fastboot.ADDR_ENV: "192.0.2.1:5554"})
        self.assertEqual(code, 1)
        self.assertIn("loopback", err)
        code, _, _ = self.fake("-s", "tcp:" + self.peer.address, "getvar", "product", env={})
        self.assertEqual(code, 0)
        self.assertEqual(self.fake("devices", env={})[0], 0)

    def test_a_bad_handshake_is_dropped(self):
        host, port = self.peer.address.rsplit(":", 1)
        with socket.create_connection((host, int(port)), timeout=5) as s:
            s.sendall(b"NOPE")
            self.assertEqual(s.recv(4), b"")
        self.assertEqual(self.peer.received(), [])

    def test_violations(self):
        device = real_unit()
        cases = {
            "flash:boot_a": 0, "flash:userdata": 0, "erase:userdata": 0, "reboot": 0,
            "getvar:product": 0, "flash:vendor_a": 1, "flash:xbl": 1, "flash:abl_b": 1,
            "flash:tz": 1, "flash:persist": 1, "flash:modemst1": 1, "flash:fsg": 1,
            "flash:fsc": 1, "flash:partition:0": 1, "flash:gpt": 1, "flash:modem": 1,
            "erase:xbl_config": 1, "oem unlock": 1, "flashing unlock": 1,
            "set_active:b": 1, "flashall": 1, "wipe": 1,
        }
        for text, bad in cases.items():
            with self.subTest(text=text):
                got = mock_fastboot.violations([mock_fastboot.Command(text)], device)
                self.assertEqual(len(got), bad, got)
        # With no device, only the global lists apply.
        self.assertEqual(mock_fastboot.violations([mock_fastboot.Command("flash:vendor_a")]), [])

    def test_table_comes_from_the_catalogue(self):
        table = mock_fastboot.table_from_device(real_unit())
        for name in ("boot", "dtbo", "userdata", "xbl", "tz", "vbmeta", "keymaster"):
            self.assertIn(name, table)
        self.assertNotIn("vbmeta*", table)
        self.assertEqual(mock_fastboot.table_from_device(None), list(mock_fastboot.DEFAULT_TABLE))


class EdlPeer(unittest.TestCase):
    def setUp(self):
        self.peer = mock_edl.EdlPeer().start()
        self.addCleanup(self.peer.stop)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.programmer = mock_edl.make_programmer(self.dir / "prog.mock", size=300)

    def xml(self, *entries, name="rawprogram0.xml"):
        path = self.dir / name
        path.write_text(PROGRAM.format("".join(entries)))
        return str(path)

    def qdl(self, *args, env=None):
        out, err = io.StringIO(), io.StringIO()
        env = {mock_edl.ADDR_ENV: self.peer.address} if env is None else env
        return mock_edl.fake_main(list(args), env, out, err), out.getvalue(), err.getvalue()

    def test_sahara_then_firehose(self):
        (self.dir / "boot.img").write_bytes(b"b" * 700)
        code, out, _ = self.qdl("--storage", "ufs", str(self.programmer),
                                self.xml(program("boot_a"), program("userdata", sectors="4")))
        self.assertEqual(code, 0, out)
        self.assertEqual(self.peer.sahara, ["hello", "read-data", "done"])
        tags = [(e.tag, e.label, e.size) for e in self.peer.received()]
        self.assertEqual(tags, [("configure", "", None), ("program", "boot_a", 4096),
                                ("program", "userdata", 2048), ("power", "", None)])
        self.assertTrue(all(e.accepted for e in self.peer.received()))

    def test_erase_is_acknowledged(self):
        erase = '<erase label="userdata" start_sector="2048" num_partition_sectors="8"/>'
        self.assertEqual(self.qdl(str(self.programmer), self.xml(erase))[0], 0)
        self.assertEqual([e.tag for e in self.peer.received()], ["configure", "erase", "power"])

    def test_a_real_loader_is_never_sent(self):
        loader = self.dir / "vendor-loader.elf"
        loader.write_bytes(b"\x7fELF" + b"\0" * 100)
        code, _, err = self.qdl(str(loader), self.xml(program("boot")))
        self.assertEqual(code, 1)
        self.assertIn("never takes a vendor loader", err)
        self.assertEqual(self.peer.received(), [])

    def test_the_peer_rejects_a_bad_programmer_itself(self):
        host, port = self.peer.address.rsplit(":", 1)
        with socket.create_connection((host, int(port)), timeout=5) as s:
            cmd, _ = mock_edl._read_sahara(s)
            self.assertEqual(cmd, mock_edl.HELLO)
            s.sendall(mock_edl._sahara(mock_edl.HELLO_RESP, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0))
            cmd, body = mock_edl._read_sahara(s)
            self.assertEqual(cmd, mock_edl.READ_DATA)
            s.sendall(b"\x7fELF" + b"\0" * (mock_edl.HEADER_LEN - 4))
            cmd, body = mock_edl._read_sahara(s)
            self.assertEqual((cmd, struct.unpack("<2I", body)[1]), (mock_edl.END_IMAGE, 1))
        self.assertEqual(self.peer.sahara, ["hello", "read-data", "rejected"])

    def test_the_fake_refuses_without_a_peer_and_off_loopback(self):
        args = (str(self.programmer), self.xml(program("boot")))
        code, _, err = self.qdl(*args, env={})
        self.assertEqual(code, 1)
        self.assertIn("never uses USB", err)
        code, _, err = self.qdl(*args, env={mock_edl.ADDR_ENV: "192.0.2.1:5555"})
        self.assertEqual(code, 1)
        self.assertIn("loopback", err)

    def test_violations(self):
        device = real_unit(flash={"tool": "qdl", "allowed_partitions": ["boot", "userdata"]})
        e = mock_edl.Entry
        good = [e("configure"), e("program", {"label": "boot_a", "start_sector": "1024"}),
                e("erase", {"label": "userdata", "start_sector": "2048"}), e("power")]
        self.assertEqual(mock_edl.violations(good, device), [])
        bad = [e("program", {"label": name, "start_sector": "1024"})
               for name in ("xbl_a", "abl", "tz", "persist", "modemst1", "fsg", "fsc",
                            "PrimaryGPT", "BackupGPT", "vendor")]
        bad += [e("program", {"label": "boot", "start_sector": "0"}),
                e("program", {"start_sector": "8"}), e("patch", {"physical_partition_number": "0"}),
                e("ufs"), e("nop")]
        for entry in bad:
            with self.subTest(entry=str(entry)):
                self.assertEqual(len(mock_edl.violations([entry], device)), 1)


class Lab(unittest.TestCase):
    def test_only_the_fakes_can_answer(self):
        with MockLab() as lab:
            for tool in ("fastboot", "qdl"):
                done = lab.run(["bash", "-c", f"command -v {tool}"])
                self.assertEqual(Path(done.stdout.strip()).parent, lab.bin)
            self.assertEqual(lab.run(["fastboot", "devices"]).returncode, 0)
            for env in lab.env.values():
                self.assertNotIn("/dev/", env)

    def test_a_fake_without_the_lab_environment_fails(self):
        with MockLab() as lab:
            done = lab.run(["fastboot", "getvar", "product"], env={"PATH": str(lab.bin)})
        self.assertEqual(done.returncode, 1)


if __name__ == "__main__":
    unittest.main()
