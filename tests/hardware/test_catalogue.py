"""The device catalogue, its schema, the schema validator and the forbidden list."""

import copy
import json
import tempfile
import unittest
from pathlib import Path

import catalogue
import partitions
import schemalite

HERE = Path(__file__).resolve().parent
EXAMPLE = schemalite.load(HERE / "devices/example-sdm845-phone.yaml")


def real_unit(**changes):
    """The phone example, turned into a unit that is ready to flash."""
    entry = copy.deepcopy(EXAMPLE)
    entry.update(id="test-phone", example=False, hold=False)
    entry["backups_verified"] = {"verified": True, "date": "2026-01-01"}
    entry["account_locks"] = {"checked": True, "locks": []}
    entry.update(changes)
    return entry


class ForbiddenList(unittest.TestCase):
    def test_issue_list_is_refused_with_slots_and_case(self):
        for name in ["xbl", "xbl_config", "xbl_a", "XBL_CONFIG_B", "abl", "abl_a",
                     "abl_b", "tz", "tz_a", "persist", "modemst1", "modemst2",
                     "fsg", "fsc"]:
            with self.subTest(name=name):
                self.assertIsNotNone(partitions.refusal(name))

    def test_whole_lun_and_gpt_are_refused(self):
        for name in ["partition", "partition:0", "partition:5", "gpt", "gpt_both0",
                     "PrimaryGPT", "BackupGPT", "lun0"]:
            with self.subTest(name=name):
                self.assertIn("whole-LUN", partitions.refusal(name))

    def test_unresolvable_names_are_refused(self):
        for name in ["$part", "${PART}", "`x`", "", "boot*", "boot a"]:
            with self.subTest(name=name):
                self.assertIn("can't resolve", partitions.refusal(name))

    def test_ordinary_partitions_pass(self):
        for name in ["boot", "boot_a", "dtbo_b", "userdata", "system", "tzz", "ablx"]:
            with self.subTest(name=name):
                self.assertIsNone(partitions.refusal(name))

    def test_device_forbidden_adds_to_the_list(self):
        self.assertIsNotNone(partitions.refusal("vbmeta_a", ["vbmeta*"]))
        self.assertIsNone(partitions.refusal("vbmeta_a"))

    def test_allowlist_matches_slots_but_not_prefixes(self):
        self.assertTrue(partitions.allowed("boot_b", ["boot"]))
        self.assertTrue(partitions.allowed("boot_a", ["boot_a"]))
        self.assertFalse(partitions.allowed("boot_b", ["boot_a"]))
        self.assertFalse(partitions.allowed("bootloader", ["boot"]))

    def test_block_device_targets(self):
        ok = ["/dev/null", "/dev/zero", "image.raw", "/tmp/x", "/dev/disk/by-partlabel/boot_a"]
        for t in ok:
            with self.subTest(target=t):
                self.assertIsNone(partitions.device_target_refusal(t))
        bad = ["/dev/sda", "/dev/mmcblk0", "/dev/nvme0n1", "/dev/sdb3", "/dev/mmcblk0p2",
               "/dev/disk/by-id/usb-Generic_SD", "/dev/disk/by-partlabel/abl_a",
               "/dev/block/by-name/modemst1", "/dev/mtdblock0"]
        for t in bad:
            with self.subTest(target=t):
                self.assertIsNotNone(partitions.device_target_refusal(t))


class SchemaLite(unittest.TestCase):
    def test_types_and_keywords(self):
        schema = {"type": "object", "required": ["a"], "additionalProperties": False,
                  "properties": {"a": {"type": "integer"}, "b": {"enum": ["x"]},
                                 "c": {"type": "array", "minItems": 1, "uniqueItems": True,
                                       "items": {"type": "string", "pattern": "^z"}}}}
        self.assertEqual(schemalite.validate({"a": 1}, schema), [])
        self.assertTrue(schemalite.validate({"a": True}, schema))  # bool is not integer
        self.assertTrue(schemalite.validate({}, schema))
        self.assertTrue(schemalite.validate({"a": 1, "d": 0}, schema))
        self.assertTrue(schemalite.validate({"a": 1, "b": "y"}, schema))
        self.assertTrue(schemalite.validate({"a": 1, "c": []}, schema))
        self.assertTrue(schemalite.validate({"a": 1, "c": ["z", "z"]}, schema))
        self.assertTrue(schemalite.validate({"a": 1, "c": ["y"]}, schema))

    def test_unknown_keyword_is_a_schema_error(self):
        with self.assertRaises(schemalite.SchemaError):
            schemalite.validate(1, {"maximum": 3})

    def test_non_json_yaml_gets_a_clear_error(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "x.yaml"
            p.write_text("id: foo\n")
            with self.assertRaisesRegex(ValueError, "JSON subset"):
                schemalite.load(p)


class Catalogue(unittest.TestCase):
    def test_examples_in_repo_are_valid(self):
        entries = catalogue.load_dir(HERE / "devices")
        self.assertIn("example-sdm845-phone", entries)
        for entry in entries.values():
            self.assertTrue(entry["example"])
            self.assertTrue(entry["hold"])
            self.assertFalse(entry["backups_verified"]["verified"])

    def test_ready_unit_is_valid(self):
        self.assertEqual(catalogue.check_entry(real_unit(), "test-phone"), [])

    def test_rules_beyond_the_schema(self):
        cases = {
            "file name": (real_unit(), "other-name"),
            "example id without flag": (real_unit(id="example-x"), "example-x"),
            "unheld example": (dict(EXAMPLE, hold=False), "example-sdm845-phone"),
            "forbidden in allowlist": (real_unit(flash={"tool": "fastboot", "allowed_partitions": ["boot", "abl"]}), "test-phone"),
            "device forbidden in allowlist": (real_unit(forbidden_partitions=["boot*"]), "test-phone"),
            "gpt in allowlist": (real_unit(flash={"tool": "fastboot", "allowed_partitions": ["partition:0"]}), "test-phone"),
            "allowlist with no tool": (real_unit(flash={"tool": "none", "allowed_partitions": ["boot"]}), "test-phone"),
            "verified without date": (real_unit(backups_verified={"verified": True, "date": None}), "test-phone"),
            "locks unchecked": (real_unit(account_locks={"checked": False, "locks": ["frp"]}), "test-phone"),
            "unknown substrate": (real_unit(substrate="vm"), "test-phone"),
        }
        for label, (entry, name) in cases.items():
            with self.subTest(label):
                self.assertTrue(catalogue.check_entry(entry, name))

    def test_schema_rejects_missing_and_unknown_fields(self):
        entry = real_unit()
        del entry["hold"]
        self.assertTrue(catalogue.check_entry(entry))
        self.assertTrue(catalogue.check_entry(real_unit(serial="abc")))
        self.assertTrue(catalogue.check_entry(real_unit(flash={"tool": "fastboot", "allowed_partitions": ["boot*"]})))

    def test_load_dir_reports_bad_files(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "test-phone.yaml").write_text(json.dumps(real_unit()))
            (Path(d) / "broken.yaml").write_text("{")
            with self.assertRaises(catalogue.CatalogueError):
                catalogue.load_dir(d)
            (Path(d) / "broken.yaml").unlink()
            self.assertEqual(list(catalogue.load_dir(d)), ["test-phone"])
            with self.assertRaises(catalogue.CatalogueError):
                catalogue.get(d, "nope")


if __name__ == "__main__":
    unittest.main()
