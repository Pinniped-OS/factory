"""Tests for apt-install.sh. Run: python3 -m unittest discover -s .github/scripts -p test_apt_install.py"""

import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "apt-install.sh"

UBUNTU_SOURCES = """Types: deb
URIs: http://azure.archive.ubuntu.com/ubuntu/
Suites: noble noble-updates
Components: main restricted universe multiverse
"""
UBUNTU_MIRROR_LIST = "deb mirror+file:/etc/apt/apt-mirrors.txt noble main\n"
UBUNTU_PORTS = "Types: deb\nURIs: http://ports.ubuntu.com/ubuntu-ports/\nSuites: noble\n"
MICROSOFT = "deb [arch=amd64] https://packages.microsoft.com/ubuntu/24.04/prod noble main\n"
DOCKER = "Types: deb\nURIs: https://download.docker.com/linux/ubuntu\nSuites: noble\n"

# A fake apt-get: records each call, and fails "update" while a Microsoft
# source is present (as the runner's 403 did) or for FAIL_UPDATE/FAIL_INSTALL
# more calls.
FAKE_APT = """#!/usr/bin/env bash
echo "$*" >> "$APT_LOG"
op=""
for a in "$@"; do case "$a" in update|install) op="$a"; break ;; esac; done
count="$APT_LOG.$op"
n=$(( $(cat "$count" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$count"
if [[ "$op" == update ]]; then
  if ls "$APT_SOURCES_DIR"/*microsoft* >/dev/null 2>&1; then
    echo "E: Failed to fetch https://packages.microsoft.com/ InRelease 403 Forbidden"; exit 100
  fi
  [[ "$n" -le "${FAIL_UPDATE:-0}" ]] && { echo "E: transient"; exit 100; }
fi
if [[ "$op" == install ]]; then
  [[ "$n" -le "${FAIL_INSTALL:-0}" ]] && { echo "E: Unable to locate package"; exit 100; }
fi
exit 0
"""


class AptInstall(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.sources = self.tmp / "sources.list.d"
        self.sources.mkdir()
        self.log = self.tmp / "apt.log"
        fake = self.tmp / "fake-apt-get"
        fake.write_text(FAKE_APT)
        fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
        self.fake = fake

    def source(self, name, text):
        (self.sources / name).write_text(text)

    def run_script(self, *args, **env):
        environment = {
            **os.environ,
            "SUDO": "",
            "APT_GET": str(self.fake),
            "APT_SOURCES_DIR": str(self.sources),
            "APT_RETRY_DELAY": "0",
            "APT_LOG": str(self.log),
            **{key: str(value) for key, value in env.items()},
        }
        return subprocess.run(
            ["bash", str(SCRIPT), *args], env=environment, text=True,
            capture_output=True, check=False,
        )

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def remaining(self):
        return sorted(path.name for path in self.sources.iterdir())

    def test_keeps_ubuntu_sources_and_drops_the_rest(self):
        self.source("ubuntu.sources", UBUNTU_SOURCES)
        self.source("mirror.list", UBUNTU_MIRROR_LIST)
        self.source("ports.sources", UBUNTU_PORTS)
        self.source("microsoft-prod.list", MICROSOFT)
        self.source("docker.list", DOCKER)
        self.source("README", "not a source")
        result = self.run_script("--no-install-recommends", "qemu-system-x86", "ovmf")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.remaining(), ["README", "mirror.list", "ports.sources", "ubuntu.sources"]
        )
        calls = self.calls()
        self.assertEqual(len(calls), 2)
        self.assertIn("update", calls[0])
        self.assertIn("Acquire::Retries=3", calls[0])
        self.assertIn("install -y --no-install-recommends qemu-system-x86 ovmf", calls[1])

    def test_microsoft_403_no_longer_fails_the_update(self):
        self.source("ubuntu.sources", UBUNTU_SOURCES)
        self.source("microsoft-prod.list", MICROSOFT)
        result = self.run_script("qemu-system-x86")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remaining(), ["ubuntu.sources"])

    def test_retries_a_transient_update_failure(self):
        result = self.run_script("zstd", FAIL_UPDATE=2)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len([c for c in self.calls() if " update" in c]), 3)

    def test_fails_when_the_archive_stays_unreachable(self):
        result = self.run_script("zstd", FAIL_UPDATE=99)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.calls()), 3)
        self.assertNotIn("install", " ".join(self.calls()))

    def test_retries_a_transient_install_failure(self):
        result = self.run_script("zstd", FAIL_INSTALL=1)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_fails_when_the_install_keeps_failing(self):
        result = self.run_script("no-such-package", FAIL_INSTALL=99)
        self.assertNotEqual(result.returncode, 0)

    def test_no_update_skips_cleanup_and_update(self):
        self.source("microsoft-prod.list", MICROSOFT)
        result = self.run_script("--no-update", "--no-install-recommends", "qemu-efi-arm")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remaining(), ["microsoft-prod.list"])
        self.assertEqual(len(self.calls()), 1)
        self.assertIn("install -y --no-install-recommends qemu-efi-arm", self.calls()[0])

    def test_needs_a_package(self):
        self.assertEqual(self.run_script().returncode, 2)
        self.assertEqual(self.run_script("--no-update").returncode, 2)
        self.assertEqual(self.calls(), [])

    def test_missing_sources_dir_is_fine(self):
        result = self.run_script("zstd", APT_SOURCES_DIR=self.tmp / "absent")
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
