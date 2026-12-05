"""Exercise the VM harness's success and failure paths without a VM."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("boot.sh")
TARGET = "ghcr.io/pinniped-os/monk:45"


class BootHarness(unittest.TestCase):
    def run_harness(self, failure=""):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            bindir = root / "bin"
            bindir.mkdir()
            commands = {
                "sudo": """#!/bin/bash
if [ "$1" = podman ] || [ "$1" = chown ]; then exit 0; fi
exec "$@"
""",
                "qemu-system-x86_64": "#!/bin/bash\nexec sleep 300\n",
                "ssh": """#!/bin/bash
echo "$*" >> "$CALLS"
case "$*" in
  *is-system-running*) [ "$FAILURE" != systemd ] ;;
  *bootc\\ status*) printf '{"status":{"booted":{"image":{"image":{"image":"%s"}}}}}' "${BOOTED_IMAGE}" ;;
  *flatpak\\ remotes*) [ "$FAILURE" != flatpak ] ;;
  *) exit 0 ;;
esac
""",
            }
            for name, content in commands.items():
                command = bindir / name
                command.write_text(content)
                command.chmod(0o755)
            (root / "vars.fd").touch()
            env = {
                **os.environ,
                "PATH": f"{bindir}:{os.environ['PATH']}",
                "VM_WORK": str(root / "logs"),
                "OVMF_VARS": str(root / "vars.fd"),
                "VM_DISK_SIZE": "1M",
                "VM_SSH_PORT": "22222",
                "BOOT_TIMEOUT": "5",
                "CALLS": str(root / "calls"),
                "FAILURE": failure,
                "BOOTED_IMAGE": "wrong" if failure == "image" else TARGET,
            }
            result = subprocess.run(
                ["bash", str(SCRIPT), "localhost/monk:45", TARGET],
                env=env, text=True, capture_output=True, timeout=30,
            )
            return result, (root / "calls").read_text()

    def test_success(self):
        result, calls = self.run_harness()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("is-system-running --wait", calls)
        self.assertIn("vmtest@127.0.0.1", calls)
        self.assertIn("flatpak remotes", calls)

    def test_failures_collect_diagnostics(self):
        for failure in ("systemd", "image", "flatpak"):
            with self.subTest(failure=failure):
                result, calls = self.run_harness(failure)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("systemctl --failed", calls)
                self.assertIn("journalctl -b", calls)


if __name__ == "__main__":
    unittest.main()
