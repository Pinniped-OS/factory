"""Tests for promote.py. Run from .github/scripts: python3 -m unittest test_promote"""

import contextlib
import hashlib
import io
import json
import tempfile
import unittest
from pathlib import Path

import promote
from promote import PromoteError

ROOT = Path(__file__).resolve().parents[2]
IMAGES = str(ROOT / "images.toml")


def digest_of(manifest):
    return "sha256:" + hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).hexdigest()


class FakeRegistry:
    """A repository in memory: tags -> digests, digests -> manifests and labels."""

    def __init__(self, repo):
        self.repo = repo
        self.manifests, self.tags, self.config, self.signed = {}, {}, {}, set()
        self.retags, self.verified = [], []

    def ref(self, tag_or_digest):
        sep = "@" if promote.DIGEST.fullmatch(tag_or_digest) else ":"
        return f"{self.repo}{sep}{tag_or_digest}"

    def add_index(self, version, arches=("amd64", "arm64"), signed=True, tags=()):
        children = []
        for arch in arches:
            child = {"schemaVersion": 2, "config": {"digest": f"{version}-{arch}"}}
            d = digest_of(child)
            self.manifests[d] = child
            self.config[d] = {"org.opencontainers.image.version": version}
            if signed:
                self.signed.add(d)
            children.append({"digest": d, "platform": {"os": "linux", "architecture": arch}})
        index = {"schemaVersion": 2, "manifests": children}
        d = digest_of(index)
        self.manifests[d] = index
        if signed:
            self.signed.add(d)
        for t in tags:
            self.tags[t] = d
        return d

    def raw(self, tag_or_digest):
        d = tag_or_digest if promote.DIGEST.fullmatch(tag_or_digest) else self.tags.get(tag_or_digest)
        if d not in self.manifests:
            return None, None
        return d, self.manifests[d]

    def labels(self, digest):
        return self.config[digest]

    def verify(self, ref):
        d = ref.split("@", 1)[1] if "@" in ref else self.tags[ref.rsplit(":", 1)[1]]
        if d not in self.signed:
            raise PromoteError(f"no signature on {ref}")
        self.verified.append(ref)

    def retag(self, digest, tag):
        self.retags.append((tag, digest))
        self.tags[tag] = digest


class Args:
    def __init__(self, **kw):
        self.images = IMAGES
        self.target, self.source = "hooded:45-sdm845", "45-sdm845-testing"
        self.expect, self.hold, self.confirm, self.registry, self.summary = "", "", None, "", ""
        self.if_not_held = self.rollback = self.dry_run = self.insecure_registry = False
        self.key = str(ROOT / "keys/cosign.pub")
        self.__dict__.update(kw)


def run(reg, **kw):
    return promote.run(Args(**kw), registry=reg, out=io.StringIO())


class Plan(unittest.TestCase):
    def setUp(self):
        self.entries = promote.entries(IMAGES)

    def test_every_published_entry_has_a_testing_twin(self):
        lines = promote.plan_lines(self.entries, set())
        self.assertEqual(len(lines), len(self.entries))
        self.assertIn(
            "promote  ghcr.io/pinniped-os/hooded:45-sdm845-testing -> hooded:45-sdm845, hooded:fedora-sdm845",
            lines,
        )
        self.assertIn("promote  ghcr.io/pinniped-os/harbor:45-testing -> harbor:45, harbor:fedora", lines)
        self.assertFalse(any("rpi" in line for line in lines), "unpublished entries are never promoted")

    def test_hold(self):
        self.assertEqual(promote.parse_hold("", self.entries), set())
        self.assertEqual(promote.parse_hold(" hooded:45-sdm845, harbor:45 ", self.entries),
                         {"hooded:45-sdm845", "harbor:45"})
        self.assertEqual(promote.parse_hold("all", self.entries),
                         {promote.stable_ref(e) for e in self.entries})
        lines = promote.plan_lines(self.entries, {"hooded:45-sdm845"})
        self.assertTrue(any(line.startswith("held     ghcr.io/pinniped-os/hooded:45-sdm845-testing") for line in lines))

    def test_bad_hold_fails_closed(self):
        for value in ("hooded:45-sdm84", "hooded", "all harbor:45", "monk:45-rpi", "hooded:45-sdm845-testing"):
            with self.assertRaises(PromoteError, msg=value):
                promote.parse_hold(value, self.entries)


class Sources(unittest.TestCase):
    def setUp(self):
        self.entry = promote.find(promote.entries(IMAGES), "hooded:45-sdm845")

    def test_accepted(self):
        self.assertEqual(promote.classify_source(self.entry, "45-sdm845-testing"), ("tag", "45-sdm845-testing"))
        self.assertEqual(promote.classify_source(self.entry, "45-sdm845-20261201"), ("tag", "45-sdm845-20261201"))
        d = "sha256:" + "a" * 64
        self.assertEqual(promote.classify_source(self.entry, d), ("digest", d))

    def test_other_streams_refused(self):
        for source in ("45-testing", "45-20261201", "45-droidc-20261201", "45-sdm845", "fedora-sdm845",
                       "45-sdm845-20261341", "sha256:abc", "latest"):
            with self.assertRaises(PromoteError, msg=source):
                promote.classify_source(self.entry, source)

    def test_unknown_target(self):
        with self.assertRaises(PromoteError):
            promote.find(promote.entries(IMAGES), "hooded:45-sdm845-testing")


class Run(unittest.TestCase):
    def setUp(self):
        self.reg = FakeRegistry("ghcr.io/pinniped-os/hooded")
        self.old = self.reg.add_index("45-sdm845.20261201", arches=("arm64",),
                                      tags=("45-sdm845", "fedora-sdm845", "45-sdm845-20261201"))
        self.new = self.reg.add_index("45-sdm845.20261205", arches=("arm64",),
                                      tags=("45-sdm845-testing", "45-sdm845-20261205"))
        self.generic = self.reg.add_index("45.20261205", tags=("45-testing", "45-20261205"))

    def test_promote_moves_tag_and_alias_to_the_tested_digest(self):
        moves = run(self.reg, expect=self.new, if_not_held=True)
        self.assertEqual(moves, [("45-sdm845", self.old, self.new), ("fedora-sdm845", self.old, self.new)])
        self.assertEqual(self.reg.tags["45-sdm845"], self.new)
        self.assertEqual(self.reg.tags["fedora-sdm845"], self.new)
        self.assertEqual(self.reg.tags["45-sdm845-testing"], self.new, "testing doesn't move")
        self.assertIn("ghcr.io/pinniped-os/hooded:45-sdm845", self.reg.verified, "the stable tag is re-verified")

    def test_held_target_is_left_alone(self):
        self.assertEqual(run(self.reg, hold="hooded:45-sdm845", if_not_held=True), [])
        self.assertEqual(run(self.reg, hold="all", if_not_held=True), [])
        self.assertEqual(self.reg.tags["45-sdm845"], self.old)
        self.assertEqual(self.reg.retags, [])

    def test_other_targets_promote_while_one_is_held(self):
        self.reg.add_index("45.20261201", tags=("45", "fedora"))
        run(self.reg, target="hooded:45", source="45-testing", hold="hooded:45-sdm845", if_not_held=True)
        self.assertEqual(self.reg.tags["45"], self.generic)
        self.assertEqual(self.reg.tags["45-sdm845"], self.old)

    def test_dry_run_moves_nothing(self):
        moves = run(self.reg, dry_run=True)
        self.assertEqual(len(moves), 2)
        self.assertEqual(self.reg.retags, [])

    def test_testing_moved_on(self):
        with self.assertRaises(PromoteError):
            run(self.reg, expect=self.old)
        self.assertEqual(self.reg.retags, [])

    def test_unsigned_is_refused(self):
        unsigned = self.reg.add_index("45-sdm845.20261206", arches=("arm64",), signed=False,
                                      tags=("45-sdm845-testing",))
        with self.assertRaises(PromoteError):
            run(self.reg, expect=unsigned)
        self.assertEqual(self.reg.tags["45-sdm845"], self.old)

    def test_generic_digest_never_lands_on_the_phone_tag(self):
        # Same repository, different stream: the platforms and the version
        # label both give it away.
        with self.assertRaises(PromoteError) as e:
            run(self.reg, source=self.generic, rollback=True, hold="hooded:45-sdm845", confirm="hooded:45-sdm845")
        self.assertIn("covers", str(e.exception))
        same_arches = self.reg.add_index("45.20261204", arches=("arm64",))
        with self.assertRaises(PromoteError) as e:
            run(self.reg, source=same_arches, rollback=True, hold="hooded:45-sdm845", confirm="hooded:45-sdm845")
        self.assertIn("not a hooded:45-sdm845 build", str(e.exception))
        self.assertEqual(self.reg.retags, [])

    def test_rollback_needs_a_hold(self):
        with self.assertRaises(PromoteError) as e:
            run(self.reg, source="45-sdm845-20261201", rollback=True, confirm="hooded:45-sdm845")
        self.assertIn("PROMOTE_HOLD", str(e.exception))
        self.assertEqual(self.reg.retags, [])

    def test_rollback_to_a_dated_tag_and_a_digest(self):
        run(self.reg)  # stable is now the new build
        moves = run(self.reg, source="45-sdm845-20261201", rollback=True, hold="hooded:45-sdm845",
                    confirm="hooded:45-sdm845")
        self.assertEqual(moves[0], ("45-sdm845", self.new, self.old))
        self.assertEqual(self.reg.tags["45-sdm845"], self.old)
        self.assertEqual(self.reg.tags["fedora-sdm845"], self.old)
        run(self.reg, source=self.new, rollback=True, hold="all", confirm="hooded:45-sdm845")
        self.assertEqual(self.reg.tags["45-sdm845"], self.new)

    def test_manual_promotion_of_testing_needs_no_hold(self):
        run(self.reg, rollback=True, confirm="hooded:45-sdm845")
        self.assertEqual(self.reg.tags["45-sdm845"], self.new)

    def test_confirm_must_match(self):
        with self.assertRaises(PromoteError):
            run(self.reg, rollback=True, confirm="hooded:45")
        self.assertEqual(self.reg.retags, [])

    def test_missing_source(self):
        with self.assertRaises(PromoteError):
            run(self.reg, source="45-sdm845-20260101", rollback=True, hold="all", confirm="hooded:45-sdm845")

    def test_already_promoted_is_a_no_op(self):
        run(self.reg)
        self.reg.retags.clear()
        run(self.reg)
        self.assertEqual(self.reg.retags, [])

    def test_summary_records_before_and_after(self):
        with tempfile.NamedTemporaryFile(mode="r", suffix=".md") as f:
            run(self.reg, summary=f.name)
            text = f.read()
        self.assertIn(f"| `hooded:45-sdm845` | `{self.old}` | `{self.new}` |", text)


class CheckIndex(unittest.TestCase):
    def setUp(self):
        self.entry = promote.find(promote.entries(IMAGES), "harbor:45")

    def test_single_image_refused(self):
        with self.assertRaises(PromoteError):
            promote.check_index(self.entry, {"schemaVersion": 2, "config": {}}, {})

    def test_attestation_entries_are_ignored(self):
        index = {"manifests": [
            {"digest": "a", "platform": {"os": "linux", "architecture": "amd64"}},
            {"digest": "b", "platform": {"os": "linux", "architecture": "arm64"}},
            {"digest": "c", "platform": {"os": "unknown", "architecture": "unknown"}},
        ]}
        labels = {d: {"org.opencontainers.image.version": "45.20261205"} for d in "ab"}
        self.assertEqual(promote.check_index(self.entry, index, labels), {"x86_64": "a", "aarch64": "b"})

    def test_droidc_build_is_not_harbor_45(self):
        index = {"manifests": [
            {"digest": "a", "platform": {"os": "linux", "architecture": "amd64"}},
            {"digest": "b", "platform": {"os": "linux", "architecture": "arm64"}},
        ]}
        labels = {d: {"org.opencontainers.image.version": "45-droidc.20261205"} for d in "ab"}
        with self.assertRaises(PromoteError):
            promote.check_index(self.entry, index, labels)


class Cli(unittest.TestCase):
    def main(self, *argv):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return promote.main(list(argv))

    def test_bad_hold_exits_nonzero(self):
        self.assertEqual(self.main("plan", "--hold", "nope:1", IMAGES), 1)

    def test_plan(self):
        self.assertEqual(self.main("plan", IMAGES), 0)


if __name__ == "__main__":
    unittest.main()
