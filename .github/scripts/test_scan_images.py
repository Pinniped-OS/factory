"""Tests for the published image vulnerability scan."""

import io
import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import scan_images

ROOT = Path(__file__).resolve().parents[2]


class ScanMatrix(unittest.TestCase):
    def test_published_stable_tags_and_architectures(self):
        entries = scan_images.scan_matrix()["include"]
        output = subprocess.run(
            ["python3", str(ROOT / ".github/scripts/matrix.py")],
            cwd=ROOT, capture_output=True, text=True, check=True,
        )
        merge = json.loads(output.stdout.splitlines()[1].removeprefix("merge="))["include"]
        self.assertEqual(
            {(e["id"], e["scan_tag"], e["arches"]) for e in entries},
            {(e["id"], tag, e["arches"]) for e in merge for tag in (e["tag"], e["alias"])},
        )
        self.assertEqual(len(entries), 2 * len(merge))
        self.assertNotIn("hooded-sdm845", {e["id"] for e in entries})


class Scan(unittest.TestCase):
    def test_scans_and_combines_architectures(self):
        commands = []

        def run(command, **kwargs):
            commands.append(command)
            if command[:2] == ["skopeo", "inspect"]:
                return subprocess.CompletedProcess(command, 0, b"manifest", b"")
            if command[1] == "image":
                path = Path(command[command.index("--output") + 1])
                path.write_text(json.dumps({
                    "Results": [{"Target": "image (fedora 45)", "Vulnerabilities": [
                        {"id": "CVE", "PkgPath": "app/requirements.txt"},
                    ]}],
                }))
            return subprocess.CompletedProcess(command, 0)

        with tempfile.TemporaryDirectory() as temp, patch("scan_images.subprocess.run", side_effect=run):
            summary = io.StringIO()
            self.assertTrue(scan_images.scan("ghcr.io/test/image:45", ["x86_64", "aarch64"], Path(temp), summary))
            report = json.loads((Path(temp) / "combined.json").read_text())
            self.assertEqual([r["Target"] for r in report["Results"]],
                             ["x86_64/image (fedora 45)", "aarch64/image (fedora 45)"])
            self.assertEqual([r["Vulnerabilities"][0]["PkgPath"] for r in report["Results"]],
                             ["x86_64/app/requirements.txt", "aarch64/app/requirements.txt"])
            self.assertIn("x86_64: 1", summary.getvalue())
            self.assertIn("aarch64: 1", summary.getvalue())
            self.assertEqual([c[c.index("--platform") + 1] for c in commands if "--platform" in c],
                             ["linux/amd64", "linux/arm64"])
            self.assertTrue(all(c[c.index("--exit-code") + 1] == "0" for c in commands if "--exit-code" in c))
            digest = hashlib.sha256(b"manifest").hexdigest()
            self.assertEqual([c[-1] for c in commands if "--platform" in c],
                             [f"ghcr.io/test/image@sha256:{digest}"] * 2)
            self.assertEqual(commands[-1][:2], ["trivy", "convert"])

    def test_missing_and_inaccessible_tags_are_skipped(self):
        for error in ("manifest unknown", "name unknown", "invalid status code from registry 403 (Forbidden)"):
            with self.subTest(error=error), tempfile.TemporaryDirectory() as temp:
                result = subprocess.CompletedProcess([], 1, b"", error.encode())
                with patch("scan_images.subprocess.run", return_value=result) as run:
                    summary = io.StringIO()
                    self.assertFalse(scan_images.scan("ghcr.io/test/image:45", ["x86_64"], Path(temp), summary))
                    self.assertIn("Skipped", summary.getvalue())
                    self.assertEqual(run.call_count, 1)

    def test_registry_and_scan_errors_are_not_hidden(self):
        with tempfile.TemporaryDirectory() as temp:
            with patch("scan_images.subprocess.run", return_value=subprocess.CompletedProcess([], 1, b"", b"timeout")):
                with self.assertRaisesRegex(RuntimeError, "timeout"):
                    scan_images.scan("ghcr.io/test/image:45", ["x86_64"], Path(temp), io.StringIO())
            with patch("scan_images.subprocess.run", side_effect=[
                subprocess.CompletedProcess([], 0, b"manifest", b""),
                subprocess.CalledProcessError(1, "trivy"),
            ]):
                with self.assertRaises(subprocess.CalledProcessError):
                    scan_images.scan("ghcr.io/test/image:45", ["x86_64"], Path(temp), io.StringIO())


if __name__ == "__main__":
    unittest.main()
