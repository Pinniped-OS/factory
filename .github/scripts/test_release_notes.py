"""Tests for package-based release notes."""

import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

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


class InventoryPlatform(unittest.TestCase):
    def test_prefers_x86_64_and_falls_back_to_aarch64(self):
        self.assertEqual(notes.inventory_platform({"id": "a", "arches": "x86_64 aarch64"}), "linux/amd64")
        # hooded:45-sdm845 is aarch64 only.
        self.assertEqual(notes.inventory_platform({"id": "b", "arches": "aarch64"}), "linux/arm64")
        with self.assertRaises(ValueError):
            notes.inventory_platform({"id": "c", "arches": "riscv64"})

    def test_package_list_asks_docker_for_that_platform(self):
        seen = []

        def fake_command(*args):
            seen.append(args)
            return "pkg 0:1-1.aarch64\n"

        with patch.object(notes, "command", side_effect=fake_command):
            notes.package_list("ghcr.io/test/hooded:45-sdm845", "linux/arm64")
        self.assertEqual(seen[0][seen[0].index("--platform") + 1], "linux/arm64")


class GenerateNotes(unittest.TestCase):
    def test_reads_published_tags_and_updates_existing_release(self):
        entry = {"id": "monk-droidc", "registry": "ghcr.io/test", "image": "monk",
                 "tag": "45-droidc", "arches": "x86_64 aarch64"}
        releases = [
            {"tag_name": "20261204", "draft": False, "prerelease": False,
             "published_at": "2026-12-04T10:00:00Z",
             "body": "<!-- release-notes-cutoff: 2026-12-04T09:00:00Z -->"},
            {"tag_name": "20261205", "draft": False, "prerelease": False},
        ]
        commands = []

        def fake_command(*args):
            commands.append(args)
            if args[:2] == ("gh", "api") and "search/issues" in args:
                return json.dumps([{"total_count": 1, "items": [
                    {"title": "Fix", "number": 7, "html_url": "https://github.com/o/r/pull/7"}
                ]}])
            if args[:2] == ("gh", "api"):
                return json.dumps([releases])
            if args[:2] == ("skopeo", "list-tags"):
                return json.dumps({"Tags": ["45-droidc-20261204", "45-droidc-20261205"]})
            if args[:2] == ("docker", "run"):
                version = "1" if "45-droidc-20261204" in args[-4] else "2"
                return f"pkg 0:{version}-1.noarch\n"
            self.fail(f"unexpected command: {args}")

        def fake_matrix():
            print('build={}')
            print("merge=" + json.dumps({"include": [entry]}))

        with tempfile.TemporaryDirectory() as directory:
            output, metadata = Path(directory) / "notes", Path(directory) / "metadata"
            argv = ["release_notes.py", "--date", "20261205", "--repository", "o/r",
                    "--output", str(output), "--metadata", str(metadata)]
            with patch("sys.argv", argv), patch.object(notes.matrix, "main", fake_matrix), \
                    patch.object(notes, "command", side_effect=fake_command):
                notes.main()
            self.assertTrue(json.loads(metadata.read_text())["exists"])
            self.assertIn("`pkg 0:1-1.noarch` → `pkg 0:2-1.noarch`", output.read_text())
            self.assertIn("[#7](https://github.com/o/r/pull/7)", output.read_text())
            search = next(args for args in commands if "search/issues" in args)
            self.assertTrue(any(
                arg.startswith("q=repo:o/r is:pr is:merged base:main merged:2026-12-04T09:00:00Z..")
                for arg in search
            ))
            self.assertIn("<!-- release-notes-cutoff: ", output.read_text())


if __name__ == "__main__":
    unittest.main()
