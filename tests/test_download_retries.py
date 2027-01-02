"""Every curl in an image build must survive a dropped connection (#448).

Run: python3 -m unittest discover -s tests -p test_download_retries.py -v
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CURL = re.compile(r"\bcurl\s+-[^|;&\n]*")


def curls(text):
    """The curl commands in a shell script, each on one line."""
    lines = [l for l in text.splitlines() if not l.lstrip().startswith("#")]
    return CURL.findall("\n".join(lines).replace("\\\n", " "))


def retries(command):
    """Whether curl tries again after a broken handshake: --retry alone doesn't."""
    words = command.split()
    return "--retry" in words and "--retry-all-errors" in words


class DownloadRetries(unittest.TestCase):
    def test_every_curl_retries_all_errors(self):
        found = 0
        for folder in ("build_files", "debian"):
            for path in sorted((ROOT / folder).rglob("*.sh")):
                for command in curls(path.read_text()):
                    found += 1
                    with self.subTest(file=str(path.relative_to(ROOT)), command=command):
                        self.assertTrue(
                            retries(command), "add --retry 5 --retry-all-errors")
        self.assertGreaterEqual(found, 3)

    def test_finds_what_it_should(self):
        self.assertEqual(curls("apt-get install curl file\n# curl -f x\n"), [])
        [command] = curls("curl -f --retry 3 \\\n    -o a https://b\necho --retry-all-errors\n")
        self.assertFalse(retries(command))
        [command] = curls("curl -f --retry 3 \\\n    --retry-all-errors https://b | sh\n")
        self.assertTrue(retries(command))


if __name__ == "__main__":
    unittest.main()
