"""The staged-update notice (system_files/shared/usr/libexec/pinniped-os/update-notify).

Canned `bootc status --format=json` output stands in for bootc, and a fake
runner for notify-send, gdbus and systemctl.
"""

import configparser
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "system_files/shared/usr/libexec/pinniped-os/update-notify"
SYSTEMD = ROOT / "system_files/shared/usr/lib/systemd"

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("update_notify", str(SCRIPT))
spec = importlib.util.spec_from_loader("update_notify", loader)
notify = importlib.util.module_from_spec(spec)
loader.exec_module(notify)

REF = "ghcr.io/pinniped-os/harbor:45"
OLD, NEW, NEWER = ("sha256:" + c * 64 for c in "abc")


def entry(digest, ref=REF, version="45.20261206"):
    if digest is None:
        return None
    return {
        "image": {
            "image": {"image": ref, "transport": "registry"},
            "version": version,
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


def status(booted=OLD, staged=None, ref=REF, staged_ref=None, version="45.20261206"):
    return {
        "apiVersion": "org.containers.bootc/v1",
        "kind": "BootcHost",
        "spec": {"image": {"image": staged_ref or ref, "transport": "registry"}},
        "status": {
            "staged": entry(staged, staged_ref or ref, version),
            "booted": entry(booted, ref),
            "rollback": None,
            "rollbackQueued": False,
            "type": "bootcHost",
        },
    }


class Done:
    def __init__(self, returncode=0, stdout="", stderr=""):
        self.returncode, self.stdout, self.stderr = returncode, stdout, stderr


class FakeRun:
    """Answers commands by their first two words; records every call."""

    def __init__(self, answers=None):
        self.answers = answers or {}
        self.calls = []

    def __call__(self, command, **kwargs):
        self.calls.append(command)
        answer = self.answers.get(command[0])
        if isinstance(answer, dict):
            answer = answer.get(command[4] if command[0] == "gdbus" else command[1])
        if isinstance(answer, BaseException):
            raise answer
        return answer or Done()

    def names(self):
        return [c[4] if c[0] == "gdbus" else c[0] for c in self.calls]


class Dirs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        for name, value in (("RUN_DIR", self.tmp / "run/pinniped-os"),
                            ("MOTD_DIR", self.tmp / "run/motd.d")):
            patcher = mock.patch.object(notify, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        env = mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(self.tmp / "state")})
        env.start()
        self.addCleanup(env.stop)
        self.state = notify.RUN_DIR / notify.STATE
        self.motd = notify.MOTD_DIR / notify.MOTD
        self.record = self.tmp / "state/pinniped-os/notified-update"


class Staged(unittest.TestCase):
    def test_staged(self):
        self.assertEqual(notify.staged_update(status(OLD, NEW)),
                         {"image": REF, "version": "45.20261206", "digest": NEW})

    def test_nothing_staged(self):
        self.assertIsNone(notify.staged_update(status(OLD)))
        self.assertIsNone(notify.staged_update({}))
        self.assertIsNone(notify.staged_update({"status": None}))

    def test_staged_without_container_image(self):
        st = status(OLD, NEW)
        st["status"]["staged"]["image"] = None
        self.assertIsNone(notify.staged_update(st))

    def test_switch_to_another_image(self):
        other = "ghcr.io/pinniped-os/hooded:45"
        update = notify.staged_update(status(OLD, NEW, staged_ref=other))
        self.assertEqual(notify.message(update),
                         "Update ready. Restart to finish updating to "
                         "Pinniped OS Hooded 45.20261206.")


class Text(unittest.TestCase):
    def test_message(self):
        update = {"image": REF, "version": "45.20261206", "digest": NEW}
        self.assertEqual(notify.message(update),
                         "Update ready. Restart to finish updating to "
                         "Pinniped OS Harbor 45.20261206.")

    def test_names(self):
        for ref, name in (
                ("ghcr.io/pinniped-os/monk:45-droidc", "Pinniped OS Monk"),
                ("ghcr.io/Pinniped-OS/ringed:45", "Pinniped OS Ringed"),
                ("10.0.2.2:5000/monk:45", "monk"),
                ("quay.io/fedora/fedora-bootc:45", "fedora-bootc"),
                ("ghcr.io/pinniped-os/harbor@" + NEW, "Pinniped OS Harbor"),
                ("", "a new image")):
            with self.subTest(ref=ref):
                self.assertEqual(notify.display_name(ref), name)

    def test_version_fallbacks(self):
        self.assertEqual(notify.display_version({"image": REF, "version": None, "digest": NEW}),
                         "45")
        self.assertEqual(notify.display_version(
            {"image": "localhost:5000/monk", "version": "", "digest": NEW}), NEW[:19])
        self.assertEqual(notify.display_version(
            {"image": "ghcr.io/pinniped-os/monk@" + NEW, "version": None, "digest": NEW}),
            NEW[:19])

    def test_motd(self):
        text = notify.motd_text({"image": REF, "version": "45.20261206", "digest": NEW})
        self.assertEqual(text, "Update ready. Restart to finish updating to Pinniped OS Harbor "
                               "45.20261206.\nTo restart now: sudo systemctl reboot\n")

    def test_notify_command(self):
        command = notify.notify_command({"image": REF, "version": "45.20261206", "digest": NEW})
        self.assertEqual(command[0], "notify-send")
        self.assertIn("--action=restart=Restart", command)
        self.assertIn("--wait", command)
        self.assertIn("--expire-time=0", command)
        self.assertIn("--app-name=Pinniped OS", command)
        self.assertEqual(command[-2:], ["Update ready",
                                        "Restart to finish updating to Pinniped OS Harbor "
                                        "45.20261206."])


class Record(Dirs):
    def test_staged_writes_state_and_motd(self):
        self.assertEqual(notify.cmd_record(status(OLD, NEW)), 0)
        self.assertEqual(json.loads(self.state.read_text()),
                         {"image": REF, "version": "45.20261206", "digest": NEW})
        self.assertIn("Pinniped OS Harbor 45.20261206", self.motd.read_text())
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o644)
        self.assertEqual(self.state.parent.stat().st_mode & 0o777, 0o755)
        self.assertEqual(self.motd.stat().st_mode & 0o777, 0o644)
        self.assertEqual([p.name for p in self.state.parent.iterdir()], [notify.STATE])

    def test_same_update_leaves_the_file_alone(self):
        notify.cmd_record(status(OLD, NEW))
        before = self.state.stat().st_ino
        notify.cmd_record(status(OLD, NEW))
        self.assertEqual(self.state.stat().st_ino, before)

    def test_newer_update_replaces(self):
        notify.cmd_record(status(OLD, NEW))
        notify.cmd_record(status(OLD, NEWER, version="45.20261207"))
        self.assertEqual(json.loads(self.state.read_text())["digest"], NEWER)
        self.assertIn("45.20261207", self.motd.read_text())

    def test_nothing_staged_clears(self):
        notify.cmd_record(status(OLD, NEW))
        self.assertEqual(notify.cmd_record(status(NEW)), 0)
        self.assertFalse(self.state.exists())
        self.assertFalse(self.motd.exists())
        self.assertEqual(notify.cmd_record(status(NEW)), 0)

    def test_bootc_failure_leaves_notice_and_exits_0(self):
        notify.cmd_record(status(OLD, NEW))
        for error in (subprocess.CalledProcessError(1, "bootc"), OSError("no bootc"),
                      ValueError("bad json")):
            with self.subTest(error=error), \
                    mock.patch.object(notify, "bootc_status", side_effect=error):
                self.assertEqual(notify.main(["record"]), 0)
                self.assertTrue(self.state.exists())

    def test_unexpected_error_exits_0(self):
        with mock.patch.object(notify, "bootc_status", return_value=status(OLD, NEW)), \
                mock.patch.object(notify, "write_public", side_effect=RuntimeError("boom")):
            self.assertEqual(notify.main(["record"]), 0)

    def test_usage(self):
        self.assertEqual(notify.main([]), 2)
        self.assertEqual(notify.main(["record", "extra"]), 2)


class Notify(Dirs):
    def stage(self, digest=NEW):
        notify.cmd_record(status(OLD, digest))

    def test_nothing_staged(self):
        run = FakeRun()
        self.assertEqual(notify.cmd_notify(run), 0)
        self.assertEqual(run.calls, [])

    def test_unreadable_state(self):
        self.state.parent.mkdir(parents=True)
        for text in ("{", "[]", "{}"):
            with self.subTest(text=text):
                self.state.write_text(text)
                run = FakeRun()
                self.assertEqual(notify.cmd_notify(run), 0)
                self.assertEqual(run.calls, [])

    def test_once_per_digest(self):
        self.stage()
        run = FakeRun()
        self.assertEqual(notify.cmd_notify(run), 0)
        self.assertEqual(run.names(), ["notify-send"])
        self.assertEqual(self.record.read_text().strip(), NEW)
        # The next login, or a rewrite of the same update: nothing.
        self.assertEqual(notify.cmd_notify(run), 0)
        self.assertEqual(len(run.calls), 1)
        # A newer update notifies again.
        self.stage(NEWER)
        self.assertEqual(notify.cmd_notify(run), 0)
        self.assertEqual(len(run.calls), 2)
        self.assertEqual(self.record.read_text().strip(), NEWER)

    def test_not_shown_is_retried(self):
        self.stage()
        self.record.parent.mkdir(parents=True)
        self.record.write_text(OLD + "\n")
        run = FakeRun({"notify-send": Done(1, stderr="No notification server")})
        self.assertEqual(notify.cmd_notify(run), 1)
        self.assertEqual(self.record.read_text().strip(), OLD)
        run = FakeRun({"notify-send": FileNotFoundError("notify-send")})
        self.assertEqual(notify.cmd_notify(run), 1)
        self.assertEqual(self.record.read_text().strip(), OLD)

    def test_not_shown_without_earlier_record(self):
        self.stage()
        run = FakeRun({"notify-send": Done(1)})
        self.assertEqual(notify.cmd_notify(run), 1)
        self.assertFalse(self.record.exists())

    def test_killed_at_logout_counts_as_shown(self):
        self.stage()
        run = FakeRun({"notify-send": Done(-15)})
        self.assertEqual(notify.cmd_notify(run), 0)
        self.assertEqual(self.record.read_text().strip(), NEW)

    def test_dismissed(self):
        self.stage()
        run = FakeRun({"notify-send": Done(0, stdout="")})
        self.assertEqual(notify.cmd_notify(run), 0)
        self.assertEqual(run.names(), ["notify-send"])

    def test_restart_through_gnome_session(self):
        self.stage()
        run = FakeRun({"notify-send": Done(0, stdout="restart\n")})
        self.assertEqual(notify.cmd_notify(run), 0)
        self.assertEqual(run.names(), ["notify-send", "org.gnome.SessionManager"])

    def test_restart_through_plasma(self):
        self.stage()
        absent = Done(1, stderr="Error: GDBus.Error:org.freedesktop.DBus.Error.ServiceUnknown: "
                                "The name is not activatable")
        run = FakeRun({"notify-send": Done(0, stdout="restart\n"),
                       "gdbus": {"org.gnome.SessionManager": absent}})
        self.assertEqual(notify.cmd_notify(run), 0)
        self.assertEqual(run.names(),
                         ["notify-send", "org.gnome.SessionManager", "org.kde.LogoutPrompt"])

    def test_restart_without_a_session_manager(self):
        absent = Done(1, stderr="GDBus.Error:org.freedesktop.DBus.Error.NameHasNoOwner")
        run = FakeRun({"gdbus": {"org.gnome.SessionManager": absent,
                                 "org.kde.LogoutPrompt": absent}})
        self.assertEqual(notify.reboot(run), 0)
        self.assertEqual(run.names()[-1], "systemctl")
        self.assertEqual(run.calls[-1], ["systemctl", "reboot"])

    def test_refused_restart_does_not_force_a_reboot(self):
        refused = Done(1, stderr="GDBus.Error:org.gnome.SessionManager.NotInRunning")
        run = FakeRun({"gdbus": {"org.gnome.SessionManager": refused}})
        self.assertEqual(notify.reboot(run), 1)
        self.assertNotIn("systemctl", run.names())

    def test_unanswered_restart_dialog_does_not_force_a_reboot(self):
        calls = []

        def run(command, **kwargs):
            calls.append(command[0])
            raise subprocess.TimeoutExpired(command, 60)

        self.assertEqual(notify.reboot(run), 1)
        self.assertEqual(calls, ["gdbus"])


class Units(unittest.TestCase):
    def unit(self, path):
        parser = configparser.ConfigParser(interpolation=None, strict=False)
        parser.optionxform = str
        parser.read(SYSTEMD / path)
        return parser

    def test_root_trigger(self):
        path = self.unit("system/pinniped-update-staged.path")
        self.assertEqual(path["Path"]["PathChanged"], "/run/ostree/staged-deployment")
        self.assertEqual(path["Path"]["Unit"], "pinniped-update-staged.service")
        service = self.unit("system/pinniped-update-staged.service")
        self.assertEqual(service["Service"]["ExecStart"],
                         "/usr/libexec/pinniped-os/update-notify record")
        drop_in = self.unit("system/bootc-fetch-apply-updates.service.d/"
                            "30-pinniped-staged-notice.conf")
        self.assertTrue(drop_in["Service"]["ExecStartPost"].startswith("-"))

    def test_user_units(self):
        path = self.unit("user/pinniped-update-notify.path")
        self.assertEqual(path["Path"]["PathChanged"],
                         str(Path("/run/pinniped-os") / notify.STATE))
        service = self.unit("user/pinniped-update-notify.service")
        self.assertEqual(service["Service"]["ExecStart"],
                         "/usr/libexec/pinniped-os/update-notify notify")
        self.assertEqual(service["Service"]["Type"], "simple")
        for unit in (path, service):
            self.assertEqual(unit["Install"]["WantedBy"], "graphical-session.target")
            self.assertEqual(unit["Unit"]["PartOf"], "graphical-session.target")
        self.assertEqual(service["Unit"]["Requisite"], "graphical-session.target")


if __name__ == "__main__":
    unittest.main()
