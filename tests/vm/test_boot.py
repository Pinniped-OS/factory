"""The VM harness's control flow, with podman, QEMU and SSH faked.

tests/vm/boot.sh itself needs root, KVM and minutes per run; the vm-boot job
in build.yml runs it for real. This checks what the fakes can: each check
fails the run, failures leave the diagnostics behind, and the phases split.
"""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("boot.sh")
IMAGE = "localhost/monk:45"
TARGET = "ghcr.io/pinniped-os/monk:45"
SWITCH = "10.0.2.2:5000/monk:45"
FIRST, NEW = "sha256:" + "1" * 64, "sha256:" + "2" * 64

FAKES = {
    # Runs podman (the install) through the fake below, anything else as is.
    "sudo": '#!/bin/bash\nexec "$@"\n',
    "podman": r"""#!/bin/bash
echo "podman $*" >> "$CALLS"
[ "$FAILURE" != install ] || { echo "install failed"; exit 1; }
echo "Installation complete!"
""",
    # Stays up until "poweroff" arrives over the fake SSH (unless FAILURE is
    # hang). Each start is a new boot, so a stale "poweroff" is cleared.
    "qemu-system-x86_64": r"""#!/bin/bash
echo "qemu $*" >> "$CALLS"
[ "$FAILURE" != qemu ] || exit 1
rm -f "$POWEROFF"
trap 'exit 0' TERM
while [ ! -e "$POWEROFF" ]; do sleep 0.1; done
""",
    # bootc keeps its deployments in $STATE: booted, staged and rollback
    # each hold "<image> <digest>". A power-off applies a staged switch or a
    # queued rollback, as ostree does on the next boot.
    "ssh": r"""#!/bin/bash
echo "ssh $*" >> "$CALLS"
mkdir -p "$STATE"
[ -e "$STATE/booted" ] || echo "$BOOTED $FIRST_DIGEST" > "$STATE/booted"
slot() {
  [ -s "$STATE/$1" ] || return 0
  read -r image digest < "$STATE/$1"
  printf ',"%s":{"image":{"image":{"image":"%s","transport":"registry"},"imageDigest":"%s"}}' "$1" "$image" "$digest"
}
case "$*" in
  *"root@127.0.0.1 true") [ "$FAILURE" != ssh ] && [ "$FAILURE" != qemu ] ;;
  *is-system-running*)
    if [ "$FAILURE" = systemd ]; then echo degraded; exit 1; fi
    echo running ;;
  *"bootc status"*)
    printf '{"status":{"type":"bootcHost"%s%s%s}}\n' "$(slot booted)" "$(slot staged)" "$(slot rollback)" ;;
  *"bootc switch"*)
    [ "$FAILURE" != switch ] || exit 1
    args="$*"; ref="${args##*bootc switch }"; ref="${ref//\'/}"
    echo "$ref $NEW_DIGEST" > "$STATE/staged" ;;
  *"bootc rollback"*) [ "$FAILURE" = rollback ] || touch "$STATE/queued" ;;
  *registries.conf.d*) cat > "$STATE/registries.conf" ;;
  # The rollback guard (#235), there when GUARD is set. After a rollback
  # (TARGET booted with a rollback entry) it reports the pause.
  *"test -x /usr/libexec/pinniped-os/update-guard") [ -n "$GUARD" ] ;;
  *updates-paused.json*)
    read -r image _ < "$STATE/booted"; read -r _ from < "$STATE/rollback"
    [ "$image" = "$BOOTED" ] && [ "$FAILURE" != no-pause ] || exit 1
    printf '{"image":"%s","from_digest":"%s"}\n' "$image" "$from" ;;
  *motd.d*) [ "$FAILURE" != no-motd ] ;;
  *"systemctl show -P ExecCondition"*)
    [ "$FAILURE" = no-condition ] && exit 0
    echo "{ path=/usr/libexec/pinniped-os/update-guard ; argv[]=/usr/libexec/pinniped-os/update-guard check ; }" ;;
  *"update-guard check --registry-digest"*)
    [ "$FAILURE" = guard-runs ] && exit 0
    echo "Automatic updates are paused after a rollback"; exit 1 ;;
  # The switched image (the new build) always has the guard.
  *"update-guard check")
    [ -e "$STATE/queued" ] && [ "$FAILURE" != queue-runs ] || exit 0
    echo "Automatic updates are paused: a rollback is queued for the next boot."; exit 1 ;;
  *last-boot.json*)
    [ "$FAILURE" != no-record ] || exit 1
    read -r _ booted < "$STATE/booted"; read -r _ rollback < "$STATE/rollback"
    printf '{"booted":"%s","rollback":"%s"}\n' "$booted" "$rollback" ;;
  *useradd*) cat > /dev/null ;;
  *vmtest@*)
    read -r image _ < "$STATE/booted"
    case "$FAILURE:$image" in
      brew:*|"brew-old:$BOOTED") ;;
      brew-new:"$BOOTED") echo "Homebrew 4.6.0" ;;
      brew-new:*) ;;
      "brew-rolled-back:$BOOTED") [ -s "$STATE/rollback" ] || echo "Homebrew 4.6.0" ;;
      *) echo "Homebrew 4.6.0" ;;
    esac
    [ "$FAILURE" = flatpak ] || echo flathub ;;
  *"systemctl --failed"*) echo "0 loaded units listed." ;;
  # The desktop checks (VM_DESKTOP). Typing the password logs vmtest in, and
  # the app runs until alt-f4; the fake python3 below keeps both on disk.
  *chpasswd*) cat > /dev/null ;;
  *"systemctl is-active"*) [ "$FAILURE" = no-greeter ] && echo failed || echo active ;;
  *"flatpak ps"*) [ -e "$STATE/app" ] && echo org.example.App ;;
  *"flatpak run"*) [ "$FAILURE" = no-app ] || touch "$STATE/app" ;;
  *"pgrep -o -u vmtest -x \"\${p:0:15}\""*)
    [ -e "$STATE/session" ] || [ "$FAILURE" = early ] || exit 1
    [ "$FAILURE" != no-session ] || exit 1
    echo 100 >> "$STATE/asked"
    if [ "$FAILURE" = restarts ]; then wc -l < "$STATE/asked"; else echo 100; fi ;;
  *journalctl*) echo "a journal line" ;;
  *poweroff*)
    [ "$FAILURE" != hang ] || exit 0
    if [ -s "$STATE/staged" ] && [ "$FAILURE" != finalize ]; then
      mv "$STATE/booted" "$STATE/rollback"; mv "$STATE/staged" "$STATE/booted"
    elif [ -e "$STATE/queued" ] && [ "$FAILURE" != rollback-lost ]; then
      mv "$STATE/booted" "$STATE/old"; mv "$STATE/rollback" "$STATE/booted"
      mv "$STATE/old" "$STATE/rollback"; rm "$STATE/queued"
    fi
    touch "$POWEROFF" ;;
esac
""",
    # desktop.py (QMP) is faked, and everything else is the real Python.
    "python3": r"""#!/bin/bash
case "$1" in
  */desktop.py) ;;
  *) exec "$REAL_PYTHON" "$@" ;;
esac
shift 2
echo "qmp $*" >> "$CALLS"
case "$*" in
  shot*) [ "$FAILURE" = blank ] && echo "1280x800 2" || echo "1280x800 90" ;;
  "key ret") touch "$STATE/session" ;;
  "key alt-f4") [ "$FAILURE" = stuck ] || rm -f "$STATE/app" ;;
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
            "FIRST_DIGEST": FIRST,
            "NEW_DIGEST": NEW,
            "STATE": str(self.root / "state"),
            "FAILURE": "",
            "GUARD": "",
            "REAL_PYTHON": sys.executable,
        }
        for name in ("VM_DESKTOP", "VM_DESKTOP_UNIT", "VM_FLATPAK", "VM_SWITCH_TO", "VM_SWITCH_DIGEST", "VM_INSECURE_REGISTRY",
                     "GITHUB_STEP_SUMMARY", "VM_PHASE", "VM_DISK", "VM_KEY"):
            self.env.pop(name, None)

    def reset(self):
        self.calls.unlink(missing_ok=True)
        subprocess.run(["rm", "-rf", str(self.root / "state"), str(self.logs)], check=True)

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
        self.assertEqual(calls.count("qemu "), 1)
        self.assertNotIn("bootc switch", calls)
        self.assertIn(f"| installed | booted | `{TARGET}` | `{FIRST}` |",
                      (self.logs / "digests.md").read_text())

    def test_switch_and_rollback(self):
        summary = self.root / "summary.md"
        result, calls = self.run_harness(
            VM_SWITCH_TO=SWITCH, VM_SWITCH_DIGEST=NEW, VM_INSECURE_REGISTRY="10.0.2.2:5000",
            GITHUB_STEP_SUMMARY=str(summary))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # Three boots: as installed, switched, rolled back.
        self.assertEqual(calls.count("qemu "), 3)
        self.assertLess(calls.index("bootc switch"), calls.index("bootc rollback"))
        self.assertIn(f"bootc switch '{SWITCH}'", calls)
        self.assertEqual(calls.count("vmtest@127.0.0.1"), 3)
        conf = (self.root / "state" / "registries.conf").read_text()
        self.assertIn('location = "10.0.2.2:5000"', conf)
        self.assertIn("insecure = true", conf)
        self.assertTrue((self.logs / "serial-1.log").exists())
        self.assertTrue((self.logs / "serial-2.log").exists())
        rows = summary.read_text()
        self.assertEqual(rows, (self.logs / "digests.md").read_text())
        for row in (f"| installed | booted | `{TARGET}` | `{FIRST}` |",
                    f"| switch | booted | `{TARGET}` | `{FIRST}` |",
                    f"| switch | staged | `{SWITCH}` | `{NEW}` |",
                    f"| switched | booted | `{SWITCH}` | `{NEW}` |",
                    f"| switched | rollback | `{TARGET}` | `{FIRST}` |",
                    f"| rolled-back | booted | `{TARGET}` | `{FIRST}` |",
                    f"| rolled-back | rollback | `{SWITCH}` | `{NEW}` |"):
            self.assertIn(row, rows)
        self.assertIn("through 10.0.2.2:5000/monk:45 and back", result.stdout)
        # The published image has no rollback guard yet: noted, not checked.
        self.assertIn("::notice::", result.stdout)
        self.assertNotIn("update-guard check --registry-digest", calls)
        # The new build's guard recorded the switched boot and skipped the
        # update with the rollback queued.
        self.assertIn(f"Rollback guard record: {{\"booted\":\"{NEW}\",\"rollback\":\"{FIRST}\"}}",
                      result.stdout)
        self.assertLess(calls.index("bootc rollback"), calls.index("update-guard check"))
        self.assertIn("a rollback is queued", result.stdout)

    def test_rollback_pauses_updates(self):
        switch = {"VM_SWITCH_TO": SWITCH, "VM_SWITCH_DIGEST": NEW, "GUARD": "1"}
        result, calls = self.run_harness(**switch)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"update-guard check --registry-digest '{NEW}'", calls)
        self.assertLess(calls.index("bootc rollback"), calls.index("update-guard check"))
        self.assertIn(f"Automatic updates are paused after the rollback from {NEW}", result.stdout)
        for failure, message in (
                ("no-pause", "not paused after the rollback"),
                ("no-motd", "login message"),
                ("no-condition", "does not run /usr/libexec/pinniped-os/update-guard check"),
                ("guard-runs", f"did not refuse to stage {NEW}"),
                ("no-record", f"did not record {NEW} booted and {FIRST} as the rollback"),
                ("queue-runs", "did not skip the update with a rollback queued")):
            with self.subTest(failure=failure):
                self.reset()
                result, calls = self.run_harness(FAILURE=failure, **switch)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertIn("journalctl -b", calls)

    def test_rollback_to_same_digest(self):
        # A build with the published digest: the guard sees no rollback and
        # pauses nothing, so the pause isn't checked.
        switch = {"VM_SWITCH_TO": SWITCH, "VM_SWITCH_DIGEST": FIRST,
                  "NEW_DIGEST": FIRST, "GUARD": "1", "FAILURE": "no-pause"}
        result, calls = self.run_harness(**switch)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("not checking the update pause", result.stdout)
        self.assertNotIn("update-guard check --registry-digest", calls)

    def test_switch_failures(self):
        switch = {"VM_SWITCH_TO": SWITCH, "VM_INSECURE_REGISTRY": "10.0.2.2:5000"}
        for failure, env, message in (
                ("switch", {}, ""),
                ("", {"VM_SWITCH_DIGEST": "sha256:" + "3" * 64}, "not sha256:333"),
                ("finalize", {}, f"not {SWITCH} (switched)"),
                ("rollback", {}, "did not skip the update with a rollback queued"),
                ("rollback-lost", {}, f"not {TARGET} (rolled-back)"),
                ("hang", {"BOOT_TIMEOUT": "2"}, "did not power off")):
            with self.subTest(failure=failure or env):
                self.reset()
                result, calls = self.run_harness(FAILURE=failure, **switch, **env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertIn("journalctl -b", calls)
                self.assertNotIn("VM boot checks passed", result.stdout)

    def test_published_image_checks_only_warn(self):
        switch = {"VM_SWITCH_TO": SWITCH, "VM_SWITCH_DIGEST": NEW}
        # The published image fails a check: a warning, as long as the new
        # build passes and the rollback does no worse.
        result, _ = self.run_harness(FAILURE="brew-old", **switch)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("::warning::brew --version failed", result.stdout)
        # The new build fails it: the run fails.
        self.reset()
        result, _ = self.run_harness(FAILURE="brew-new", **switch)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("brew --version failed", result.stderr)
        # The published image passes at first but not after the rollback.
        self.reset()
        result, _ = self.run_harness(FAILURE="brew-rolled-back", **switch)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("brew --version failed", result.stderr)
        # Without a switch the image is the new build: no softening.
        self.reset()
        result, _ = self.run_harness(FAILURE="brew-old")
        self.assertNotEqual(result.returncode, 0)

    def test_final_power_off_only_warns(self):
        result, _ = self.run_harness(FAILURE="hang", BOOT_TIMEOUT="2")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("::warning::The VM did not power off", result.stdout)

    def test_failures_collect_diagnostics(self):
        for failure, booted in (("systemd", TARGET), ("image", "ghcr.io/other/monk:45"),
                                ("brew", TARGET), ("flatpak", TARGET)):
            with self.subTest(failure=failure):
                self.reset()
                result, calls = self.run_harness(FAILURE=failure, BOOTED=booted)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("systemctl --failed", calls)
                self.assertIn("journalctl -b", calls)
                self.assertIn("a journal line", (self.logs / "journal.log").read_text())
                self.assertIn("0 loaded units", (self.logs / "failed.log").read_text())

    DESKTOP = {"VM_DESKTOP": "labwc xfce4-panel", "VM_DESKTOP_UNIT": "greetd.service",
               "VM_FLATPAK": "org.example.App", "DESKTOP_TIMEOUT": "2", "DESKTOP_SETTLE": "0"}

    def test_desktop(self):
        result, calls = self.run_harness(**self.DESKTOP)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("virtio-gpu-pci", calls)
        steps = ("systemctl restart 'greetd.service'", "qmp type pinniped", "qmp key ret",
                 "flatpak install", "flatpak run", "qmp key alt-f4", "poweroff")
        places = [calls.index(step) for step in steps]
        self.assertEqual(places, sorted(places))
        self.assertIn("labwc xfce4-panel stayed up", result.stdout)
        self.assertIn("org.example.App opened and closed", result.stdout)

    def test_no_desktop(self):
        _, calls = self.run_harness()
        self.assertNotIn("virtio-gpu", calls)
        self.assertNotIn("qmp", calls)

    def test_desktop_failures(self):
        for failure, message in (
                ("blank", "a login screen did not happen"),
                ("no-greeter", "greetd.service is not active"),
                ("early", "before anyone logged in"),
                ("no-session", "the session (labwc xfce4-panel) did not happen"),
                ("restarts", "restarted within"),
                ("no-app", "org.example.App starting did not happen"),
                ("stuck", "org.example.App closing did not happen")):
            with self.subTest(failure=failure):
                self.reset()
                result, calls = self.run_harness(FAILURE=failure, **self.DESKTOP)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertIn("journalctl -b", calls)

    def test_failures_before_ssh(self):
        for failure in ("install", "qemu", "ssh"):
            with self.subTest(failure=failure):
                self.reset()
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
