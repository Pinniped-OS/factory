#!/usr/bin/env python3
"""Use Nanophoca's desktop in a booted VM, as a person would (factory#442).

  nanophoca.py QMP_SOCKET LOGS SSH_COMMAND...

tests/vm/boot.sh runs it with VM_DESKTOP_TEST, once the image has booted and
has its first user, vmtest. The pointer and keys go in through QEMU's tablet
and keyboard, so they take the same way as real ones. SSH is only for setting
things up and for looking at what came of them:

  1. log in at the greeter with a password;
  2. open NugDesk's menus, the Hard Disk's window and Settings;
  3. open the network's settings from there, which are nmtui in NugTerm, then
     a second NugTerm with Option-N, and type a command that writes a file;
  4. open a Flatpak app the way the Apps menu does, and close it with its
     window's shortcut;
  5. log out from the menu, which must bring the greeter back.

A screenshot of each step is left in LOGS as a PNG. Once logged in, a step
that fails doesn't stop the rest, so that one run shows all that's wrong.
"""
import json
import secrets
import socket
import struct
import subprocess
import sys
import time
import zlib
from pathlib import Path

USER = "vmtest"
FLATPAK = "org.gnome.Calculator"
NAMED = {" ": "spc", "\n": "ret", "-": "minus", ".": "dot", "/": "slash", "=": "equal", ";": "semicolon"}
SHIFTED = {">": "dot", "_": "minus", ":": "semicolon", "&": "7", "~": "grave_accent"}


class VM:
    def __init__(self, path, logs, ssh):
        self.logs, self.ssh, self.shots = Path(logs), ssh, 0
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(60)
        self.sock.connect(path)
        self.file = self.sock.makefile("rw")
        json.loads(self.file.readline())
        self.qmp("qmp_capabilities")
        self.width, self.height = 0, 0
        self.failures = []

    def qmp(self, command, **arguments):
        self.file.write(json.dumps({"execute": command, "arguments": arguments}) + "\n")
        self.file.flush()
        while True:
            answer = json.loads(self.file.readline())
            if "error" in answer:
                sys.exit(f"QEMU refused {command}: {answer['error']}")
            if "return" in answer:
                return answer["return"]

    def guest(self, command, check=True, text=None):
        done = subprocess.run([*self.ssh, command], input=text, text=True, capture_output=True, timeout=900)
        if check and done.returncode:
            sys.exit(f"{command!r} failed in the VM ({done.returncode}):\n{done.stdout}{done.stderr}")
        return done.stdout.strip()

    def wait(self, what, command, seconds=60, fatal=False):
        """Until command succeeds in the VM; False, and noted, if it never does."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if self.guest(f"{{ {command}; }} > /dev/null 2>&1 && echo yes", check=False) == "yes":
                return True
            time.sleep(1)
        problem = f"{what}: not after {seconds} seconds"
        print(f"FAILED {problem}", flush=True)
        print(self.guest(f"ps -u {USER} -o pid,args --forest | cut -c1-160; "
                         f"journalctl -b --no-pager -o cat _UID=$(id -u {USER}) | grep -v audit | tail -25", check=False), flush=True)
        self.shot("failed")
        if fatal:
            sys.exit(problem)
        self.failures.append(problem)
        return False

    # ---- a hand ----

    def events(self, *events):
        self.qmp("input-send-event", events=list(events))

    def move(self, x, y):
        self.events(*({"type": "abs", "data": {"axis": axis, "value": int(at * 32767 / size)}}
                      for axis, at, size in (("x", x, self.width), ("y", y, self.height))))
        time.sleep(0.15)

    def click(self, x, y, times=1):
        self.move(x, y)
        for _ in range(times):
            for down in (True, False):
                self.events({"type": "btn", "data": {"button": "left", "down": down}})
                time.sleep(0.05)
        time.sleep(1)

    def keys(self, *names):
        """Keys pressed together."""
        for down, order in ((True, names), (False, names[::-1])):
            for name in order:
                self.events({"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": name}}})
        time.sleep(0.06)

    def type(self, text):
        for c in text:
            if c in SHIFTED:
                self.keys("shift", SHIFTED[c])
            elif c.isupper():
                self.keys("shift", c.lower())
            else:
                self.keys(NAMED.get(c, c))

    # ---- an eye ----

    def shot(self, name):
        """A picture of the screen, kept as a PNG; how many colors are on it."""
        ppm = self.logs / "screen.ppm"
        self.qmp("screendump", filename=str(ppm))
        data = ppm.read_bytes()
        ppm.unlink()
        magic, size, _, pixels = data.split(b"\n", 3)
        assert magic == b"P6"
        self.width, self.height = map(int, size.split())
        row = self.width * 3
        raw = b"".join(b"\0" + pixels[y * row:(y + 1) * row] for y in range(self.height))

        def chunk(kind, body):
            return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

        self.shots += 1
        (self.logs / f"{self.shots}-{name}.png").write_bytes(
            b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", self.width, self.height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
        colors = len({pixels[i:i + 3] for i in range(0, len(pixels), 3)})
        print(f"{name}: {self.width}x{self.height}, {colors} colors", flush=True)
        return colors


def main():
    vm = VM(sys.argv[1], sys.argv[2], sys.argv[3:])
    running = f"pgrep -u {USER} -x nugdesk"
    password = secrets.token_hex(6)
    vm.guest("chpasswd", text=f"{USER}:{password}\n")

    vm.wait("the greeter", "pgrep -x gtkgreet", 120, fatal=True)
    time.sleep(6)
    if vm.shot("greeter") < 8:
        sys.exit("The greeter's screen is blank")
    vm.type(f"{USER}\n")
    time.sleep(3)
    vm.type(f"{password}\n")
    vm.wait("NugDesk, after logging in", running, fatal=True)
    time.sleep(6)
    if vm.shot("desktop") < 8:
        sys.exit("NugDesk's screen is blank")

    # (its menu bar's triangle, then Apps; the Hard Disk at the top right)
    vm.click(21, 9)
    vm.shot("menu")
    vm.click(vm.width // 2, vm.height - 60)
    vm.click(vm.width - 44, 44, times=2)
    vm.shot("hard-disk")

    # Settings opens in the middle, with Network... near its bottom.
    middle = (vm.width // 2, (vm.height + 20) // 2)
    vm.click(21, 9)
    vm.click(40, 49)
    vm.shot("settings")
    vm.click(middle[0] - 38, middle[1] + 110)
    vm.wait("nmtui, from Settings", f"pgrep -u {USER} -x nmtui", 20)
    time.sleep(1)
    vm.shot("network")
    # (Option-N is NugTerm's: a new one, while one is in front)
    vm.keys("alt", "n")
    time.sleep(2)
    vm.type("uname -m > typed\n")
    vm.wait("the command typed in NugTerm", f"grep -qx \"$(uname -m)\" ~{USER}/typed", 20)
    vm.shot("terminal")

    # Flathub is there already; its first answer can take a while.
    vm.wait("installing a Flatpak app", f"flatpak install --system --noninteractive -y flathub {FLATPAK}", 900)
    time.sleep(4)
    vm.click(300, vm.height - 60)  # (the desktop: its own menus)
    vm.click(56, 9)
    vm.shot("apps-menu")
    vm.click(300, vm.height - 60)
    vm.click(middle[0] + 20, middle[1] + 50)  # (NugTerm again)
    vm.type(f"/usr/libexec/nugdesk/nugdesk-system launch {FLATPAK}.desktop\n")
    vm.wait("the Flatpak app", f"pgrep -u {USER} -f gnome-calculator")
    time.sleep(10)
    vm.shot("flatpak")
    vm.keys("alt", "f4")
    vm.wait("the Flatpak app closing", f"! pgrep -u {USER} -f gnome-calculator", 30)
    vm.shot("flatpak-closed")

    vm.click(21, 9)
    vm.click(40, 152)
    vm.wait("NugDesk ending at Log Out", f"! {running}", 30)
    vm.wait("the greeter, after Log Out", "pgrep -x gtkgreet")
    time.sleep(5)
    vm.shot("logged-out")

    crashes = vm.guest("coredumpctl list --no-legend --no-pager 2>/dev/null", check=False)
    if crashes:
        vm.failures.append(f"programs crashed:\n{crashes}")
    if vm.failures:
        sys.exit("Nanophoca's desktop:\n- " + "\n- ".join(vm.failures))
    print("Nanophoca's desktop works: logged in, used and logged out")


if __name__ == "__main__":
    main()
