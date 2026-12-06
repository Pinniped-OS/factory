"""The rollback guard (system_files/shared/usr/libexec/pinniped-os/update-guard).

Canned `bootc status --format=json` output stands in for bootc and a fake
skopeo for the registry. tests/vm/boot.sh checks the installed guard in a
VM after a real `bootc rollback`.
"""

import hashlib
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "system_files/shared/usr/libexec/pinniped-os/update-guard"
DROP_IN = (ROOT / "system_files/shared/usr/lib/systemd/system"
           / "bootc-fetch-apply-updates.service.d/20-pinniped-rollback-pause.conf")

# Don't leave a __pycache__ next to the script in system_files.
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("update_guard", str(SCRIPT))
spec = importlib.util.spec_from_loader("update_guard", loader)
guard = importlib.util.module_from_spec(spec)
loader.exec_module(guard)

REF = "ghcr.io/pinniped-os/monk:45"
OLD, NEW, NEWER = ("sha256:" + c * 64 for c in "abc")


def entry(digest, ref=REF):
    if digest is None:
        return None
    return {
        "image": {
            "image": {"image": ref, "transport": "registry"},
            "version": "45.20261201",
            "timestamp": None,
            "imageDigest": digest,
            "architecture": "amd64",
        },
        "cachedUpdate": None,
        "incompatible": False,
        "pinned": False,
        "store": "ostreeContainer",
        "ostree": {"checksum": "0" * 64, "deploySerial": 0, "stateroot": "default"},
    }


def status(booted, rollback=None, staged=None, queued=False, ref=REF, rollback_ref=REF):
    return {
        "apiVersion": "org.containers.bootc/v1",
        "kind": "BootcHost",
        "metadata": {"name": "host"},
        "spec": {"image": {"image": ref, "transport": "registry"},
                 "bootOrder": "rollback" if queued else "default"},
        "status": {
            "staged": entry(staged, ref),
            "booted": entry(booted, ref),
            "rollback": entry(rollback, rollback_ref),
            "rollbackQueued": queued,
            "type": "bootcHost",
        },
    }


def marker(digest=OLD, from_digest=NEW):
    return {"image": REF, "digest": digest, "from_image": REF, "from_digest": from_digest,
            "since": "2026-12-01T00:00:00Z"}


class Detect(unittest.TestCase):
    def test_rollback(self):
        before = guard.boot_record(status(NEW, OLD))
        found = guard.detect_rollback(before, status(OLD, NEW))
        self.assertEqual((found["digest"], found["from_digest"], found["image"]), (OLD, NEW, REF))

    def test_rollback_from_a_switch(self):
        other = "10.0.2.2:5000/monk:new"
        before = guard.boot_record(status(NEW, OLD, ref=other, rollback_ref=REF))
        found = guard.detect_rollback(before, status(OLD, NEW, rollback_ref=other))
        self.assertEqual((found["image"], found["from_image"], found["from_digest"]), (REF, other, NEW))

    def test_not_a_rollback(self):
        for previous, now in (
                (None, status(OLD, NEW)),  # first boot with the guard
                (guard.boot_record(status(OLD)), status(OLD)),  # same boot again
                (guard.boot_record(status(OLD)), status(NEW, OLD)),  # an update
                (guard.boot_record(status(NEW, OLD)), status(NEWER, NEW)),  # another
                (guard.boot_record(status(NEW, OLD)), status(NEW, OLD)),  # a reboot
                (guard.boot_record(status(OLD, OLD)), status(OLD, OLD))):  # one image twice
            with self.subTest(previous=previous, now=now["status"]["booted"]):
                self.assertIsNone(guard.detect_rollback(previous, now))


class Decide(unittest.TestCase):
    def test_no_pause(self):
        self.assertEqual(guard.decide(status(OLD, NEW), None, None), (True, False, None))

    def test_paused_while_the_registry_has_nothing_newer(self):
        for registry in ({NEW}, {OLD}, {"sha256:" + "f" * 64, NEW}):
            with self.subTest(registry=registry):
                run, clear, message = guard.decide(status(OLD, NEW), marker(), registry)
                self.assertEqual((run, clear), (False, False))
                self.assertIn("paused", message)
                self.assertIn("update-guard resume", message)

    def test_paused_if_the_registry_cannot_be_checked(self):
        run, clear, message = guard.decide(status(OLD, NEW), marker(), None)
        self.assertEqual((run, clear), (False, False))
        self.assertIn("couldn't be checked", message)

    def test_resumes_on_a_newer_image(self):
        run, clear, message = guard.decide(status(OLD, NEW), marker(), {NEWER})
        self.assertEqual((run, clear), (True, True))
        self.assertIn("resuming", message)

    def test_resumes_once_the_booted_image_changed(self):
        run, clear, _ = guard.decide(status(NEWER, OLD), marker(), {NEW})
        self.assertEqual((run, clear), (True, True))

    def test_queued_rollback(self):
        for pause in (None, marker()):
            with self.subTest(marker=pause):
                run, _, message = guard.decide(status(OLD, NEW, queued=True), pause, {NEWER})
                self.assertFalse(run)
                self.assertIn("rollback is queued", message)


class Digests(unittest.TestCase):
    def test_index(self):
        raw = json.dumps({
            "schemaVersion": 2,
            "mediaType": "application/vnd.oci.image.index.v1+json",
            "manifests": [
                {"digest": OLD, "platform": {"architecture": "arm64", "os": "linux"}},
                {"digest": NEW, "platform": {"architecture": "amd64", "os": "linux"}},
                {"digest": NEWER, "platform": {"architecture": "arm", "os": "linux", "variant": "v6"}},
            ],
        }, indent=2).encode()
        index = "sha256:" + hashlib.sha256(raw).hexdigest()
        self.assertEqual(guard.manifest_digests(raw, "x86_64"), {index, NEW})
        self.assertEqual(guard.manifest_digests(raw, "aarch64"), {index, OLD})
        self.assertEqual(guard.manifest_digests(raw, "armv7l"), {index})

    def test_single_manifest(self):
        raw = b'{"schemaVersion": 2, "layers": []}\n'
        self.assertEqual(guard.manifest_digests(raw, "x86_64"),
                         {"sha256:" + hashlib.sha256(raw).hexdigest()})


class Command(unittest.TestCase):
    """The script as systemd runs it, with fake bootc and skopeo."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(subprocess.run, ["rm", "-rf", str(self.root)])
        bindir = self.root / "bin"
        bindir.mkdir()
        fakes = {
            "bootc": '#!/bin/sh\n[ -z "$BOOTC_FAIL" ] || exit 1\ncat "$STATUS"\n',
            "skopeo": '#!/bin/sh\necho "skopeo $*" >> "$CALLS"\n'
                      '[ -s "$MANIFEST" ] || exit 1\ncat "$MANIFEST"\n',
        }
        for name, content in fakes.items():
            (bindir / name).write_text(content)
            (bindir / name).chmod(0o755)
        self.state, self.motd = self.root / "state", self.root / "motd.d"
        self.status, self.manifest = self.root / "status.json", self.root / "manifest"
        self.calls = self.root / "calls"
        self.env = {
            **os.environ,
            "PATH": f"{bindir}:{os.environ['PATH']}",
            "PINNIPED_STATE_DIR": str(self.state),
            "PINNIPED_MOTD_DIR": str(self.motd),
            "STATUS": str(self.status),
            "MANIFEST": str(self.manifest),
            "CALLS": str(self.calls),
        }
        self.env.pop("BOOTC_FAIL", None)

    def run_guard(self, *args, bootc=None, registry=None, **env):
        if bootc is not None:
            self.status.write_text(json.dumps(bootc))
        if registry is not None:
            self.manifest.write_bytes(registry)
        return subprocess.run([str(SCRIPT), *args], env={**self.env, **env},
                              text=True, capture_output=True, timeout=30)

    def boot(self, bootc):
        result = self.run_guard("boot", bootc=bootc)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    @staticmethod
    def manifest_for(digest_seed):
        return json.dumps({"schemaVersion": 2, "config": {"digest": digest_seed}}).encode()

    def test_rollback_pauses_until_a_newer_image(self):
        old_raw, new_raw, newer_raw = (self.manifest_for(d) for d in (OLD, NEW, NEWER))
        old, new, newer = ("sha256:" + hashlib.sha256(r).hexdigest()
                           for r in (old_raw, new_raw, newer_raw))
        self.boot(status(old))
        self.boot(status(new, old))  # an update: not paused
        self.assertFalse((self.state / "updates-paused.json").exists())
        self.assertEqual(self.run_guard("check").returncode, 0)

        result = self.boot(status(old, new))  # the rollback
        self.assertIn("pausing automatic updates", result.stdout)
        paused = json.loads((self.state / "updates-paused.json").read_text())
        self.assertEqual((paused["digest"], paused["from_digest"]), (old, new))
        self.assertIn(f"rolled back from {new}", (self.motd / "50-pinniped-updates-paused").read_text())
        self.assertIn("paused", self.run_guard("status").stdout)

        # The registry still has the image rolled back from, or the booted one.
        for raw in (new_raw, old_raw):
            result = self.run_guard("check", registry=raw)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("Automatic updates are paused", result.stdout)
        self.assertIn(f"docker://{REF}", self.calls.read_text())
        # Unreachable: stays paused.
        self.manifest.write_bytes(b"")
        self.assertEqual(self.run_guard("check").returncode, 1)
        # A reboot keeps the pause and the login message.
        (self.motd / "50-pinniped-updates-paused").unlink()
        self.boot(status(old, new))
        self.assertTrue((self.motd / "50-pinniped-updates-paused").exists())
        self.assertTrue((self.state / "updates-paused.json").exists())
        # The VM test's stand-in for the registry.
        self.assertEqual(self.run_guard("check", "--registry-digest", new).returncode, 1)

        result = self.run_guard("check", registry=newer_raw)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("resuming", result.stdout)
        self.assertFalse((self.state / "updates-paused.json").exists())
        self.assertFalse((self.motd / "50-pinniped-updates-paused").exists())

    def test_resume_and_moving_on(self):
        self.boot(status(NEW, OLD))
        self.boot(status(OLD, NEW))
        self.assertEqual(self.run_guard("check", "--registry-digest", NEW).returncode, 1)
        result = self.run_guard("resume")
        self.assertEqual(result.returncode, 0)
        self.assertIn("resumed", result.stdout)
        self.assertEqual(self.run_guard("check", "--registry-digest", NEW).returncode, 0)
        self.assertIn("not paused", self.run_guard("status").stdout)

        # A manual upgrade to a newer image ends the pause at the next boot.
        self.boot(status(NEW, OLD))
        self.boot(status(OLD, NEW))
        self.assertTrue((self.state / "updates-paused.json").exists())
        result = self.boot(status(NEWER, OLD))
        self.assertIn("automatic updates resume", result.stdout)
        self.assertFalse((self.state / "updates-paused.json").exists())

    def test_queued_rollback_skips_without_a_pause(self):
        result = self.run_guard("check", bootc=status(NEW, OLD, queued=True))
        self.assertEqual(result.returncode, 1)
        self.assertIn("rollback is queued", result.stdout)
        self.assertFalse(self.calls.exists())

    def test_failures(self):
        # No pause: a broken bootc or guard never blocks the update.
        self.assertEqual(self.run_guard("check", BOOTC_FAIL="1").returncode, 0)
        self.status.write_text("not json")
        self.assertEqual(self.run_guard("check").returncode, 0)
        # Paused: they skip it.
        self.state.mkdir()
        (self.state / "updates-paused.json").write_text(json.dumps(marker()))
        self.assertEqual(self.run_guard("check", BOOTC_FAIL="1").returncode, 1)
        self.assertEqual(self.run_guard("check").returncode, 1)
        # Not a registry image: can't check, stays paused.
        local = status(OLD, NEW)
        local["status"]["booted"]["image"]["image"]["transport"] = "containers-storage"
        self.assertEqual(self.run_guard("check", bootc=local).returncode, 1)
        self.assertFalse(self.calls.exists())
        # A boot with bootc failing logs it but doesn't fail the unit, which
        # would mark the whole boot degraded.
        failed = self.run_guard("boot", BOOTC_FAIL="1")
        self.assertEqual(failed.returncode, 0)
        self.assertIn("could not record this boot", failed.stdout + failed.stderr)
        for args in ((), ("nope",), ("check", "--registry-digest"), ("status", "x")):
            with self.subTest(args=args):
                self.assertEqual(self.run_guard(*args).returncode, 2)

    def test_drop_in(self):
        self.assertIn("ExecCondition=/usr/libexec/pinniped-os/update-guard check\n",
                      DROP_IN.read_text())


if __name__ == "__main__":
    unittest.main()
