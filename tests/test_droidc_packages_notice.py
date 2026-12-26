"""The droidc overlay's dnf notice (pinniped-droidc.sh, factory#343).

The profile script only defines its wrappers when /usr/bin/droidc is an
executable, so the test sources a copy of the script with that path pointed
at a stub, with a fake dnf on PATH. That checks the shell function around the
real command: a notice once per shell for package-changing verbs, then dnf
itself still runs.
"""

import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROFILE = ROOT / "system_files/platforms/droidc/etc/profile.d/pinniped-droidc.sh"
HINT = "read-only under droidc"


class DnfNotice(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.home = self.dir / "home"
        self.home.mkdir()
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        self.droidc = self.bin / "droidc"
        self.droidc.write_text("#!/bin/sh\nexit 0\n")
        self.droidc.chmod(0o755)
        dnf = self.bin / "dnf"
        dnf.write_text('#!/bin/sh\nprintf "dnf-ran:%s\\n" "$*"\n')
        dnf.chmod(0o755)
        source = PROFILE.read_text()
        self.assertIn("/usr/bin/droidc", source)
        self.profile = self.dir / "pinniped-droidc.sh"
        self.profile.write_text(source.replace("/usr/bin/droidc", str(self.droidc)))

    def run_shell(self, command, env=None):
        base = {
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "HOME": str(self.home),
            "LANG": "C.UTF-8",
        }
        if env:
            base.update(env)
        args = [
            "bash",
            "--noprofile",
            "--norc",
            "-c",
            f'. "{self.profile}"\n{command}',
        ]
        return subprocess.run(args, env=base, text=True, capture_output=True)

    def test_install_prints_the_notice_once_and_still_runs_dnf(self):
        r = self.run_shell("dnf install -y hello; dnf install -y hello")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.count("dnf-ran:install -y hello"), 2, r.stdout)
        self.assertEqual(r.stderr.count(HINT), 1, r.stderr)
        self.assertIn("brew install", r.stderr)
        self.assertIn("Flatpak", r.stderr)

    def test_package_changing_verbs_print_the_notice(self):
        for args in (
            "install hello",
            "-y install hello",
            "upgrade",
            "remove hello",
            "swap a b",
            "reinstall a",
        ):
            with self.subTest(args=args):
                r = self.run_shell(f"dnf {args}")
                self.assertIn(HINT, r.stderr)
                self.assertIn("dnf-ran:", r.stdout)
        r = self.run_shell("dnf5 install hello")
        self.assertIn(HINT, r.stderr)
        self.assertIn("dnf-ran:install hello", r.stdout)

    def test_read_only_commands_do_not_print_the_notice(self):
        for args in ("repolist", "history", "list installed"):
            with self.subTest(args=args):
                r = self.run_shell(f"dnf {args}")
                self.assertNotIn(HINT, r.stderr)
                self.assertIn(f"dnf-ran:{args}", r.stdout)

    def test_notice_is_suppressed_when_already_shown(self):
        r = self.run_shell(
            "dnf install hello",
            env={"PINNIPED_DROIDC_PACKAGES_NOTICE": "1"},
        )
        self.assertNotIn(HINT, r.stderr)
        self.assertIn("dnf-ran:install hello", r.stdout)

    def test_no_wrapper_without_droidc(self):
        self.droidc.unlink()
        r = self.run_shell("dnf install hello")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn(HINT, r.stderr)
        self.assertIn("dnf-ran:install hello", r.stdout)


if __name__ == "__main__":
    unittest.main()
