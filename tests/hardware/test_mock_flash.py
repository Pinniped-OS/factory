"""The flash wrapper and the repo's flash scripts, run against the mock peers.

test_flash.py checks the wrapper with a runner that only records the
command. Here the runner really executes it, with the fake fastboot and qdl
first on PATH, so what the peers record is what would have crossed the wire.
Nothing here reaches a real device.
"""

import contextlib
import io
import json
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

import flash
import ledger
import mock_tools
from mock_tools import MockLab
from test_catalogue import real_unit
from test_flash import PROGRAM, entry

HERE = Path(__file__).resolve().parent
FORBIDDEN = ["xbl", "xbl_config", "xbl_a", "abl", "abl_b", "tz", "persist",
             "modemst1", "modemst2", "fsg", "fsc"]
WHOLE_LUN = ["partition:0", "partition:4", "gpt", "PrimaryGPT", "BackupGPT", "lun0"]


class WrapperAgainstFastboot(unittest.TestCase):
    def setUp(self):
        self.lab = MockLab(real_unit()).__enter__()
        self.addCleanup(self.lab.__exit__, None, None, None)
        self.image = self.lab.dir / "boot.img"
        self.image.write_bytes(b"i" * 4096)

    def go(self, command, execute=False, device=None):
        out = io.StringIO()
        code = flash.run(device or self.lab.device, command, execute,
                         runner=self.lab.runner, confirm=lambda _id: True, out=out)
        return code, out.getvalue()

    def test_dry_run_is_the_default_and_sends_nothing(self):
        code, out = self.go(["fastboot", "flash", "boot_a", str(self.image)])
        self.assertEqual(code, 0)
        self.assertIn("dry run", out)
        self.assertEqual(self.lab.received(), [])

    def test_allowed_partitions_reach_the_peer(self):
        for part in ("boot_a", "boot_b", "boot", "dtbo", "userdata"):
            with self.subTest(part=part):
                code, _ = self.go(["fastboot", "flash", part, str(self.image)], execute=True)
                self.assertEqual(code, 0)
        flashed = [(c.text, c.size) for c in self.lab.fastboot.received() if c.verb == "flash"]
        self.assertEqual(flashed, [("flash:boot_a", 4096), ("flash:boot_b", 4096),
                                   ("flash:boot", 4096), ("flash:dtbo", 4096),
                                   ("flash:userdata", 4096)])
        self.assertEqual(self.lab.violations(), [])

    def test_erase_and_wipe_of_allowed_partitions(self):
        device = real_unit(flash={"tool": "fastboot",
                                  "allowed_partitions": ["boot", "userdata", "cache", "metadata"]})
        with MockLab(device) as lab:
            out = io.StringIO()
            for command in (["fastboot", "erase", "userdata"], ["fastboot", "-w", "reboot"]):
                flash.run(device, command, True, runner=lab.runner, confirm=lambda _: True, out=out)
            self.assertEqual([c.text for c in lab.fastboot.received()],
                             ["erase:userdata", "erase:userdata", "erase:cache", "reboot"])
            self.assertNotIn("refused", out.getvalue())
        self.assertEqual(mock_tools.mock_fastboot.violations(lab.fastboot.received(), device), [])

    def test_forbidden_and_whole_lun_writes_never_reach_the_peer(self):
        for part in FORBIDDEN + WHOLE_LUN:
            for verb in (["flash", part, str(self.image)], ["erase", part]):
                for execute in (False, True):
                    with self.subTest(command=verb, execute=execute):
                        code, out = self.go(["fastboot", *verb], execute)
                        self.assertEqual(code, 2)
                        self.assertIn("refused", out)
        self.assertEqual(self.lab.received(), [])

    def test_partitions_off_the_allowlist_never_reach_the_peer(self):
        for part in ("vendor", "system", "modem", "vbmeta_a", "keymaster", "misc"):
            with self.subTest(part=part):
                self.assertEqual(self.go(["fastboot", "flash", part, str(self.image)], True)[0], 2)
        self.assertEqual(self.lab.received(), [])

    def test_never_automated_commands_never_reach_the_peer(self):
        for command in (["flashing", "unlock"], ["oem", "unlock"], ["flashall"],
                        ["update", "x.zip"], ["--set-active=b", "reboot"]):
            with self.subTest(command=command):
                self.assertEqual(self.go(["fastboot", *command], True)[0], 2)
        self.assertEqual(self.lab.received(), [])

    def test_wrapper_checks_stop_at_the_wrapper_not_the_peer(self):
        # The same forbidden write, sent past the wrapper, does reach the
        # peer and shows as a violation. This is what the other tests rely on.
        done = self.lab.run(["fastboot", "flash", "xbl_a", str(self.image)])
        self.assertEqual(done.returncode, 0)
        self.assertEqual(len(self.lab.violations()), 1)
        self.assertIn("xbl_a", self.lab.violations()[0])


class WrapperAgainstEdl(unittest.TestCase):
    def setUp(self):
        self.device = real_unit(id="test-qdl", flash={"tool": "qdl", "allowed_partitions": ["boot", "userdata"]})
        self.lab = MockLab(self.device).__enter__()
        self.addCleanup(self.lab.__exit__, None, None, None)

    def xml(self, name, *entries):
        path = self.lab.dir / name
        path.write_text(PROGRAM.format("".join(entries)))
        return str(path)

    def go(self, *xml_files, execute=True):
        out = io.StringIO()
        code = flash.run(self.device, ["qdl", str(self.lab.programmer), *xml_files], execute,
                         runner=self.lab.runner, confirm=lambda _id: True, out=out)
        return code, out.getvalue()

    def test_allowed_entries_reach_the_peer(self):
        code, out = self.go(self.xml("ok.xml", entry("boot_a"), entry("userdata")))
        self.assertEqual(code, 0, out)
        labels = [e.label for e in self.lab.edl.received() if e.tag == "program"]
        self.assertEqual(labels, ["boot_a", "userdata"])
        self.assertEqual(self.lab.edl.sahara, ["hello", "read-data", "done"])
        self.assertEqual(self.lab.violations(), [])

    def test_dry_run_sends_nothing(self):
        self.assertEqual(self.go(self.xml("ok.xml", entry("boot_a")), execute=False)[0], 0)
        self.assertEqual(self.lab.edl.received(), [])
        self.assertEqual(self.lab.edl.sahara, [])

    def test_forbidden_entries_never_reach_the_peer(self):
        bad = [entry(n) for n in ("xbl_a", "abl", "tz", "persist", "modemst1", "fsg", "fsc", "vendor")]
        bad += [entry("PrimaryGPT", sector="0"), entry("BackupGPT", sector="31"),
                entry("boot", sector="0"), entry("userdata", tag="erase", sector="0"),
                '<patch physical_partition_number="0" start_sector="1" byte_offset="0" size_in_bytes="8"/>',
                '<program filename="x.img" start_sector="8" num_partition_sectors="8"/>',
                '<ufs bNumberLU="1"/>']
        for i, e in enumerate(bad):
            with self.subTest(entry=e):
                self.assertEqual(self.go(self.xml(f"bad{i}.xml", entry("boot_a"), e))[0], 2)
        self.assertEqual(self.lab.edl.received(), [])
        self.assertEqual(self.lab.edl.sahara, [])


class ScriptsAgainstMocks(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def script(self, name, body):
        path = self.root / name
        path.write_text("#!/bin/bash\nset -euo pipefail\n" + body)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        subprocess.run(["git", "-C", str(self.root), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(self.root), "add", "-A"], check=True)
        return path

    def check(self):
        return mock_tools.check_scripts(self.root, HERE / "devices")

    def test_the_repo_is_clean_and_every_script_found_is_checked(self):
        scripts = mock_tools.flash_scripts(mock_tools.ROOT)
        # No flash script exists yet (the SDM845 script is #80, the razr+ one
        # is #136). When one lands it is found here and run against the mocks.
        for rel in scripts:
            self.assertFalse(rel.startswith("tests/hardware/"), rel)
        self.assertEqual(mock_tools.check_scripts(mock_tools.ROOT), [])
        self.assertNotIn("toolbox/bringup/tests/smoke.sh", scripts)

    def test_a_good_script_passes(self):
        self.script("good.sh", "fastboot getvar product\n"
                               "fastboot flash boot_a boot.img\nfastboot flash dtbo dtbo.img\n"
                               "fastboot reboot\n")
        self.assertEqual(mock_tools.flash_scripts(self.root), ["good.sh"])
        self.assertEqual(self.check(), [])

    def test_a_bad_script_is_caught(self):
        self.script("bad.sh", "fastboot flash boot_a boot.img\nfastboot flash xbl_a xbl.img\n")
        problems = self.check()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("bad.sh", problems[0])
        self.assertIn("xbl_a", problems[0])

    def test_what_the_lint_cannot_see_the_mock_still_catches(self):
        # The partition is a variable, waived for the lint. It is tz at run time.
        self.script("var.sh", 'part=tz\nfastboot flash "$part" tz.img  # hw-lint: allow picked by hand\n')
        self.assertEqual(mock_tools.flash_lint.lint_text("var.sh", (self.root / "var.sh").read_text(),
                                                         self.root), [])
        problems = self.check()
        self.assertTrue(any("flash:tz" in p and "global forbidden list" in p for p in problems), problems)

    def test_every_kind_of_bad_command_is_caught(self):
        cases = ["fastboot oem unlock", "fastboot flashing unlock", "fastboot flashall",
                 "fastboot erase persist", "fastboot flash partition:0 gpt.bin",
                 "fastboot flash modemst1 m.img", "fastboot flash fsg f.img",
                 "fastboot flash fsc f.img", "fastboot erase abl", "fastboot --set-active=b reboot"]
        for i, line in enumerate(cases):
            with self.subTest(line=line):
                self.script(f"case{i}.sh", line + "\n")
                self.assertTrue([p for p in self.check() if p.startswith(f"case{i}.sh")], line)

    def test_device_allowlist_is_applied_when_the_script_names_a_device(self):
        self.script("dev.sh", "# hw-mock: device=example-sdm845-phone\n"
                              "fastboot flash boot_a boot.img\nfastboot flash vendor_a v.img\n")
        problems = self.check()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("vendor_a", problems[0])
        self.assertIn("allowlist", problems[0])

    def test_a_qdl_script_is_run_against_the_edl_mock(self):
        mock_tools.mock_edl.make_programmer(self.root / "prog.mock")
        (self.root / "rawprogram.xml").write_text(PROGRAM.format(entry("boot_a") + entry("abl")))
        self.script("edl.sh", "qdl prog.mock rawprogram.xml\n")
        problems = self.check()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("abl", problems[0])

    def test_a_script_that_fails_against_the_mock_is_reported(self):
        self.script("fails.sh", "fastboot erase nope\n")
        self.assertTrue(any("exited 1" in p for p in self.check()))

    def test_scripts_with_dd_are_left_to_the_lint(self):
        self.script("sd.sh", "fastboot flash boot_a boot.img\ndd if=a.img of=/dev/sdz\n")
        self.assertEqual(mock_tools.flash_scripts(self.root), [])

    def test_read_only_fastboot_scripts_are_not_run(self):
        self.script("ro.sh", "fastboot --version\nfastboot getvar product\n")
        self.assertEqual(mock_tools.flash_scripts(self.root), [])


class MockLedgerRecord(unittest.TestCase):
    DIGEST = "sha256:" + "ab" * 32

    def record(self, **kw):
        return mock_tools.ledger_record(self.DIGEST, True, "2026-12-07T10:00:00Z",
                                        "2026-12-07T10:01:00Z", **kw)

    def test_record_is_valid_and_mock(self):
        r = self.record(notes="fastboot and qdl wrapper checks")
        self.assertEqual(ledger.check_record(r), [])
        self.assertEqual((r["substrate"], r["runner"]), ("mock", "mock"))
        self.assertFalse(ledger.counts_for_hardware_gate(r))
        self.assertEqual(ledger.check_record(
            mock_tools.ledger_record(self.DIGEST, False, "2026-12-07T10:00:00Z", "2026-12-07T10:01:00Z")), [])

    def test_a_mock_result_never_satisfies_the_gate(self):
        with tempfile.TemporaryDirectory() as d:
            ledger.append(d, self.record())
            problems, records = ledger.verify(d)
            self.assertEqual((problems, len(records)), ([], 1))
            self.assertEqual(ledger.hardware_passes(d, self.DIGEST), [])

    def test_mock_cannot_pose_as_anything_else(self):
        base = self.record()
        cases = {
            "mock runner on hardware": dict(base, substrate="hardware"),
            "mock substrate, manual runner": dict(base, runner="manual"),
            "mock substrate, lab runner": dict(base, runner="lab"),
            "mock substrate, qemu runner": dict(base, runner="qemu"),
            "above L0": dict(base, target_level="L1", levels=dict(base["levels"], L1="pass")),
            "claims a nonce": dict(base, nonce_seen_on=["serial"]),
        }
        for label, r in cases.items():
            with self.subTest(label):
                self.assertTrue(ledger.check_record(r))
        # And a hardware gate fed a forged mock record still refuses it.
        forged = dict(base, device_id="test-phone")
        self.assertFalse(ledger.counts_for_hardware_gate(forged))

    def test_cli_appends_a_mock_record(self):
        with tempfile.TemporaryDirectory() as d:
            rec = Path(d) / "rec.json"
            rec.write_text(json.dumps(self.record()))
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(ledger.main(["append", str(Path(d) / "ledger"), str(rec)]), 0)


if __name__ == "__main__":
    unittest.main()
