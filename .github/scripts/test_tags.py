"""Tests for tags.py. Run from .github/scripts: python3 -m unittest test_tags"""

import tomllib
import unittest
from pathlib import Path

import tags
from tags import TagError, alias_tag, channel_tag, check, dated_tag, release_tag, testing_tag

ROOT = Path(__file__).resolve().parents[2]


class ReleaseTags(unittest.TestCase):
    def test_fedora_tags_are_unchanged(self):
        # Tags published before the base was variable must keep resolving.
        self.assertEqual(release_tag("fedora", "45"), "45")
        self.assertEqual(release_tag("fedora", "45", "droidc"), "45-droidc")
        self.assertEqual(release_tag("fedora", "45", "sdm845"), "45-sdm845")
        self.assertEqual(dated_tag("45-droidc", "20261129"), "45-droidc-20261129")

    def test_debian_uses_its_codename(self):
        self.assertEqual(release_tag("debian", "forky"), "forky")
        self.assertEqual(release_tag("debian", "forky", "droidc"), "forky-droidc")

    def test_centos_stream(self):
        self.assertEqual(release_tag("centos", "stream10"), "stream10")

    def test_aliases_name_the_base(self):
        self.assertEqual(alias_tag("fedora", "45"), "fedora")
        self.assertEqual(alias_tag("fedora", "45", "droidc"), "fedora-droidc")
        self.assertEqual(alias_tag("debian", "forky"), "debian")


class ChannelTags(unittest.TestCase):
    """factory#31: a channel goes after the whole release tag."""

    def test_testing_twins(self):
        self.assertEqual(testing_tag("fedora", "45"), "45-testing")
        self.assertEqual(testing_tag("fedora", "45", "sdm845"), "45-sdm845-testing")
        self.assertEqual(testing_tag("debian", "forky"), "forky-testing")
        self.assertEqual(testing_tag("centos", "stream10", "droidc"), "stream10-droidc-testing")

    def test_channel_tags_name_their_release(self):
        # Never bare "testing", never on an alias: the tag must say which
        # base and release it follows.
        for tag in ("testing", "fedora", "fedora-droidc", "debian", "45-testing", "45-20261129",
                    "45-droidc-20261129", "45-sdm845-testing", "", "-droidc"):
            with self.assertRaises(TagError, msg=tag):
                channel_tag(tag, "testing")

    def test_only_known_channels(self):
        for channel in ("stable", "next", "latest", "beta", ""):
            with self.assertRaises(TagError, msg=channel):
                channel_tag("45", channel)

    def test_channels_are_reserved(self):
        for channel in tags.CHANNELS:
            self.assertIn(channel, tags.RESERVED)
            with self.assertRaises(TagError):
                check("debian", channel)
            with self.assertRaises(TagError):
                check("fedora", "45", channel)

    def test_testing_tags_never_look_like_another_tag(self):
        # An overlay is one word, so <release>-<overlay>-testing can't be read
        # as an overlay called "<overlay>-testing", and "testing" can't be an
        # overlay itself.
        self.assertFalse(tags.OVERLAY.fullmatch("sdm845-testing"))
        self.assertFalse(tags.DATE.fullmatch("testing"))


class Rejected(unittest.TestCase):
    def assertRejects(self, *args):
        with self.assertRaises(TagError):
            check(*args)

    def test_debian_version_numbers(self):
        # "14" would read as a Fedora release.
        self.assertRejects("debian", "14")

    def test_words_that_cross_bases(self):
        self.assertRejects("fedora", "forky")
        self.assertRejects("debian", "stream10")

    def test_reserved_words(self):
        for word in ("fedora", "debian", "latest", "testing", "stable"):
            self.assertRejects("debian", word)
        self.assertRejects("fedora", "45", "testing")
        self.assertRejects("fedora", "45", "debian")

    def test_unknown_base_and_bad_overlays(self):
        self.assertRejects("ubuntu", "noble")
        self.assertRejects("fedora", "45", "20261129")
        self.assertRejects("fedora", "45", "Droidc")
        self.assertRejects("fedora", "45", "armv7-")

    def test_bad_dates(self):
        with self.assertRaises(TagError):
            dated_tag("45", "2026-11-29")


class ImagesToml(unittest.TestCase):
    """Every entry in images.toml must make valid, distinct tags."""

    def test_every_entry(self):
        data = tomllib.loads((ROOT / "images.toml").read_text())
        defaults = data["defaults"]
        seen = {}
        for name, image in data["images"].items():
            cfg = {**defaults, **image}
            base, release = cfg["base"], str(cfg["release"])
            overlay = cfg.get("platform", "")
            repo = cfg.get("repo", name)
            for tag in (release_tag(base, release, overlay), alias_tag(base, release, overlay),
                        testing_tag(base, release, overlay)):
                ref = f"{repo}:{tag}"
                self.assertNotIn(ref, seen, f"{name} and {seen.get(ref)} both tag {ref}")
                seen[ref] = name

    def test_published_fedora_tags_still_built(self):
        data = tomllib.loads((ROOT / "images.toml").read_text())
        defaults = data["defaults"]
        refs = set()
        for name, image in data["images"].items():
            cfg = {**defaults, **image}
            if cfg.get("publish", True):
                refs.add(f"{cfg.get('repo', name)}:{release_tag(cfg['base'], str(cfg['release']), cfg.get('platform', ''))}")
        for ref in ("monk:45", "harbor:45", "hooded:45", "monk:45-droidc", "harbor:45-droidc", "hooded:45-droidc"):
            self.assertIn(ref, refs)


if __name__ == "__main__":
    unittest.main()
