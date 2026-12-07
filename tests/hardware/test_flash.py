"""The fastboot and qdl wrapper and the flash script lint.

No test here reaches a real fastboot or qdl: the wrapper is given a runner
that records the command, and the default runner raises.
"""

import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import flash
import flash_lint
from test_catalogue import EXAMPLE, real_unit

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent

PROGRAM = '<?xml version="1.0"?><data>{}</data>'


def entry(label, sector="1024", tag="program"):
    return (f'<{tag} label="{label}" filename="{label}.img" physical_partition_number="0"'
            f' start_sector="{sector}" num_partition_sectors="2048"/>')


class Wrapper(unittest.TestCase):
    def setUp(self):
        self.ran = []
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def go(self, device, command, execute=False, confirm=True):
        out = io.StringIO()
        code = flash.run(device, command, execute, runner=self.ran.append,
                         confirm=lambda _id: confirm, out=out)
        return code, out.getvalue()

    def xml(self, name, *entries):
        path = Path(self.tmp.name) / name
        path.write_text(PROGRAM.format("".join(entries)))
        return str(path)

    # Dry run

    def test_dry_run_is_the_default_and_runs_nothing(self):
        with mock.patch.object(subprocess, "run", side_effect=AssertionError("ran")):
            code, out = self.go(real_unit(), ["fastboot", "flash", "boot_a", "boot.img"])
        self.assertEqual(code, 0)
        self.assertIn("dry run", out)
        self.assertIn("command: fastboot flash boot_a boot.img", out)
        self.assertEqual(self.ran, [])

    def test_default_runner_refuses(self):
        with self.assertRaises(AssertionError):
            flash.run(real_unit(), ["fastboot", "devices"], True, confirm=lambda _: True,
                      out=io.StringIO())

    def test_forbidden_partitions_are_refused_even_in_dry_run(self):
        for part in ["abl", "abl_b", "xbl_config_a", "tz", "persist", "modemst1",
                     "fsg", "fsc", "partition:0", "vbmeta_a"]:
            for verb in ["flash", "erase", "format:ext4", "flash:raw"]:
                with self.subTest(verb=verb, part=part):
                    args = [verb, part] + (["x.img"] if verb.startswith("flash") else [])
                    code, out = self.go(real_unit(), ["fastboot", *args], execute=True)
                    self.assertEqual(code, 2)
                    self.assertIn("refused", out)
        self.assertEqual(self.ran, [])

    def test_partition_not_on_allowlist(self):
        code, out = self.go(real_unit(), ["fastboot", "flash", "system", "x.img"])
        self.assertEqual(code, 2)
        self.assertIn("allowlist", out)

    def test_never_automated_commands(self):
        for cmd in (["flashing", "unlock"], ["flashing", "lock"], ["oem", "unlock"],
                    ["flashall"], ["update", "x.zip"], ["set_active", "a"],
                    ["--set-active=b", "reboot"], ["wipe-super"], ["--weird", "devices"],
                    ["flash", "boot", "x.img", "reboot"], ["flash"], []):
            with self.subTest(cmd=cmd):
                code, _ = self.go(real_unit(), ["fastboot", *cmd], execute=True)
                self.assertEqual(code, 2)
        self.assertEqual(self.ran, [])

    def test_wipe_flag_counts_as_userdata_and_cache(self):
        code, out = self.go(real_unit(), ["fastboot", "-w", "flash", "boot", "x.img"])
        self.assertEqual(code, 2)
        self.assertIn("'cache' is not on", out)

    def test_options_before_the_command(self):
        code, out = self.go(real_unit(), ["fastboot", "-s", "PLACEHOLDER", "--slot=all",
                                          "flash", "dtbo", "dtbo.img"])
        self.assertEqual(code, 0, out)

    def test_other_tools_are_refused(self):
        for cmd in (["dd", "if=x", "of=/dev/sda"], ["sh", "-c", "fastboot flash abl x"]):
            code, _ = self.go(real_unit(), cmd)
            self.assertEqual(code, 2)

    def test_tool_must_match_the_catalogue(self):
        unit = real_unit(flash={"tool": "qdl", "allowed_partitions": ["boot"]})
        code, out = self.go(unit, ["fastboot", "flash", "boot", "x.img"])
        self.assertEqual(code, 2)
        self.assertIn("flashed with qdl", out)

    # Execute

    def test_execute_runs_an_allowlisted_write_on_a_ready_unit(self):
        code, out = self.go(real_unit(), ["fastboot", "flash", "boot", "x.img"], execute=True)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.ran, [["fastboot", "flash", "boot", "x.img"]])

    def test_execute_needs_confirmation(self):
        code, out = self.go(real_unit(), ["fastboot", "flash", "boot", "x.img"],
                            execute=True, confirm=False)
        self.assertEqual(code, 2)
        self.assertIn("not confirmed", out)
        self.assertEqual(self.ran, [])

    def test_tty_confirm_refuses_without_a_terminal(self):
        with mock.patch("sys.stdin", io.StringIO("test-phone\n")):
            self.assertFalse(flash._tty_confirm("test-phone"))

    def test_execute_refused_on_unready_units(self):
        cases = {
            "example": EXAMPLE,
            "hold": real_unit(hold=True),
            "backups": real_unit(backups_verified={"verified": False, "date": None}),
            "locks unchecked": real_unit(account_locks={"checked": False, "locks": []}),
            "locks present": real_unit(account_locks={"checked": True, "locks": ["frp"]}),
        }
        for label, unit in cases.items():
            with self.subTest(label):
                code, out = self.go(unit, ["fastboot", "flash", "boot", "x.img"], execute=True)
                self.assertEqual(code, 2)
                # The dry run of the same command is fine.
                self.assertEqual(self.go(unit, ["fastboot", "flash", "boot", "x.img"])[0], 0)
        self.assertEqual(self.ran, [])

    def test_read_only_commands_skip_backup_checks_but_not_hold(self):
        unready = real_unit(backups_verified={"verified": False, "date": None})
        self.assertEqual(self.go(unready, ["fastboot", "boot", "x.img"], execute=True)[0], 0)
        self.assertEqual(self.go(real_unit(hold=True), ["fastboot", "getvar", "all"], execute=True)[0], 2)
        self.assertEqual(self.ran, [["fastboot", "boot", "x.img"]])

    # qdl

    def qdl_unit(self):
        return real_unit(flash={"tool": "qdl", "allowed_partitions": ["boot", "rootfs"]})

    def test_qdl_allowlisted_program(self):
        x = self.xml("rawprogram0.xml", entry("boot_a"), entry("rootfs"),
                     '<read label="x" start_sector="0"/>')
        code, out = self.go(self.qdl_unit(), ["qdl", "--storage", "ufs", "prog.elf", x], execute=True)
        self.assertEqual(code, 0, out)
        self.assertEqual(len(self.ran), 1)

    def test_qdl_refusals(self):
        cases = {
            "forbidden": [self.xml("a.xml", entry("abl_a"))],
            "not allowed": [self.xml("b.xml", entry("system"))],
            "sector 0": [self.xml("c.xml", entry("boot", sector="0"))],
            "gpt": [self.xml("d.xml", entry("PrimaryGPT", sector="6"))],
            "no label": [self.xml("e.xml", entry(""))],
            "erase": [self.xml("f.xml", entry("", tag="erase"))],
            "patch": [self.xml("g.xml", '<patch label="x" start_sector="1"/>')],
            "provisioning": [self.xml("h.xml", '<ufs bLUNEnable="1"/>')],
            "missing file": [str(Path(self.tmp.name) / "nope.xml")],
            "no xml": [],
        }
        for label, xmls in cases.items():
            with self.subTest(label):
                code, _ = self.go(self.qdl_unit(), ["qdl", "prog.elf", *xmls], execute=True)
                self.assertEqual(code, 2)
        code, _ = self.go(self.qdl_unit(), ["qdl", "--finalize-provisioning", "prog.elf",
                                            self.xml("i.xml", entry("boot"))])
        self.assertEqual(code, 2)
        self.assertEqual(self.ran, [])

    # CLI

    def test_cli_with_a_private_catalogue(self):
        cat = Path(self.tmp.name) / "catalogue"
        cat.mkdir()
        (cat / "test-phone.yaml").write_text(json.dumps(real_unit()))
        with mock.patch.object(subprocess, "run", side_effect=AssertionError("ran")), \
                mock.patch("sys.stdout", io.StringIO()) as out:
            code = flash.main(["--catalogue", str(cat), "--device", "test-phone", "--",
                               "fastboot", "flash", "boot", "x.img"])
        self.assertEqual(code, 0)
        self.assertIn("dry run", out.getvalue())
        with mock.patch("sys.stderr", io.StringIO()):
            self.assertEqual(flash.main(["--catalogue", str(cat), "--device", "nope",
                                         "--", "fastboot", "devices"]), 1)


class Lint(unittest.TestCase):
    def lint(self, files):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            for name, text in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            return flash_lint.lint(root)

    def messages(self, text, name="flash.sh"):
        return [f.message for f in self.lint({name: text})[1]]

    def test_repo_is_clean(self):
        files, findings = flash_lint.lint(ROOT)
        self.assertGreater(len(files), 0)
        self.assertEqual([str(f) for f in findings], [])

    def test_safe_commands_pass(self):
        text = """#!/bin/bash
set -euo pipefail
fastboot devices
timeout 5 fastboot devices 2>&1 || true
command -v fastboot
fastboot flash boot_a boot.img && fastboot reboot
sudo fastboot --slot=all flash dtbo dtbo.img
fastboot boot lk2nd.img
echo "never run fastboot flash abl here"
# fastboot flash abl abl.img
dd if=/dev/zero of=disk.raw bs=1M count=1
dd if=image of=/dev/null
dd if=x of=/dev/disk/by-partlabel/boot_a
bmaptool copy img.zst out.raw
printf 'unexpectedly\\n'
"""
        self.assertEqual(self.messages(text), [])

    def test_forbidden_fastboot_writes(self):
        text = """fastboot flash abl_a abl.img
fastboot erase modemst1
fastboot format:ext4 persist
fastboot -s PLACEHOLDER flash:raw xbl_config xbl_config.img
/usr/bin/fastboot flash partition:0 gpt_both0.bin
fastboot flash \\
    tz tz.mbn
fastboot flashing unlock
fastboot oem device-info
fastboot flashall
fastboot update image.zip
"""
        found = self.lint({"flash.sh": text})[1]
        self.assertEqual([f.line for f in found], [1, 2, 3, 4, 5, 6, 8, 9, 10, 11])
        self.assertFalse(any(f.waivable for f in found))

    def test_unresolved_targets_and_waivers(self):
        text = """fastboot flash "$part" "$img"
dd if=img of=/dev/sdb bs=4M
dd if=img of="$DEV"
bmaptool copy img.zst /dev/mmcblk0
bmaptool copy img.zst "$card"  # hw-lint: allow the user picks the SD card
dd if=img of=/dev/sdb  # hw-lint: allow
fastboot flash abl abl.img  # hw-lint: allow testing
dd if=x of=/dev/disk/by-partlabel/fsg
"""
        found = self.lint({"flash.sh": text})[1]
        self.assertEqual([f.line for f in found], [1, 2, 3, 4, 6, 7, 8])

    def test_qdl_xml_is_checked(self):
        bad = PROGRAM.format(entry("tz"))
        good = PROGRAM.format(entry("boot"))
        files = {
            "flash.sh": "qdl prog.elf bad.xml\nqdl prog.elf good.xml\nqdl prog.elf\nqdl prog.elf $x.xml\n",
            "bad.xml": bad,
            "good.xml": good,
        }
        found = self.lint(files)[1]
        self.assertEqual([f.line for f in found], [1, 3, 4])

    def test_which_files_are_scanned(self):
        bad = "fastboot flash abl abl.img\n"
        files = {
            "a.sh": bad,
            "b.bash": bad,
            "Justfile": "flash:\n    " + bad,
            "bin/tool": "#!/usr/bin/env bash\n" + bad,
            "bin/sh-tool": "#!/bin/sh\n" + bad,
            ".github/workflows/x.yml": "jobs:\n  x:\n    steps:\n      - run: " + bad,
            "docs/x.md": bad,
            "tool.py": "#!/usr/bin/env python3\n" + bad,
            "tests/hardware/fixture.sh": bad,
            "notes.txt": bad,
        }
        scanned, found = self.lint(files)
        self.assertEqual(sorted({f.path for f in found}), sorted([
            "a.sh", "b.bash", "Justfile", "bin/tool", "bin/sh-tool", ".github/workflows/x.yml"]))
        self.assertEqual(len(scanned), 6)

    def test_main_exit_codes(self):
        with tempfile.TemporaryDirectory() as d, mock.patch("sys.stdout", io.StringIO()), \
                mock.patch("sys.stderr", io.StringIO()):
            Path(d, "ok.sh").write_text("fastboot devices\n")
            self.assertEqual(flash_lint.main([d]), 0)
            Path(d, "bad.sh").write_text("fastboot erase fsc\n")
            self.assertEqual(flash_lint.main([d]), 1)


if __name__ == "__main__":
    unittest.main()
