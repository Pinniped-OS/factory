"""Tests for lomiri_testing.py. Run: python3 -m unittest discover -s .github/scripts"""

import datetime
import pathlib
import unittest

import lomiri_testing as lt

INDEX = """Package: lomiri
Version: 0.6.2-3
Description: shell
 Package: not a field

Package: lomiri-greeter
Version: 9
"""
# As served on 2026-12-25: keys sorted, list items at their key's indent.
LISTED = """---
loki-ecmwf:
  buggy_dependencies:
  - chromium
  - sqlalchemy
  bugs: []
  bugs_dependencies:
  - '1155986'
  - '1157316'
  dependencies_only: true
  last_checked: 2026-12-25 04:27:09+00:00
  removal_date: 2027-01-14 00:53:01+00:00
  source: loki-ecmwf
  version: 0.4.1-2
lomiri:
  buggy_dependencies:
  - chromium
  - lomiri-content-hub
  - sqlalchemy
  bugs: []
  bugs_dependencies:
  - '1155929'
  - '1155986'
  - '1157316'
  dependencies_only: true
  last_checked: 2026-12-25 04:27:09+00:00
  removal_date: 2027-01-13 18:57:05+00:00
  source: lomiri
  version: 0.6.2-3
lomiri-addressbook-app:
  bugs: []
  removal_date: 2027-01-20 18:57:05+00:00
  source: lomiri-addressbook-app
"""
OTHERS = """---
lomiri-app-launch:
  removal_date: 2027-01-10 21:03:12
"""
PIN = "20261203T000000Z"


class LomiriTesting(unittest.TestCase):
    def test_version(self):
        self.assertEqual(lt.testing_version(INDEX), "0.6.2-3")
        self.assertIsNone(lt.testing_version("Package: lomiri-greeter\nVersion: 9\n"))
        with self.assertRaises(ValueError):
            lt.testing_version("<html>down</html>")

    def test_removal_date(self):
        self.assertEqual(lt.removal_date(LISTED), "2027-01-13")
        self.assertIsNone(lt.removal_date(OTHERS), "another package whose name starts the same")
        with self.assertRaises(ValueError):
            lt.removal_date("<html>down</html>")
        with self.assertRaises(ValueError):
            lt.removal_date("lomiri:\n  source: lomiri\nplotly:\n  removal_date: 2027-02-01\n")

    def test_verdict(self):
        soon, later = datetime.date(2026, 12, 20), datetime.date(2027, 3, 1)
        self.assertFalse(lt.verdict("1", "2027-01-10", PIN, later)[0], "still scheduled to go")
        self.assertFalse(lt.verdict(None, None, PIN, later)[0], "removed, so also not listed")
        self.assertFalse(lt.verdict("1", None, PIN, soon)[0], "the pin is recent")
        self.assertTrue(lt.verdict("1", None, PIN, later)[0])

    def test_weddell_has_one_pin(self):
        root = pathlib.Path(__file__).resolve().parents[2]
        self.assertEqual(len(lt.snapshots(root / "images.toml")), 1)


if __name__ == "__main__":
    unittest.main()
