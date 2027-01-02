"""The retro seals' login window against a stand-in for greetd: what it says to
greetd, and which sessions it offers. The window itself (GTK) is faked; the VM
boot test logs in through the real one."""

import importlib.machinery
import importlib.util
import json
import socket
import struct
import sys
import tempfile
import threading
import types
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).parents[1] / "system_files/retro-greeter/usr/libexec/pinniped-os/retro-greeter"
SESSION = {"cmd": ["startxfce4", "--wayland"], "env": ["XDG_SESSION_TYPE=wayland"]}


def load():
    gi, repository = types.ModuleType("gi"), types.ModuleType("gi.repository")
    gi.require_version = lambda *_: None
    repository.GLib, repository.Gtk = mock.MagicMock(), mock.MagicMock()
    repository.Gtk.Window = object
    with mock.patch.dict(sys.modules, {"gi": gi, "gi.repository": repository}):
        loader = importlib.machinery.SourceFileLoader("retro_greeter", str(SCRIPT))
        module = importlib.util.module_from_spec(importlib.util.spec_from_loader("retro_greeter", loader))
        sys.dont_write_bytecode = True
        loader.exec_module(module)
    return module


greeter = load()


class Greetd(threading.Thread):
    """One connection. replies answer the requests in order."""

    def __init__(self, path, replies):
        super().__init__(daemon=True)
        self.replies, self.requests = list(replies), []
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(path)
        self.server.listen()

    def run(self):
        conn, _ = self.server.accept()
        with conn:
            while head := conn.recv(4):
                self.requests.append(json.loads(conn.recv(struct.unpack("=I", head)[0])))
                if not self.replies:
                    return
                body = json.dumps(self.replies.pop(0)).encode()
                # In two parts, as a socket may deliver it.
                conn.sendall(struct.pack("=I", len(body)) + body[:3])
                conn.sendall(body[3:])


OK = {"type": "success"}
WRONG = {"type": "error", "error_type": "auth_error", "description": "AUTH_ERR"}


def message(kind, text):
    return {"type": "auth_message", "auth_message_type": kind, "auth_message": text}


class LogIn(unittest.TestCase):
    def log_in(self, replies, answers=()):
        with tempfile.TemporaryDirectory() as tmp:
            path = f"{tmp}/greetd.sock"
            self.greetd = Greetd(path, replies)
            self.greetd.start()
            answers, self.asked, self.told = list(answers), [], []

            def ask(text, visible):
                self.asked.append((text, visible))
                return answers.pop(0)

            return greeter.log_in(path, "ann", "hunter2", SESSION, ask, self.told.append)

    def sent(self):
        self.greetd.join(5)
        return [request["type"] for request in self.greetd.requests]

    def test_password(self):
        self.assertTrue(self.log_in([message("secret", "Password: "), OK, OK]))
        self.assertEqual(self.sent(), ["create_session", "post_auth_message_response", "start_session"])
        create, answer, start = self.greetd.requests
        self.assertEqual(create["username"], "ann")
        self.assertEqual(answer["response"], "hunter2")
        self.assertEqual((start["cmd"], start["env"]), (SESSION["cmd"], SESSION["env"]))
        self.assertEqual(self.asked, [])

    def test_wrong_password(self):
        with self.assertRaises(greeter.GreetdError) as caught:
            self.log_in([message("secret", "Password: "), WRONG, OK])
        self.assertTrue(caught.exception.auth)
        # greetd keeps the failed session until it is told to drop it.
        self.assertEqual(self.sent()[-1], "cancel_session")

    def test_expired_password(self):
        """PAM asks more: each further question goes to the person."""
        self.assertTrue(self.log_in(
            [message("secret", "Password: "), message("info", "Your password has expired."),
             message("secret", "New password: "), message("visible", "Code: "), OK, OK],
            ["correct horse", "1234"]))
        self.assertEqual(self.told, ["Your password has expired."])
        self.assertEqual(self.asked, [("New password: ", False), ("Code: ", True)])
        self.assertEqual([r.get("response") for r in self.greetd.requests[1:5]],
                         ["hunter2", None, "correct horse", "1234"])

    def test_giving_up(self):
        self.assertFalse(self.log_in([message("secret", "Password: "), message("visible", "Code: "), OK], [None]))
        self.assertEqual(self.sent()[-1], "cancel_session")

    def test_no_password_needed(self):
        self.assertTrue(self.log_in([OK, OK]))
        self.assertEqual(self.sent(), ["create_session", "start_session"])

    def test_greetd_goes_away(self):
        with self.assertRaises(greeter.GreetdError) as caught:
            self.log_in([])
        self.assertFalse(caught.exception.auth)


class Sessions(unittest.TestCase):
    def test_sessions(self):
        with tempfile.TemporaryDirectory() as tmp:
            head = "[Desktop Entry]\nType=Application\n"
            for name, text in {
                "xfce-wayland": head + "Name=Xfce\nExec=startxfce4 --wayland\nDesktopNames=XFCE\n",
                "two": head + 'Name=Two\nExec=env A="b c" two\nDesktopNames=Two;GNOME;\n',
                "hidden": head + "Name=Hidden\nExec=hidden\nHidden=true\n",
                "other": "[Other]\nName=x\n",
            }.items():
                Path(tmp, f"{name}.desktop").write_text(text)
            found = {session["id"]: session for session in greeter.sessions(Path(tmp))}
        self.assertEqual(set(found), {"xfce-wayland", "two"})
        self.assertEqual(found["xfce-wayland"]["cmd"], ["systemd-cat", "--identifier=xfce-wayland", "startxfce4", "--wayland"])
        self.assertIn("XDG_CURRENT_DESKTOP=XFCE", found["xfce-wayland"]["env"])
        self.assertEqual(found["two"]["cmd"][2:], ["env", "A=b c", "two"])
        self.assertIn("XDG_CURRENT_DESKTOP=Two:GNOME", found["two"]["env"])


if __name__ == "__main__":
    unittest.main()
