"""The VM harness's control flow, with podman, QEMU and SSH faked.

tests/vm/boot.sh itself needs root, KVM and minutes per run; the vm-boot job
in build.yml runs it for real. This checks what the fakes can: each check
fails the run, failures leave the diagnostics behind, and the phases split.
"""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("boot.sh")
IMAGE = "localhost/monk:45"
TARGET = "ghcr.io/pinniped-os/monk:45"

FAKES = {
    # Runs podman (the install) through the fake below, anything else as is.
    "sudo": '#!/bin/bash\nexec "$@"\n',
    "podman": r"""#!/bin/bash
echo "podman $*" >> "$CALLS"
[ "$FAILURE" != install ] || { echo "install failed"; exit 1; }
echo "Installation complete!"
""",
    # Stays up until "poweroff" arrives over the fake SSH.
    "qemu-system-x86_64": r"""#!/bin/bash
echo "qemu $*" >> "$CALLS"
[ "$FAILURE" != qemu ] || exit 1
trap 'exit 0' TERM
while [ ! -e "$POWEROFF" ]; do sleep 0.1; done
""",
    "ssh": r"""#!/bin/bash
echo "ssh $*" >> "$CALLS"
case "$*" in
  *"root@127.0.0.1 true") [ "$FAILURE" != ssh ] && [ "$FAILURE" != qemu ] ;;
  *is-system-running*)
    if [ "$FAILURE" = systemd ]; then echo degraded; exit 1; fi
    echo running ;;
  *"bootc status"*)
    printf '{"status":{"booted":{"image":{"image":{"image":"%s"}}}}}\n' "$BOOTED" ;;
  *useradd*) cat > /dev/null ;;
  *vmtest@*)
    [ "$FAILURE" = brew ] || echo "Homebrew 4.6.0"
    [ "$FAILURE" = flatpak ] || echo flathub ;;
  *"systemctl --failed"*) echo "0 loaded units listed." ;;
  *journalctl*) echo "a journal line" ;;
  *poweroff*) touch "$POWEROFF" ;;
esac
""",
}


class BootHarness(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(subprocess.run, ["rm", "-rf", str(self.root)])
        bindir = self.root / "bin"
        bindir.mkdir()
        for name, content in FAKES.items():
            command = bindir / name
            command.write_text(content)
            command.chmod(0o755)
        for name in ("code.fd", "vars.fd"):
            (self.root / name).touch()
        self.logs = self.root / "logs"
        self.calls = self.root / "calls"
        self.env = {
            **os.environ,
            "PATH": f"{bindir}:{os.environ['PATH']}",
            "VM_WORK": str(self.logs),
            "OVMF_CODE": str(self.root / "code.fd"),
            "OVMF_VARS": str(self.root / "vars.fd"),
            "VM_DISK_SIZE": "1M",
            "BOOT_TIMEOUT": "10",
            "CALLS": str(self.calls),
            "POWEROFF": str(self.root / "poweroff"),
            "BOOTED": TARGET,
            "FAILURE": "",
        }

    def run_harness(self, **env):
        result = subprocess.run(
            ["bash", str(SCRIPT), IMAGE, TARGET],
            env={**self.env, **env}, text=True, capture_output=True, timeout=60,
        )
        calls = self.calls.read_text() if self.calls.exists() else ""
        return result, calls

    def test_success(self):
        result, calls = self.run_harness()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        install = next(line for line in calls.splitlines() if line.startswith("podman"))
        for flag in ("--via-loopback", "--generic-image", f"--target-imgref {TARGET}",
                     "--root-ssh-authorized-keys", "--skip-fetch-check", IMAGE):
            self.assertIn(flag, install)
        self.assertIn("is-system-running --wait", calls)
        self.assertIn("vmtest@127.0.0.1", calls)
        self.assertIn("poweroff", calls)
        self.assertIn("VM boot checks passed", result.stdout)
        self.assertIn("Installation complete!", (self.logs / "install.log").read_text())

    def test_failures_collect_diagnostics(self):
        for failure, booted in (("systemd", TARGET), ("image", "ghcr.io/other/monk:45"),
                                ("brew", TARGET), ("flatpak", TARGET)):
            with self.subTest(failure=failure):
                self.calls.unlink(missing_ok=True)
                result, calls = self.run_harness(FAILURE=failure, BOOTED=booted)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("systemctl --failed", calls)
                self.assertIn("journalctl -b", calls)
                self.assertIn("a journal line", (self.logs / "journal.log").read_text())
                self.assertIn("0 loaded units", (self.logs / "failed.log").read_text())

    def test_failures_before_ssh(self):
        for failure in ("install", "qemu", "ssh"):
            with self.subTest(failure=failure):
                self.calls.unlink(missing_ok=True)
                result, calls = self.run_harness(FAILURE=failure, BOOT_TIMEOUT="2")
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("journalctl", calls)
                if failure != "install":
                    self.assertIn("qemu", calls)

    def test_phases(self):
        disk, key = self.root / "keep" / "disk.raw", self.root / "keep" / "key"
        phase = {"VM_DISK": str(disk), "VM_KEY": str(key)}
        result, calls = self.run_harness(VM_PHASE="install", **phase)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(disk.exists() and key.exists())
        self.assertNotIn("qemu", calls)

        self.calls.unlink()
        result, calls = self.run_harness(VM_PHASE="boot", **phase)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("podman", calls)
        self.assertIn(f"file={disk}", calls)

        result, _ = self.run_harness(VM_PHASE="boot")
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
