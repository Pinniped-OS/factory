"""Tests for prune_images.py. Run: python3 -m unittest discover -s .github/scripts -p test_prune_images.py"""

import argparse
import hashlib
import http.client
import io
import json
import os
import socket
import subprocess
import unittest
import urllib.error
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

import prune_images
from prune_images import PlanError, Version, classify, execute, plan

ROOT = Path(__file__).resolve().parents[2]
NOW = datetime(2026, 12, 5, 12, tzinfo=timezone.utc)
CUTOFF = NOW - timedelta(days=90)
INDEX = "application/vnd.oci.image.index.v1+json"
MANIFEST = "application/vnd.oci.image.manifest.v1+json"


def digest(name):
    return "sha256:" + hashlib.sha256(name.encode()).hexdigest()


def sig(name, suffix=".sig"):
    return "sha256-" + digest(name).removeprefix("sha256:") + suffix


class Package:
    """A fake ghcr.io package: versions plus their manifests."""

    def __init__(self):
        self.versions, self.manifests, self._id = [], {}, 0

    def add(self, name, tags=(), age_days=200, children=(), subject=None):
        self._id += 1
        when = NOW - timedelta(days=age_days)
        d = digest(name)
        self.versions.append(Version(self._id, d, list(tags), when, when))
        manifest = {"mediaType": INDEX if children else MANIFEST}
        if children:
            manifest["manifests"] = [{"digest": digest(c)} for c in children]
        if subject:
            manifest["subject"] = {"digest": digest(subject)}
        self.manifests[d] = manifest
        return d

    def image(self, name, tags, age_days=200, signed=True):
        """A multi-arch index with two untagged children, signed recursively."""
        kids = [f"{name}/amd64", f"{name}/arm64"]
        for kid in kids:
            self.add(kid, age_days=age_days)
        self.add(name, tags, age_days, children=kids)
        if signed:
            for part in [name] + kids:
                self.add(f"{part}.sig", [sig(part)], age_days)

    def plan(self, streams=("45", "45-droidc"), required=("45", "fedora"), keep=7, cutoff=CUTOFF):
        return plan(self.versions, self.manifests, set(streams), set(required), cutoff, keep)


def day(days_ago):
    return (NOW - timedelta(days=days_ago)).strftime("%Y%m%d")


class Classify(unittest.TestCase):
    def test_tags(self):
        streams = {"45", "45-droidc", "45-sdm845"}
        self.assertEqual(classify("45", streams), ("stable",))
        self.assertEqual(classify("fedora-droidc", streams), ("stable",))
        self.assertEqual(classify("45-20261129", streams)[:2], ("dated", "45"))
        self.assertEqual(classify("45-droidc-20261129", streams)[:2], ("dated", "45-droidc"))
        self.assertEqual(classify("45-sdm845-20261205", streams)[:2], ("dated", "45-sdm845"))
        self.assertEqual(classify(sig("x"), streams), ("referrer", digest("x")))
        self.assertEqual(classify(sig("x", ".att"), streams), ("referrer", digest("x")))
        self.assertEqual(classify(sig("x", ""), streams), ("referrer", digest("x")))

    def test_unknown_streams_and_bad_dates_are_stable(self):
        # monk:forky-<date> comes from the armhf spike, not images.toml.
        self.assertEqual(classify("forky-20261205", {"45"}), ("stable",))
        self.assertEqual(classify("45-20261340", {"45"}), ("stable",))
        self.assertEqual(classify("sha256-abc.sig", {"45"}), ("stable",))


class Plan(unittest.TestCase):
    def setUp(self):
        self.p = Package()

    def by_name(self, result):
        lookup = {}
        for v in self.p.versions:
            for n in self.names:
                if digest(n) == v.digest:
                    lookup[v.digest] = n
        return ({lookup[d] for d in result.keep}, {lookup[d] for d in result.delete})

    def build(self, dated_days, stream="45", rolling_age=1):
        """Daily dated images, the newest also holding the rolling tags."""
        self.names = set()
        for i, age in enumerate(dated_days):
            name = f"{stream}@{age}"
            tags = [f"{stream}-{day(age)}"]
            if i == 0:
                tags += [stream, "fedora"]
            self.p.image(name, tags, age_days=age if i else rolling_age)
            self.names |= {name, f"{name}/amd64", f"{name}/arm64",
                           f"{name}.sig", f"{name}/amd64.sig", f"{name}/arm64.sig"}

    def add(self, name, *args, **kwargs):
        self.names.add(name)
        return self.p.add(name, *args, **kwargs)

    def test_index_children_and_signatures_of_a_kept_tag_are_kept(self):
        # Every part of the rolling index is old, but the tag keeps it all.
        self.build([300] * 1, rolling_age=300)
        keep, delete = self.by_name(self.p.plan())
        self.assertEqual(delete, set())
        self.assertEqual(keep, {"45@300", "45@300/amd64", "45@300/arm64",
                                "45@300.sig", "45@300/amd64.sig", "45@300/arm64.sig"})

    def test_newest_n_are_kept_whatever_their_age(self):
        self.build(list(range(100, 112)))  # twelve daily tags, all past the cutoff
        keep, delete = self.by_name(self.p.plan(keep=7))
        kept_indexes = {n for n in keep if "/" not in n and not n.endswith(".sig")}
        self.assertEqual(kept_indexes, {f"45@{a}" for a in range(100, 107)})
        deleted_indexes = {n for n in delete if "/" not in n and not n.endswith(".sig")}
        self.assertEqual(deleted_indexes, {f"45@{a}" for a in range(107, 112)})
        # A deleted index takes its children and every signature with it.
        for a in range(107, 112):
            for part in ("", "/amd64", "/arm64"):
                self.assertIn(f"45@{a}{part}", delete)
                self.assertIn(f"45@{a}{part}.sig", delete)

    def test_nothing_younger_than_the_cutoff_is_deleted(self):
        self.build([1] + list(range(2, 40)))  # 39 daily tags, all inside 90 days
        self.add("orphan-child", age_days=10)
        self.add("orphan.sig", [sig("gone")], age_days=10)
        keep, delete = self.by_name(self.p.plan(keep=1))
        self.assertEqual(delete, set())

    def test_dated_tag_younger_than_cutoff_kept_even_beyond_n(self):
        self.build([1, 5, 50, 89, 91, 200])
        keep, delete = self.by_name(self.p.plan(keep=2))
        self.assertIn("45@50", keep)
        self.assertIn("45@89", keep)
        self.assertIn("45@91", delete)
        self.assertIn("45@200", delete)

    def test_streams_are_counted_separately(self):
        self.build(list(range(100, 105)), stream="45")
        names = set(self.names)
        self.build(list(range(100, 110)), stream="45-droidc")
        self.names |= names
        keep, delete = self.by_name(self.p.plan(keep=3, required=("45", "45-droidc")))
        kept = {n for n in keep if "/" not in n and not n.endswith(".sig")}
        self.assertEqual(kept, {"45@100", "45@101", "45@102",
                                "45-droidc@100", "45-droidc@101", "45-droidc@102"})

    def test_stable_tag_target_kept_regardless_of_age(self):
        self.build(list(range(100, 120)))
        # An old dated index someone pinned under a stable-looking tag.
        old = "45@119"
        for v in self.p.versions:
            if v.digest == digest(old):
                v.tags.append("forky")
        keep, delete = self.by_name(self.p.plan(keep=1))
        self.assertIn(old, keep)
        self.assertIn(f"{old}/arm64", keep)
        self.assertIn(f"{old}/arm64.sig", keep)
        self.assertIn("45@118", delete)

    def test_unknown_stream_dated_tags_are_kept(self):
        self.build([1])
        self.add("forky", ["forky-20250101"], age_days=400)
        keep, _ = self.by_name(self.p.plan())
        self.assertIn("forky", keep)

    def test_child_shared_with_a_kept_index_is_kept(self):
        self.build([1])
        shared = "shared/amd64"
        self.add(shared, age_days=300)
        self.add("old-index", [f"45-{day(300)}"], age_days=300, children=[shared])
        self.add("new-index", ["45-droidc"], age_days=300, children=[shared])
        keep, delete = self.by_name(self.p.plan(keep=1))
        self.assertIn("old-index", delete)
        self.assertIn(shared, keep)
        self.assertIn("new-index", keep)

    def test_nested_indexes_and_oci_referrers(self):
        self.build([1])
        self.add("leaf", age_days=300)
        self.add("inner", age_days=300, children=["leaf"])
        self.add("outer", ["45-droidc"], age_days=300, children=["inner"])
        self.add("sbom", age_days=300, subject="leaf")          # OCI 1.1 referrer
        self.add("sbom-of-sbom", [sig("sbom", ".att")], age_days=300)
        self.add("referrers-index", [sig("outer", "")], age_days=300, children=["sbom"])
        keep, delete = self.by_name(self.p.plan())
        self.assertTrue({"leaf", "inner", "outer", "sbom", "sbom-of-sbom", "referrers-index"} <= keep)
        self.assertEqual(delete, set())

    def test_old_untagged_and_orphans_are_deleted(self):
        self.build([1])
        self.add("old-untagged", age_days=200)
        self.add("old-orphan-sig", [sig("long-gone")], age_days=200)
        self.add("old-orphan-referrer", age_days=200, subject="long-gone")
        self.add("young-untagged", age_days=3)  # a child pushed by digest, index not made yet
        keep, delete = self.by_name(self.p.plan())
        self.assertEqual(delete, {"old-untagged", "old-orphan-sig", "old-orphan-referrer"})
        self.assertIn("young-untagged", keep)

    def test_young_index_keeps_its_old_children(self):
        self.build([1])
        self.add("old-child", age_days=300)
        self.add("young-index", age_days=2, children=["old-child"])
        keep, _ = self.by_name(self.p.plan())
        self.assertIn("old-child", keep)

    def test_version_with_a_kept_and_a_deletable_tag_is_kept(self):
        self.build([1] + list(range(100, 110)))
        for v in self.p.versions:
            if v.digest == digest("45@109"):
                v.tags.append("fedora-old")
        keep, _ = self.by_name(self.p.plan(keep=1))
        self.assertIn("45@109", keep)


class FailClosed(unittest.TestCase):
    def test_refuses_bad_input(self):
        p = Package()
        p.image("a", ["45", "fedora"], age_days=1)
        with self.assertRaisesRegex(PlanError, "no versions"):
            plan([], {}, {"45"}, set(), CUTOFF, 7)
        with self.assertRaisesRegex(PlanError, "missing"):
            p.plan(required=("45", "fedora", "45-droidc"))
        with self.assertRaisesRegex(PlanError, "keep"):
            p.plan(keep=0)
        manifests = dict(p.manifests)
        manifests.pop(digest("a/amd64"))
        with self.assertRaisesRegex(PlanError, "no manifest"):
            plan(p.versions, manifests, {"45"}, {"45"}, CUTOFF, 7)
        with self.assertRaisesRegex(PlanError, "twice"):
            plan(p.versions + p.versions[:1], p.manifests, {"45"}, {"45"}, CUTOFF, 7)
        bad = [Version(99, "latest", [], NOW, NOW)]
        with self.assertRaisesRegex(PlanError, "digest"):
            plan(bad, {"latest": {}}, {"45"}, set(), CUTOFF, 7)


class Execute(unittest.TestCase):
    def setUp(self):
        self.p = Package()
        self.p.image("keep", ["45", "fedora", f"45-{day(1)}"], age_days=1)
        self.p.image("old", [f"45-{day(200)}"], age_days=200)
        self.result = self.p.plan(keep=1)
        self.assertEqual(len(self.result.delete), 6)

    def test_parents_and_subjects_go_first(self):
        order = []
        deleted, failed = execute(self.result, lambda v: order.append(v.digest))
        self.assertEqual(failed, {})
        self.assertEqual(set(deleted), set(self.result.delete))
        pos = {d: i for i, d in enumerate(order)}
        self.assertLess(pos[digest("old")], pos[digest("old/amd64")])
        self.assertLess(pos[digest("old")], pos[digest("old.sig")])
        self.assertLess(pos[digest("old/arm64")], pos[digest("old/arm64.sig")])

    def test_a_failed_parent_keeps_everything_under_it(self):
        def delete(v):
            if v.digest == digest("old"):
                raise RuntimeError("403")
        deleted, failed = execute(self.result, delete)
        self.assertEqual(deleted, [])
        self.assertEqual(failed[digest("old")], "403")
        for part in ("old/amd64", "old/arm64", "old.sig", "old/amd64.sig", "old/arm64.sig"):
            self.assertIn(digest(part), failed)

    def test_a_failed_child_keeps_its_signature(self):
        def delete(v):
            if v.digest == digest("old/amd64"):
                raise RuntimeError("500")
        deleted, failed = execute(self.result, delete)
        self.assertIn(digest("old/amd64.sig"), failed)
        self.assertIn(digest("old/arm64.sig"), deleted)
        self.assertIn(digest("old.sig"), deleted)


class Packages(unittest.TestCase):
    def test_packages_come_from_images_toml(self):
        found = prune_images.packages(str(ROOT / "images.toml"))
        output = subprocess.run(
            ["python3", str(ROOT / ".github/scripts/matrix.py"), str(ROOT / "images.toml")],
            cwd=ROOT, capture_output=True, text=True, check=True,
        )
        lines = output.stdout.splitlines()
        merge = json.loads(lines[1].removeprefix("merge="))["include"]
        merge += json.loads(lines[3].removeprefix("debian_merge="))["include"]
        self.assertIn(("weddell", "forky"), {(e["image"], e["tag"]) for e in merge})
        self.assertEqual(set(found), {e["image"] for e in merge})
        for e in merge:
            registry, streams, required = found[e["image"]]
            self.assertEqual(registry, e["registry"])
            self.assertIn(e["tag"], streams)
            self.assertTrue({e["tag"], e["alias"]} <= required)
        # Not published, so never a stream to prune.
        self.assertNotIn("45-rpi", found["monk"][1])
        # The base mirror and the toolbox aren't images.toml images.
        self.assertNotIn("fedora-bootc", found)
        self.assertNotIn("bringup", found)

    def test_cli_floors(self):
        for argv in (["--max-age-days", "6"], ["--keep", "0"]):
            with self.subTest(argv=argv), self.assertRaises(SystemExit), \
                    patch("sys.stderr", new_callable=io.StringIO):
                prune_images.main(argv)



class Response:
    def __init__(self, body=b"{}", headers=None):
        self.body, self.headers = body, headers or {}

    def read(self):
        return self.body

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def http_error(code, retry_after=None):
    headers = {"Retry-After": retry_after} if retry_after else {}
    return urllib.error.HTTPError("https://x/y", code, "err", headers, io.BytesIO())


class Retry(unittest.TestCase):
    """_request retries reads that fail transiently, with the sleep patched."""

    def run_request(self, outcomes, method="GET"):
        """Returns (result or exception, urlopen calls, sleeps)."""
        sleeps = []
        with patch.object(prune_images.urllib.request, "urlopen", side_effect=outcomes) as urlopen, \
                patch.object(prune_images.time, "sleep", sleeps.append), \
                patch("sys.stdout", new_callable=io.StringIO):
            try:
                result = prune_images._request("https://x/y?q=1", method=method)
            except Exception as e:  # noqa: BLE001
                result = e
        return result, urlopen.call_count, sleeps

    def test_transient_failures_are_retried_with_backoff(self):
        for failure in (socket.timeout("The read operation timed out"),
                        urllib.error.URLError("connection refused"),
                        ConnectionResetError(),
                        http.client.IncompleteRead(b"x"),
                        http_error(429), http_error(500), http_error(503)):
            with self.subTest(failure=failure):
                result, calls, sleeps = self.run_request([failure, failure, Response(b"ok")])
                self.assertEqual(result[0], b"ok")
                self.assertEqual((calls, sleeps), (3, [1, 2]))

    def test_gives_up_after_the_attempts_and_raises_the_last_error(self):
        result, calls, sleeps = self.run_request([socket.timeout("timed out")] * 10)
        self.assertIsInstance(result, socket.timeout)
        self.assertEqual((calls, sleeps), (prune_images.ATTEMPTS, [1, 2, 4]))

    def test_other_client_errors_are_not_retried(self):
        for code in (400, 401, 403, 404):
            with self.subTest(code=code):
                result, calls, sleeps = self.run_request([http_error(code), Response()])
                self.assertEqual(result.code, code)
                self.assertEqual((calls, sleeps), (1, []))

    def test_retry_after_is_honoured_and_capped(self):
        _, _, sleeps = self.run_request([http_error(429, "7"), http_error(503, "86400"), Response()])
        self.assertEqual(sleeps, [7, prune_images.MAX_WAIT])
        _, _, sleeps = self.run_request([http_error(503, "Wed, 21 Oct 2026 07:28:00 GMT"), Response()])
        self.assertEqual(sleeps, [1])

    def test_delete_is_not_retried(self):
        for failure in (socket.timeout("timed out"), http_error(503)):
            with self.subTest(failure=failure):
                result, calls, sleeps = self.run_request([failure, Response()], method="DELETE")
                self.assertIs(result, failure)
                self.assertEqual((calls, sleeps), (1, []))

    def test_registry_get_retries_and_still_renews_the_token_on_401(self):
        with patch.object(prune_images.Registry, "_token", return_value="old"):
            client = prune_images.Registry("ghcr.io", "pinniped-os/monk")
        calls = []

        def urlopen(req, timeout):
            calls.append(req.get_header("Authorization"))
            if len(calls) == 1:
                raise socket.timeout("timed out")
            if len(calls) == 2:
                raise http_error(401)
            return Response(b"ok")
        with patch.object(prune_images.urllib.request, "urlopen", urlopen), \
                patch.object(prune_images.Registry, "_token", return_value="new"), \
                patch.object(prune_images.time, "sleep"), \
                patch("sys.stdout", new_callable=io.StringIO):
            body, _ = client._get("https://ghcr.io/v2/x")
        self.assertEqual(body, b"ok")
        self.assertEqual(calls, ["Bearer old", "Bearer old", "Bearer new"])

    def test_package_that_keeps_timing_out_deletes_nothing(self):
        p = Package()
        p.image("now", ["45"], age_days=1)
        deleted = []
        registry = FakeRegistry(p)

        def tags():
            return prune_images._request("https://ghcr.io/v2/x/tags/list")[0]
        registry.tags = tags
        args = argparse.Namespace(delete=True, max_age_days=90, keep=1, max_delete=1000, org="")
        with patch.object(prune_images, "list_versions", return_value=p.versions), \
                patch.object(prune_images, "Registry", registry), \
                patch.object(prune_images, "delete_version", lambda *a: deleted.append(a)), \
                patch.object(prune_images.urllib.request, "urlopen", side_effect=socket.timeout("timed out")), \
                patch.object(prune_images.time, "sleep"), \
                patch("sys.stdout", new_callable=io.StringIO) as out:
            ok = prune_images.prune_package("monk", "ghcr.io/pinniped-os", {"45"}, {"45"}, args, "t", "a", [])
        self.assertFalse(ok)
        self.assertEqual(deleted, [])
        self.assertIn("timed out; deleting nothing", out.getvalue())


class FakeRegistry:
    def __init__(self, package, extra_tags=()):
        self.package, self.extra_tags = package, list(extra_tags)

    def __call__(self, host, repository, user="", password=""):
        return self

    def tags(self):
        return [t for v in self.package.versions for t in v.tags] + self.extra_tags

    def manifest(self, d):
        return self.package.manifests[d]


class PrunePackage(unittest.TestCase):
    """prune_package with the GitHub and registry calls faked."""

    def setUp(self):
        self.p = Package()
        self.p.image("now", ["45", "fedora", f"45-{day(1)}"], age_days=1)
        self.p.image("old", [f"45-{day(200)}"], age_days=200)
        self.deleted = []

    def run_prune(self, delete=False, max_delete=1000, extra_tags=(), fail=()):
        args = argparse.Namespace(delete=delete, max_age_days=90, keep=1, max_delete=max_delete, org="")

        def delete_version(org, repo, token, version):
            if version.digest in fail:
                raise OSError("HTTP 403")
            self.deleted.append(version.digest)

        summary = []
        with patch.object(prune_images, "list_versions", return_value=self.p.versions), \
                patch.object(prune_images, "Registry", FakeRegistry(self.p, extra_tags)), \
                patch.object(prune_images, "delete_version", delete_version), \
                patch("sys.stdout", new_callable=io.StringIO) as out:
            ok = prune_images.prune_package("monk", "ghcr.io/pinniped-os", {"45"}, {"45", "fedora"},
                                            args, "token", "actor", summary)
        return ok, out.getvalue(), summary

    def test_dry_run_deletes_nothing_and_logs_everything(self):
        ok, out, summary = self.run_prune()
        self.assertTrue(ok)
        self.assertEqual(self.deleted, [])
        self.assertEqual(out.count("would delete "), 6)
        self.assertIn(f"45-{day(200)}", out)
        self.assertIn("dry run", summary[0])

    def test_delete_goes_parents_first(self):
        ok, _, summary = self.run_prune(delete=True)
        self.assertTrue(ok)
        self.assertEqual(len(self.deleted), 6)
        self.assertLess(self.deleted.index(digest("old")), self.deleted.index(digest("old/amd64")))
        self.assertLess(self.deleted.index(digest("old")), self.deleted.index(digest("old.sig")))
        self.assertNotIn(digest("now"), self.deleted)
        self.assertIn("deleted 6, failed 0", summary[0])

    def test_failed_delete_is_reported(self):
        ok, out, _ = self.run_prune(delete=True, fail={digest("old")})
        self.assertFalse(ok)
        self.assertEqual(self.deleted, [])
        self.assertIn("HTTP 403", out)

    def test_tag_mismatch_aborts(self):
        ok, out, summary = self.run_prune(delete=True, extra_tags=["45-droidc"])
        self.assertFalse(ok)
        self.assertEqual(self.deleted, [])
        self.assertIn("disagree", out)
        self.assertIn("aborted", summary[0])

    def test_manifest_failure_aborts(self):
        registry = FakeRegistry(self.p)

        def manifest(d):
            raise OSError("HTTP 500")
        registry.manifest = manifest
        with patch.object(prune_images, "list_versions", return_value=self.p.versions), \
                patch.object(prune_images, "Registry", registry), \
                patch.object(prune_images, "delete_version", lambda *a: self.deleted.append(a)), \
                patch("sys.stdout", new_callable=io.StringIO):
            args = argparse.Namespace(delete=True, max_age_days=90, keep=1, max_delete=1000, org="")
            ok = prune_images.prune_package("monk", "ghcr.io/pinniped-os", {"45"}, {"45"}, args, "t", "a", [])
        self.assertFalse(ok)
        self.assertEqual(self.deleted, [])

    def test_over_the_limit_deletes_nothing(self):
        ok, out, _ = self.run_prune(delete=True, max_delete=5)
        self.assertFalse(ok)
        self.assertEqual(self.deleted, [])
        self.assertIn("over --max-delete 5", out)

    def test_main_exits_nonzero_when_a_package_aborts(self):
        with patch.dict(os.environ, {"GH_TOKEN": "t"}), \
                patch.object(prune_images, "prune_package", side_effect=[True, False, True]) as pp, \
                patch.object(prune_images, "packages", return_value={
                    "a": ("ghcr.io/x", {"45"}, {"45"}), "b": ("ghcr.io/x", {"45"}, {"45"}),
                    "c": ("ghcr.io/x", {"45"}, {"45"})}), \
                patch("sys.stdout", new_callable=io.StringIO):
            self.assertEqual(prune_images.main([]), 1)
        self.assertEqual(pp.call_count, 3)
        self.assertFalse(pp.call_args.args[4].delete)


if __name__ == "__main__":
    unittest.main()
