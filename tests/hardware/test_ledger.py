"""The results ledger and the nonce line."""

import io
import json
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import ledger
import nonce
from test_catalogue import real_unit

HERE = Path(__file__).resolve().parent
DIGEST = "sha256:" + "ab" * 32
OTHER = "sha256:" + "cd" * 32


def record(**changes):
    r = {
        "schema": "pinniped-hw-result/1",
        "image_digest": DIGEST,
        "device_id": "qemu-x86_64",
        "substrate": "qemu-virt",
        "runner": "qemu",
        "nonce": nonce.generate(),
        "nonce_seen_on": ["serial", "kmsg"],
        "started_at": "2026-12-01T10:00:00Z",
        "finished_at": "2026-12-01T10:05:00Z",
        "target_level": "L4",
        "levels": {"L0": "pass", "L1": "pass", "L2": "pass", "L3": "pass",
                   "L4": "pass", "L5": "skip", "L6": "skip"},
        "result": "pass",
    }
    r.update(changes)
    return r


def levels(*outcomes):
    names = ["L0", "L1", "L2", "L3", "L4", "L5", "L6"]
    return dict(zip(names, list(outcomes) + ["skip"] * (7 - len(outcomes))))


class Records(unittest.TestCase):
    def test_good_records(self):
        self.assertEqual(ledger.check_record(record()), [])
        failed = record(levels=levels("pass", "pass", "fail"), result="fail", nonce_seen_on=[])
        self.assertEqual(ledger.check_record(failed), [])
        # A manual run that couldn't see the firmware stage.
        self.assertEqual(ledger.check_record(record(levels=levels("skip", "skip", "pass", "pass", "pass"))), [])
        errored = record(levels=levels("pass", "skip"), result="error")
        self.assertEqual(ledger.check_record(errored), [])

    def test_bad_records(self):
        cases = {
            "digest": record(image_digest="sha256:abc"),
            "nonce": record(nonce="xyz"),
            "time format": record(started_at="2026-12-01 10:00"),
            "time order": record(started_at="2026-12-01T11:00:00Z"),
            "pass above fail": record(levels=levels("pass", "fail", "pass", "pass", "pass"), result="fail"),
            "above target": record(target_level="L3", levels=levels("pass", "pass", "pass", "pass", "pass")),
            "L4 without nonce": record(nonce_seen_on=[]),
            "L5 without L4": record(target_level="L5", levels=levels("pass", "pass", "pass", "pass", "skip", "pass")),
            "pass with failure": record(levels=levels("pass", "pass", "pass", "fail"), result="pass"),
            "pass short of target": record(levels=levels("pass", "pass", "pass", "pass", "skip")),
            "fail with no failure": record(result="fail"),
            "unknown runner": record(runner="robot"),
            "unknown substrate": record(substrate="vm"),
            "qemu claims hardware": record(substrate="hardware"),
            "emulator claims hardware": record(runner="emulator", substrate="hardware"),
            "lab on qemu": record(runner="lab", substrate="qemu-soc"),
            "unknown key": record(extra=1),
            "missing level": record(levels={"L0": "pass"}),
        }
        for label, r in cases.items():
            with self.subTest(label):
                self.assertTrue(ledger.check_record(r))


class AppendOnly(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name) / "ledger"

    def tearDown(self):
        self.tmp.cleanup()

    def test_append_chains_and_verifies(self):
        a, b = record(), record()
        path = ledger.append(self.dir, a)
        self.assertEqual(path.name, "sha256-" + "ab" * 32 + ".jsonl")
        ledger.append(self.dir, b)
        ledger.append(self.dir, record(image_digest=OTHER))
        lines = path.read_text().splitlines()
        self.assertEqual(len(lines), 2)
        self.assertIsNone(json.loads(lines[0])["prev"])
        self.assertTrue(json.loads(lines[1])["prev"].startswith("sha256:"))
        problems, records = ledger.verify(self.dir)
        self.assertEqual(problems, [])
        self.assertEqual(len(records), 3)

    def test_refuses_reused_nonce_and_preset_prev(self):
        a = record()
        ledger.append(self.dir, a)
        with self.assertRaisesRegex(ledger.LedgerError, "already in the ledger"):
            ledger.append(self.dir, record(nonce=a["nonce"], image_digest=OTHER))
        with self.assertRaisesRegex(ledger.LedgerError, "prev"):
            ledger.append(self.dir, record(prev=None))

    def test_refuses_invalid_record_and_writes_nothing(self):
        with self.assertRaises(ledger.LedgerError):
            ledger.append(self.dir, record(result="fail"))
        self.assertFalse(self.dir.exists())

    def test_edited_line_is_detected_and_blocks_appends(self):
        path = ledger.append(self.dir, record())
        ledger.append(self.dir, record())
        lines = path.read_text().splitlines()
        first = json.loads(lines[0])
        first["result"] = "error"
        lines[0] = ledger.canonical(first)
        path.write_text("\n".join(lines) + "\n")
        problems, _ = ledger.verify(self.dir)
        self.assertTrue(any("was edited" in p for p in problems), problems)
        with self.assertRaisesRegex(ledger.LedgerError, "fails verify"):
            ledger.append(self.dir, record())

    def test_removed_line_is_detected(self):
        path = ledger.append(self.dir, record())
        ledger.append(self.dir, record())
        path.write_text(path.read_text().splitlines()[1] + "\n")
        problems, _ = ledger.verify(self.dir)
        self.assertTrue(problems)

    def test_cut_short_and_stray_files(self):
        path = ledger.append(self.dir, record())
        path.write_text(path.read_text().rstrip("\n"))
        (self.dir / "notes.txt").write_text("x")
        problems, _ = ledger.verify(self.dir)
        self.assertEqual(len(problems), 2, problems)

    def test_wrong_file_for_digest(self):
        path = ledger.append(self.dir, record())
        path.rename(ledger.file_for(self.dir, OTHER))
        problems, _ = ledger.verify(self.dir)
        self.assertTrue(any("file name" in p for p in problems), problems)

    def test_hardware_runs_need_a_catalogue_entry(self):
        r = record(runner="manual", device_id="example-sdm845-phone", substrate="hardware")
        with self.assertRaisesRegex(ledger.LedgerError, "catalogue"):
            ledger.append(self.dir, r)
        with self.assertRaisesRegex(ledger.LedgerError, "no device"):
            ledger.append(self.dir, record(runner="lab", device_id="nope", substrate="hardware"), HERE / "devices")
        with self.assertRaisesRegex(ledger.LedgerError, "does not match the catalogue"):
            ledger.append(self.dir, dict(r, substrate="qemu-soc"), HERE / "devices")
        ledger.append(self.dir, r, HERE / "devices")

    def test_only_hardware_passes_count_for_the_gate(self):
        cat = Path(self.tmp.name) / "catalogue"
        cat.mkdir()
        (cat / "test-phone.yaml").write_text(json.dumps(real_unit()))
        shutil.copy(HERE / "devices/example-sdm845-phone.yaml", cat)
        hw = record(runner="manual", device_id="test-phone", substrate="hardware")
        failed_hw = dict(hw, nonce=nonce.generate(), levels=levels("pass", "fail"),
                         nonce_seen_on=[], result="fail")
        example = dict(hw, nonce=nonce.generate(), device_id="example-sdm845-phone")
        virt = record()
        soc = record(runner="emulator", substrate="qemu-soc")
        for r in (hw, failed_hw, example, virt, soc):
            ledger.append(self.dir, r, cat)
        ledger.append(self.dir, record(image_digest=OTHER, runner="lab", substrate="hardware",
                                       device_id="test-phone"), cat)
        self.assertEqual([ledger.counts_for_hardware_gate(r)
                          for r in (hw, failed_hw, example, virt, soc)],
                         [True, False, False, False, False])
        passes = ledger.hardware_passes(self.dir, DIGEST)
        self.assertEqual([r["nonce"] for r in passes], [hw["nonce"]])
        # A passing emulator run alone gives the gate nothing.
        self.assertEqual(ledger.hardware_passes(self.dir, "sha256:" + "ef" * 32), [])

    def test_cli(self):
        rec = Path(self.tmp.name) / "r.json"
        rec.write_text(json.dumps(record()))
        with mock.patch("sys.stdout", io.StringIO()), mock.patch("sys.stderr", io.StringIO()) as err:
            self.assertEqual(ledger.main(["append", str(self.dir), str(rec)]), 0)
            self.assertEqual(ledger.main(["append", str(self.dir), str(rec)]), 1)
            self.assertIn("already in the ledger", err.getvalue())
            self.assertEqual(ledger.main(["verify", str(self.dir)]), 0)


class NonceLine(unittest.TestCase):
    def setUp(self):
        self.n = nonce.generate()
        self.line = nonce.line(self.n, "cmdline", DIGEST)

    def test_format(self):
        self.assertEqual(len(self.n), 32)
        self.assertNotEqual(self.n, nonce.generate())
        self.assertLessEqual(len(self.line), 79)
        self.assertEqual(nonce.cmdline_arg(self.n), "pinniped.nonce=" + self.n)
        with self.assertRaises(ValueError):
            nonce.cmdline_arg("x; rm")

    def test_found_on_every_channel_with_prefixes(self):
        captures = {
            "serial": f"U-Boot 2026.01\n[    5.120000] pinniped: {self.line}\nlogin:",
            "kmsg": f"<6>[    5.120000] {self.line}\n",
            "tty1": f"Pinniped OS\n{self.line}\n",
        }
        c = nonce.check(captures, DIGEST, expected=self.n, required=["serial", "kmsg", "tty1"])
        self.assertTrue(c.ok, c.problems)
        self.assertEqual(c.seen_on, ["serial", "kmsg", "tty1"])
        self.assertEqual(c.nonce, self.n)

    def test_previous_deployment_is_caught(self):
        old = nonce.line(self.n, "cmdline", OTHER)
        c = nonce.check({"serial": old}, DIGEST, expected=self.n)
        self.assertFalse(c.ok)
        self.assertIn("another deployment", c.problems[0])

    def test_stale_nonce_is_caught(self):
        c = nonce.check({"serial": nonce.line(nonce.generate(), "cmdline", DIGEST)}, DIGEST, expected=self.n)
        self.assertFalse(c.ok)

    def test_boot_id_mode_needs_a_new_nonce(self):
        text = nonce.line(self.n, "boot", DIGEST)
        self.assertTrue(nonce.check({"serial": text}, DIGEST).ok)
        self.assertFalse(nonce.check({"serial": text}, DIGEST, used={self.n}).ok)
        # A boot-id line is not accepted when the run passed its own nonce.
        self.assertFalse(nonce.check({"serial": text}, DIGEST, expected=self.n).ok)

    def test_two_boots_in_one_capture_and_missing_channels(self):
        two = self.line + "\n" + nonce.line(nonce.generate(), "cmdline", DIGEST)
        self.assertFalse(nonce.check({"serial": two}, DIGEST, expected=self.n).ok)
        c = nonce.check({"serial": self.line, "tty1": ""}, DIGEST, expected=self.n, required=["tty1"])
        self.assertFalse(c.ok)
        self.assertEqual(c.seen_on, ["serial"])
        self.assertFalse(nonce.check({}, DIGEST, expected=self.n).ok)

    def test_check_feeds_a_valid_record(self):
        c = nonce.check({"serial": self.line, "kmsg": self.line}, DIGEST, expected=self.n)
        r = record(nonce=c.nonce, nonce_seen_on=c.seen_on)
        self.assertEqual(ledger.check_record(r), [])


if __name__ == "__main__":
    unittest.main()
