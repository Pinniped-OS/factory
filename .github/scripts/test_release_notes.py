"""Tests for package-based release notes."""

import unittest

import release_notes as notes


class PackageDiff(unittest.TestCase):
    def test_added_removed_and_changed(self):
        old = notes.parse_packages("old 0:1-1.x86_64\nupdate 0:1-1.noarch\nsame 0:1-1.x86_64\n")
        new = notes.parse_packages("new 0:1-1.x86_64\nupdate 1:2-1.noarch\nsame 0:1-1.x86_64\n")
        added, removed, changed = notes.diff_packages(old, new)
        self.assertEqual(added, [("new", "x86_64", "0:1-1")])
        self.assertEqual(removed, [("old", "x86_64", "0:1-1")])
        self.assertEqual(changed, [(("update", "noarch", "0:1-1"), ("update", "noarch", "1:2-1"))])

    def test_architectures_and_multiple_installed_versions(self):
        old = notes.parse_packages("kernel 0:1-1.x86_64\nkernel 0:2-1.x86_64\npkg 0:1-1.i686\n")
        new = notes.parse_packages("kernel 0:3-1.x86_64\npkg 0:1-1.x86_64\n")
        added, removed, changed = notes.diff_packages(old, new)
        self.assertEqual(len(added), 2)
        self.assertEqual(len(removed), 3)
        self.assertEqual(changed, [])

    def test_rejects_malformed_package_lines(self):
        for line in ("a", "a 1", "a 1.", "a .x86_64", "a 1.x86_64 extra"):
            with self.subTest(line=line), self.assertRaises(ValueError):
                notes.parse_packages(line)

    def test_previous_tag_is_per_image_and_before_current_date(self):
        tags = ["45-20261201", "45-20261203", "45-20261205", "45-20261301",
                "45-droidc-20261204", "45-20261202.sig", "45"]
        self.assertEqual(notes.previous_tag(tags, "45", "20261205"), "45-20261203")
        self.assertEqual(notes.previous_tag(tags, "45-droidc", "20261205"), "45-droidc-20261204")
        self.assertIsNone(notes.previous_tag(tags, "44", "20261205"))

    def test_previous_release_excludes_current_drafts_and_prereleases(self):
        releases = [
            {"tag_name": tag, "draft": draft, "prerelease": pre}
            for tag, draft, pre in [
                ("20261201", False, False), ("20261204", True, False),
                ("20261203", False, True), ("20261205", False, False),
                ("v1", False, False),
            ]
        ]
        self.assertEqual(notes.previous_release(releases, "20261205")["tag_name"], "20261201")

    def test_render_first_unchanged_changed_and_pull_requests(self):
        old = notes.parse_packages("pkg 0:1-1.noarch\n")
        new = notes.parse_packages("pkg 0:2-1.noarch\nadded 0:1-1.noarch\n")
        text = notes.render_notes(
            [("first", None, new), ("same", old, old), ("changed", old, new)],
            [{"title": "Fix [thing]", "number": 12, "html_url": "https://github.com/o/r/pull/12"}],
        )
        self.assertIn("## first\n\nFirst build", text)
        self.assertIn("## same\n\nNo package changes.", text)
        self.assertIn("### Added\n\n- `added 0:1-1.noarch`", text)
        self.assertIn("`pkg 0:1-1.noarch` → `pkg 0:2-1.noarch`", text)
        self.assertIn(r"Fix \[thing\] ([#12](https://github.com/o/r/pull/12))", text)
        self.assertIn("No merged pull requests.", notes.render_notes([], []))


if __name__ == "__main__":
    unittest.main()
