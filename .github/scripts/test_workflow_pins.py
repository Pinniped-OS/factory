"""Tests for the workflow action pinning check."""

import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("check_workflow_pins.py")
SHA = "11d5960a326750d5838078e36cf38b85af677262"


class WorkflowPins(unittest.TestCase):
    def run_check(self, files):
        with tempfile.TemporaryDirectory() as directory:
            for name, contents in files.items():
                (Path(directory) / name).write_text(contents)
            return subprocess.run(
                ["python3", str(SCRIPT), directory], text=True, capture_output=True
            )

    def test_pinned_and_allowed_references(self):
        result = self.run_check({
            "ok.yml": f"""
steps:
  - uses: actions/checkout@{SHA} # v4.4.0
  - uses: "owner/repo/action@{SHA.upper()}"
  - uses: ./.github/actions/local
job:
  uses: Pinniped-OS/factory/.github/workflows/build.yml@main
  other: {{uses: 'actions/checkout@{SHA}', name: checkout}}
  run: |
    uses: this-is-shell-text
""",
        })
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_unpinned_and_invalid_refs_in_all_files(self):
        result = self.run_check({
            "a.yml": """
steps:
  - uses: actions/checkout@v4
  - uses: actions/cache@abc
  - uses: actions/cache@123456789012345678901234567890123456789g
  - uses: actions/cache
  - uses: docker://alpine:latest
  - uses: Pinniped-OS/factory/action@main
  - uses: Pinniped-OS-extra/factory/.github/workflows/build.yml@main
""",
            "b.yml": """
job:
  'uses': "other/repo/.github/workflows/build.yml@main"
  step: {uses: actions/checkout@v4}
""",
        })
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr.count("unpinned uses:"), 9, result.stderr)
        self.assertIn("a.yml:3:", result.stderr)
        self.assertIn("b.yml:4:", result.stderr)

    def test_comments_and_block_scalars_are_not_action_references(self):
        result = self.run_check({
            "ok.yml": """
# uses: actions/checkout@v4
steps:
  - run: | # script
      uses: actions/checkout@v4
      echo hello
  - run: >-
      uses: actions/checkout@v4
""",
        })
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_unpinned_reference_after_block_scalar_is_checked(self):
        result = self.run_check({
            "bad.yml": """
steps:
  - run: |
      echo hello
    uses: actions/checkout@v4
""",
        })
        self.assertEqual(result.returncode, 1)
        self.assertIn("bad.yml:5:", result.stderr)


if __name__ == "__main__":
    unittest.main()
