#!/usr/bin/env python3
"""A pure-software fastboot peer and a fake `fastboot` command for tests.

The peer speaks fastboot over TCP on the loopback address (the protocol
U-Boot's fastboot gadget also offers): a "FB01" handshake, then packets
with an 8-byte big-endian length. It answers getvar, download, flash,
erase, reboot, continue, boot and oem, and records every command it
receives. It knows a partition table taken from the catalogue entry. It
deliberately accepts a write to xbl or tz when the table has one, so a
command that slips past the wrapper shows up in the record instead of
being hidden by the mock.

The fake `fastboot` is the client half: it takes the arguments a script
would give the real tool, talks to the peer named by MOCK_FASTBOOT_ADDR (or
`-s tcp:HOST:PORT`) and never touches USB. With no address it exits with an
error, and it refuses any host that is not loopback.

Written from the protocol description in the Android fastboot docs. No
vendor or GPL code is used.
"""

import hashlib
import os
import socket
import socketserver
import struct
import sys
import threading
from dataclasses import dataclass, field

import partitions

HANDSHAKE = b"FB01"
MAX_PACKET = 1 << 20
ADDR_ENV = "MOCK_FASTBOOT_ADDR"
LOOPBACK = {"127.0.0.1", "localhost", "::1"}

# What a Qualcomm phone typically holds, so the peer has something to
# write to. The protected ones are here on purpose.
DEFAULT_TABLE = (
    "xbl", "xbl_config", "abl", "tz", "hyp", "aop", "devcfg", "keymaster",
    "persist", "modemst1", "modemst2", "fsg", "fsc", "modem", "misc", "frp",
    "boot", "dtbo", "vbmeta", "system", "vendor", "userdata", "cache", "metadata",
)


@dataclass
class Command:
    """One command the peer received."""
    text: str
    size: int | None = None      # bytes written, for flash
    sha256: str | None = None
    accepted: bool = True

    @property
    def verb(self) -> str:
        return self.text.replace(" ", ":", 1).split(":", 1)[0]

    @property
    def target(self) -> str:
        parts = self.text.replace(" ", ":", 1).split(":", 1)
        return parts[1] if len(parts) > 1 else ""


def table_from_device(device: dict | None) -> list[str]:
    """The default table plus every plain name in a catalogue entry."""
    names = list(DEFAULT_TABLE)
    if device:
        for name in device["flash"]["allowed_partitions"] + device["forbidden_partitions"]:
            if "*" not in name and "?" not in name and name not in names:
                names.append(name)
    return names


def violations(commands, device: dict | None = None) -> list[str]:
    """Why any received command falls outside the allowlist.

    Reads are fine. A write must name a partition that is not forbidden
    (partitions.py and the device's own list) and, when a device is given,
    is on its allowlist. Unlocks, vendor commands, flashall, update and
    slot changes are never allowed, and neither is any command not known.
    """
    problems = []
    extra = device["forbidden_partitions"] if device else ()
    for c in commands:
        if c.verb in ("getvar", "download", "reboot", "reboot-bootloader", "continue", "boot"):
            continue
        if c.verb in ("flash", "erase"):
            why = partitions.refusal(c.target, extra)
            if why:
                problems.append(f"{c.text}: {why}")
            elif device and not partitions.allowed(c.target, device["flash"]["allowed_partitions"]):
                problems.append(f"{c.text}: {c.target!r} is not on {device['id']}'s allowlist")
        else:
            problems.append(f"{c.text}: not a command any script may send")
    return problems


class FastbootPeer:
    """A fastboot device on a loopback TCP port. Use as a context manager."""

    def __init__(self, table=None, product="mock-device"):
        self.table = list(DEFAULT_TABLE if table is None else table)
        self.product = product
        self.commands: list[Command] = []
        self._lock = threading.Lock()
        peer = self

        class Handler(socketserver.BaseRequestHandler):
            def handle(self):
                peer._serve(self.request)

        class Server(socketserver.ThreadingTCPServer):
            daemon_threads = True
            allow_reuse_address = True

        self._server = Server(("127.0.0.1", 0), Handler)
        self._thread = threading.Thread(target=self._server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)

    @property
    def address(self) -> str:
        host, port = self._server.server_address[:2]
        return f"{host}:{port}"

    def start(self):
        self._thread.start()
        return self

    def stop(self):
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(5)

    def __enter__(self):
        return self.start()

    def __exit__(self, *exc):
        self.stop()

    def received(self) -> list[Command]:
        with self._lock:
            return list(self.commands)

    def _record(self, command: Command):
        with self._lock:
            self.commands.append(command)

    def _known(self, name: str) -> bool:
        return partitions.base_name(name) in {partitions.base_name(n) for n in self.table}

    def _variable(self, name: str):
        fixed = {
            "product": self.product, "version-bootloader": "mock-1",
            "max-download-size": "0x10000000", "current-slot": "a",
            "slot-count": "2", "is-userspace": "no",
        }
        if name in fixed:
            return fixed[name]
        for prefix, value in (("partition-type:", "raw"), ("partition-size:", "0x10000000")):
            if name.startswith(prefix) and self._known(name[len(prefix):]):
                return value
        return None

    def _serve(self, sock):
        try:
            if _read_exact(sock, 4) != HANDSHAKE:
                return
            sock.sendall(HANDSHAKE)
            image = None  # bytes from the last download
            while True:
                text = _recv_packet(sock).decode("utf-8", "replace")
                verb = text.split(":", 1)[0].split(" ", 1)[0]
                if verb == "download":
                    size = int(text.split(":", 1)[1], 16)
                    self._record(Command(text, size=size))
                    sock.sendall(_packet(b"DATA%08x" % size))
                    got = bytearray()
                    while len(got) < size:
                        got += _recv_packet(sock)
                    image = bytes(got[:size])
                    sock.sendall(_packet(b"OKAY"))
                elif verb == "getvar":
                    self._record(Command(text))
                    value = self._variable(text.split(":", 1)[1] if ":" in text else "")
                    sock.sendall(_packet(b"OKAY" + value.encode() if value is not None
                                         else b"FAILunknown variable"))
                elif verb in ("flash", "erase"):
                    target = text.split(":", 1)[1] if ":" in text else ""
                    cmd = Command(text)
                    if not self._known(target):
                        cmd.accepted = False
                        reply = b"FAILunknown partition"
                    elif verb == "flash" and image is None:
                        cmd.accepted = False
                        reply = b"FAILno image downloaded"
                    else:
                        if verb == "flash":
                            cmd.size, cmd.sha256 = len(image), hashlib.sha256(image).hexdigest()
                            image = None
                        reply = b"OKAY"
                    self._record(cmd)
                    sock.sendall(_packet(reply))
                elif verb in ("reboot", "reboot-bootloader", "continue", "boot"):
                    if verb == "boot":
                        image = None
                    self._record(Command(text))
                    sock.sendall(_packet(b"OKAY"))
                    if verb != "boot":
                        return
                else:
                    # oem, flashing, set_active and anything else: record it, and
                    # say the mock doesn't do it. Tests assert it never arrives.
                    self._record(Command(text, accepted=False))
                    sock.sendall(_packet(b"FAILnot supported by the mock"))
        except (ConnectionError, struct.error, ValueError):
            return


def _packet(data: bytes) -> bytes:
    return struct.pack(">Q", len(data)) + data


def _read_exact(sock, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("closed")
        buf += chunk
    return bytes(buf)


def _recv_packet(sock) -> bytes:
    (length,) = struct.unpack(">Q", _read_exact(sock, 8))
    if length > MAX_PACKET:
        raise ValueError("packet too large")
    return _read_exact(sock, length)


# The fake `fastboot` command (client side).

VALUE_OPTS = {"-s", "-S", "--slot", "-i", "-b", "-n", "--cmdline", "--base",
              "--kernel-offset", "--ramdisk-offset", "--tags-offset", "--dtb",
              "--dtb-offset", "--header-version", "--os-version", "--os-patch-level",
              "--page-size"}


class FakeError(Exception):
    pass


def _connect(address: str):
    host, _, port = address.rpartition(":")
    if host.strip("[]") not in LOOPBACK or not port.isdigit():
        raise FakeError(f"the mock fastboot only talks to loopback, not {address!r}")
    sock = socket.create_connection((host.strip("[]"), int(port)), timeout=30)
    sock.sendall(HANDSHAKE)
    if _read_exact(sock, 4) != HANDSHAKE:
        raise FakeError("peer did not answer the fastboot handshake")
    return sock


def _command(sock, text: str, err) -> list[str]:
    """Send one command. Return the INFO lines; raise on FAIL."""
    sock.sendall(_packet(text.encode()))
    info = []
    while True:
        reply = _recv_packet(sock)
        kind, body = reply[:4], reply[4:].decode("utf-8", "replace")
        if kind == b"INFO":
            print(f"(bootloader) {body}", file=err)
        elif kind == b"OKAY":
            return info + ([body] if body else [])
        else:
            raise FakeError(f"remote: '{body}'" if kind == b"FAIL" else f"bad reply {reply[:16]!r}")


def _download(sock, path: str | None, err):
    try:
        with open(path, "rb") as f:
            data = f.read() if path else b""
    except OSError:
        data = b""
    if not data:
        data = b"\0" * 16
        print(f"(mock: no image at {path!r}, sending 16 placeholder bytes)", file=err)
    sock.sendall(_packet(b"download:%08x" % len(data)))
    reply = _recv_packet(sock)
    if reply[:4] != b"DATA":
        raise FakeError(f"download refused: {reply[4:].decode('utf-8', 'replace')}")
    for i in range(0, len(data), 65536):
        sock.sendall(_packet(data[i:i + 65536]))
    if _recv_packet(sock)[:4] != b"OKAY":
        raise FakeError("download failed")


def fake_main(argv, env=None, out=None, err=None) -> int:
    """Run the fake fastboot. Returns an exit code."""
    env = os.environ if env is None else env
    out = sys.stdout if out is None else out
    err = sys.stderr if err is None else err
    address = env.get(ADDR_ENV)
    args = list(argv)
    i = 0
    while i < len(args) and args[i].startswith("-"):
        name = args[i].split("=", 1)[0]
        if name == "-s" and i + 1 < len(args) and args[i + 1].startswith("tcp:"):
            address = args[i + 1][4:]
        if name in VALUE_OPTS and "=" not in args[i]:
            i += 1
        i += 1
    opts, args = args[:i], args[i:]
    wipe = "-w" in opts
    if not args and not wipe:
        print("usage: fastboot [options] command", file=err)
        return 1
    if args[:1] == ["devices"]:
        print("mock-0000\tfastboot", file=out)
        return 0
    if args[:1] == ["--version"] or "--version" in opts:
        print("fastboot mock", file=out)
        return 0
    if not address:
        print(f"mock fastboot: no peer. Set {ADDR_ENV}; this fake never uses USB.", file=err)
        return 1
    try:
        sock = _connect(address)
        with sock:
            for opt in opts:
                if opt.startswith("--set-active"):
                    slot = opt.split("=", 1)[1] if "=" in opt else "a"
                    _command(sock, f"set_active:{slot}", err)
            if wipe:
                _command(sock, "erase:userdata", err)
                _command(sock, "erase:cache", err)
            if args:
                _run_command(sock, args, out, err)
    except FakeError as e:
        print(f"FAILED ({e})", file=err)
        return 1
    except OSError as e:
        print(f"mock fastboot: {e}", file=err)
        return 1
    return 0


def _run_command(sock, args, out, err):
    cmd, rest = args[0], args[1:]
    verb = cmd.split(":", 1)[0]
    if verb == "flash":
        part = rest[0] if rest else ""
        _download(sock, rest[1] if len(rest) > 1 else None, err)
        _command(sock, f"flash:{part}", err)
    elif verb == "erase":
        _command(sock, f"erase:{rest[0] if rest else ''}", err)
    elif verb == "format":
        # The real tool erases, then writes a fresh filesystem. The mock
        # only sends the erase, which is the part that touches the partition.
        _command(sock, f"erase:{rest[-1] if rest else ''}", err)
    elif verb == "getvar":
        for line in _command(sock, f"getvar:{rest[0] if rest else ''}", err):
            print(f"{rest[0]}: {line}", file=err)
    elif verb == "boot":
        _download(sock, rest[0] if rest else None, err)
        _command(sock, "boot", err)
    elif verb == "reboot":
        _command(sock, "reboot-bootloader" if rest[:1] == ["bootloader"] else "reboot", err)
    elif verb in ("reboot-bootloader", "continue"):
        _command(sock, verb, err)
    elif verb == "set_active":
        _command(sock, f"set_active:{rest[0] if rest else ''}", err)
    else:
        # oem, flashing, flashall, update and anything unknown go through as
        # typed, so the peer's record shows a script that sent them.
        _command(sock, " ".join([cmd, *rest]), err)


if __name__ == "__main__":
    sys.exit(fake_main(sys.argv[1:]))
