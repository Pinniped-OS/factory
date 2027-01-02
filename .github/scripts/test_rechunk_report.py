"""Tests for rechunk.sh's report of what an update downloads.

The report compares the new image with the published one. It must never fail
the build: ghcr.io can list a manifest and then answer "manifest unknown".
"""
import json
import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("rechunk.sh")
START = "# What a client updating from the published image would download."
END = '} | tee -a "${summary}"\n'

# Stands in for skopeo: the tag answers from index.json, a digest from
# child.json, and a missing file is a registry that doesn't have it.
SKOPEO = """#!/usr/bin/env bash
case "${!#}" in
    *@sha256:*) file=child.json ;;
    *) file=index.json ;;
esac
cat "${FIXTURES}/${file}" 2> /dev/null && exit
echo "manifest unknown" >&2
exit 1
"""


def layer(name, size):
    return {"digest": f"sha256:{name}", "size": size}


INDEX = {"manifests": [{"platform": {"architecture": "arm64"}, "digest": "sha256:old"}]}


class RechunkReport(unittest.TestCase):
    def report(self, index=None, child=None):
        text = SCRIPT.read_text()
        self.assertEqual(text.count(START), 1)
        block = text[text.index(START):]
        block = block[:block.index(END) + len(END)]
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            skopeo = tmp / "skopeo"
            skopeo.write_text(SKOPEO)
            skopeo.chmod(0o755)
            new = {"layers": [layer("a", 2_000_000_000), layer("b", 1_000_000_000)]}
            for name, content in {"new": new, "index": index, "child": child}.items():
                if content is not None:
                    (tmp / f"{name}.json").write_text(json.dumps(content))
            env = dict(os.environ, PATH=f"{tmp}:{os.environ['PATH']}", FIXTURES=str(tmp),
                       PREVIOUS="ghcr.io/example/image:tag", DEST="ghcr.io/example/image",
                       arch="arm64", manifest=str(tmp / "new.json"), summary=str(tmp / "summary"))
            result = subprocess.run(["bash", "-c", "set -euo pipefail\n" + block],
                                    env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout, (tmp / "summary").read_text()

    def test_compares_with_the_published_image(self):
        out, summary = self.report(INDEX, {"layers": [layer("a", 2_000_000_000)]})
        self.assertIn("Same as ghcr.io/example/image@sha256:old: 1 layers, 2 GB; an update downloads 1 GB", summary)
        self.assertNotIn("::warning::", out)

    def test_listed_manifest_the_registry_does_not_have(self):
        out, summary = self.report(INDEX)
        self.assertIn("::warning::Couldn't read ghcr.io/example/image@sha256:old", out)
        self.assertIn("2 layers, 3 GB compressed", summary)
        self.assertIn("No published image could be read", summary)
        self.assertNotIn("an update downloads", summary)

    def test_answer_that_is_not_an_image(self):
        out, summary = self.report(INDEX, {"errors": []})
        self.assertIn("::warning::", out)
        self.assertIn("No published image could be read", summary)

    def test_nothing_published(self):
        out, summary = self.report()
        self.assertNotIn("::warning::", out)
        self.assertIn("No published image could be read", summary)

    def test_arch_not_published(self):
        out, summary = self.report({"manifests": []})
        self.assertIn("has no arm64 image yet", out)
        self.assertIn("No published image could be read", summary)


if __name__ == "__main__":
    unittest.main()
