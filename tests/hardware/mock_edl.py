#!/usr/bin/env python3
"""A pure-software Qualcomm EDL peer and a fake `qdl` command for tests.

The peer plays the device on a loopback TCP port. It follows the message
order the fwupd Firehose page documents: a Sahara hello, a hello response,
read-data requests for the programmer, end of image, done; then Firehose
XML, each message answered with a response element that says ACK. A
`program` entry is acknowledged, then the peer reads the raw payload, then
acknowledges again. Every Firehose entry is recorded.

The programmer is a synthetic placeholder (make_programmer), never a vendor
loader. The peer rejects any other file, and the fake `qdl` refuses to send
one, so a real loader can't be pushed through by mistake.

The fake `qdl` is the client half. It reads the XML files the way a script
would name them, talks to MOCK_EDL_ADDR on loopback only, and never touches
USB.

The Sahara field layouts are written from memory of the public protocol
description and have not been compared with a real device. They only have
to agree between this peer and this fake client.
"""

import os
import socket
import socketserver
import struct
import sys
import threading
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from pathlib import Path

import partitions

ADDR_ENV = "MOCK_EDL_ADDR"
LOOPBACK = {"127.0.0.1", "localhost", "::1"}
MAGIC = b"PINNIPED-MOCK-EDL-PROGRAMMER-V1\n"  # 32 bytes
HEADER_LEN = len(MAGIC) + 4  # magic, then the whole file length as a uint32
MAX_PAYLOAD = 64 << 20

# Sahara commands.
HELLO, HELLO_RESP, READ_DATA, END_IMAGE, DONE, DONE_RESP = 1, 2, 3, 4, 5, 6
IMAGE_ID = 13

# Firehose entries a script may send. Anything else is outside the allowlist.
ALLOWED_TAGS = {"configure", "power", "read", "program", "erase"}


def make_programmer(path, size: int = 256) -> Path:
    """Write a placeholder programmer. It contains no code."""
    size = max(size, HEADER_LEN)
    path = Path(path)
    path.write_bytes(MAGIC + struct.pack("<I", size) + b"\0" * (size - HEADER_LEN))
    return path


@dataclass
class Entry:
    """One Firehose entry the peer received."""
    tag: str
    attrs: dict = field(default_factory=dict)
    size: int | None = None  # payload bytes read, for program
    accepted: bool = True

    @property
    def label(self) -> str:
        return self.attrs.get("label", "")

    def __str__(self):
        attrs = " ".join(f'{k}="{v}"' for k, v in self.attrs.items())
        return f"<{self.tag} {attrs}>".replace(" >", ">")


def violations(entries, device: dict | None = None) -> list[str]:
    """Why any received Firehose entry falls outside the allowlist."""
    problems = []
    extra = device["forbidden_partitions"] if device else ()
    for e in entries:
        if e.tag not in ALLOWED_TAGS:
            problems.append(f"{e}: not an entry any script may send")
        elif e.tag in ("program", "erase"):
            if not e.label:
                problems.append(f"{e}: no label, so it could cover a whole LUN")
                continue
            why = partitions.refusal(e.label, extra)
            if why:
                problems.append(f"{e}: {why}")
            elif e.attrs.get("start_sector", "").strip() == "0":
                problems.append(f"{e}: starts at sector 0")
            elif device and not partitions.allowed(e.label, device["flash"]["allowed_partitions"]):
                problems.append(f"{e}: {e.label!r} is not on {device['id']}'s allowlist")
    return problems


def _read_exact(sock, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(min(65536, n - len(buf)))
        if not chunk:
            raise ConnectionError("closed")
        buf += chunk
    return bytes(buf)


def _sahara(cmd: int, *words: int) -> bytes:
    return struct.pack(f"<II{len(words)}I", cmd, 8 + 4 * len(words), *words)


def _read_sahara(sock) -> tuple[int, bytes]:
    cmd, length = struct.unpack("<II", _read_exact(sock, 8))
    if length < 8 or length > 4096:
        raise ValueError("bad sahara length")
    return cmd, _read_exact(sock, length - 8)


def _firehose(value: str, **attrs) -> bytes:
    body = "".join(f' {k}="{v}"' for k, v in attrs.items())
    return f'<?xml version="1.0" encoding="UTF-8" ?><data><response value="{value}"{body}/></data>'.encode()


def _read_xml(sock) -> bytes:
    buf = bytearray()
    while not buf.endswith(b"</data>"):
        byte = sock.recv(1)
        if not byte:
            raise ConnectionError("closed")
        buf += byte
        if len(buf) > 65536:
            raise ValueError("xml too long")
    return bytes(buf)


class EdlPeer:
    """An EDL device on a loopback TCP port. Use as a context manager."""

    def __init__(self):
        self.entries: list[Entry] = []
        self.sahara: list[str] = []  # the message names the peer saw, in order
        self.programmer_sha: str | None = None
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

    def received(self) -> list[Entry]:
        with self._lock:
            return list(self.entries)

    def _note(self, name: str):
        with self._lock:
            self.sahara.append(name)

    def _record(self, entry: Entry):
        with self._lock:
            self.entries.append(entry)

    def _serve(self, sock):
        try:
            if not self._load_programmer(sock):
                return
            self._firehose(sock)
        except (ConnectionError, struct.error, ValueError, ET.ParseError):
            return

    def _load_programmer(self, sock) -> bool:
        # Sahara version 2, minimum 1, command packet length 0x400, mode 0
        # (image transfer pending), then six reserved words.
        sock.sendall(_sahara(HELLO, 2, 1, 0x400, 0, 0, 0, 0, 0, 0, 0))
        cmd, _ = _read_sahara(sock)
        if cmd != HELLO_RESP:
            return False
        self._note("hello")
        sock.sendall(_sahara(READ_DATA, IMAGE_ID, 0, HEADER_LEN))
        head = _read_exact(sock, HEADER_LEN)
        self._note("read-data")
        if not head.startswith(MAGIC):
            sock.sendall(_sahara(END_IMAGE, IMAGE_ID, 1))  # status 1: rejected
            self._note("rejected")
            return False
        total = struct.unpack("<I", head[len(MAGIC):])[0]
        if total > MAX_PAYLOAD:
            return False
        if total > HEADER_LEN:
            sock.sendall(_sahara(READ_DATA, IMAGE_ID, HEADER_LEN, total - HEADER_LEN))
            _read_exact(sock, total - HEADER_LEN)
        sock.sendall(_sahara(END_IMAGE, IMAGE_ID, 0))
        cmd, _ = _read_sahara(sock)
        if cmd != DONE:
            return False
        self._note("done")
        sock.sendall(_sahara(DONE_RESP, 0))
        return True

    def _firehose(self, sock):
        while True:
            root = ET.fromstring(_read_xml(sock))
            for el in root:
                attrs = {k.lower(): v for k, v in el.attrib.items()}
                entry = Entry(el.tag.lower(), attrs)
                if entry.tag == "configure":
                    sock.sendall(_firehose("ACK", MaxPayloadSizeToTargetInBytes="1048576"))
                elif entry.tag == "program":
                    size = int(attrs.get("num_partition_sectors", "0")) * int(
                        attrs.get("sector_size_in_bytes", "512"))
                    if size > MAX_PAYLOAD:
                        entry.accepted = False
                        sock.sendall(_firehose("NAK"))
                    else:
                        sock.sendall(_firehose("ACK", rawmode="true"))
                        _read_exact(sock, size)
                        entry.size = size
                        sock.sendall(_firehose("ACK", rawmode="false"))
                elif entry.tag in ("erase", "patch", "read", "power"):
                    sock.sendall(_firehose("ACK"))
                else:
                    entry.accepted = False
                    sock.sendall(_firehose("NAK"))
                self._record(entry)
                if entry.tag == "power":
                    return


# The fake `qdl` command (client side).

QDL_VALUE_OPTS = {"--storage", "--serial", "--include", "-s", "-S", "-i"}


class FakeError(Exception):
    pass


def _connect(address: str):
    host, _, port = address.rpartition(":")
    if host.strip("[]") not in LOOPBACK or not port.isdigit():
        raise FakeError(f"the mock qdl only talks to loopback, not {address!r}")
    return socket.create_connection((host.strip("[]"), int(port)), timeout=30)


def _upload_programmer(sock, path: Path):
    try:
        data = path.read_bytes()
    except OSError as e:
        raise FakeError(f"can't read the programmer: {e}") from None
    if not data.startswith(MAGIC):
        raise FakeError(f"{path} is not the mock's placeholder programmer; "
                        "the mock never takes a vendor loader")
    cmd, _ = _read_sahara(sock)
    if cmd != HELLO:
        raise FakeError("no sahara hello")
    sock.sendall(_sahara(HELLO_RESP, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0))
    while True:
        cmd, body = _read_sahara(sock)
        if cmd == READ_DATA:
            _image, offset, length = struct.unpack("<3I", body[:12])
            chunk = data[offset:offset + length]
            sock.sendall(chunk + b"\0" * (length - len(chunk)))
        elif cmd == END_IMAGE:
            (_image, status) = struct.unpack("<2I", body[:8])
            if status:
                raise FakeError("programmer rejected")
            sock.sendall(_sahara(DONE))
        elif cmd == DONE_RESP:
            return
        else:
            raise FakeError(f"unexpected sahara command {cmd}")


def _send_xml(sock, el: ET.Element):
    sock.sendall(b'<?xml version="1.0" ?><data>' + ET.tostring(el) + b"</data>")
    reply = ET.fromstring(_read_xml(sock))
    for r in reply.iter("response"):
        return r
    raise FakeError("no response from the peer")


def _payload(el: ET.Element, search: list[Path]) -> bytes:
    size = int(el.get("num_partition_sectors", "0")) * int(
        el.get("SECTOR_SIZE_IN_BYTES", el.get("sector_size_in_bytes", "512")))
    if size > MAX_PAYLOAD:
        raise FakeError(f"{size} bytes is too large for the mock")
    data = b""
    name = el.get("filename", "")
    for base in search:
        if name and (base / name).is_file():
            data = (base / name).read_bytes()[:size]
            break
    return data + b"\0" * (size - len(data))


def fake_main(argv, env=None, out=None, err=None) -> int:
    env = os.environ if env is None else env
    err = sys.stderr if err is None else err
    out = sys.stdout if out is None else out
    positional, include = [], []
    i = 0
    args = list(argv)
    while i < len(args):
        a = args[i]
        name = a.split("=", 1)[0]
        if a.startswith("-"):
            if name in QDL_VALUE_OPTS:
                if "=" in a:
                    value = a.split("=", 1)[1]
                else:
                    i += 1
                    value = args[i] if i < len(args) else ""
                if name in ("--include", "-i"):
                    include.append(Path(value))
        else:
            positional.append(a)
        i += 1
    if len(positional) < 2:
        print("usage: qdl [options] programmer rawprogram.xml...", file=err)
        return 1
    address = env.get(ADDR_ENV)
    if not address:
        print(f"mock qdl: no peer. Set {ADDR_ENV}; this fake never uses USB.", file=err)
        return 1
    try:
        with _connect(address) as sock:
            _upload_programmer(sock, Path(positional[0]))
            config = ET.Element("configure", MemoryName="ufs", Verbose="0")
            if _send_xml(sock, config).get("value") != "ACK":
                raise FakeError("configure was refused")
            for xml_path in map(Path, positional[1:]):
                try:
                    root = ET.parse(xml_path).getroot()
                except (OSError, ET.ParseError) as e:
                    raise FakeError(f"can't read {xml_path}: {e}") from None
                search = [xml_path.parent, *include]
                for el in root:
                    if el.tag.lower() == "program":
                        sock.sendall(b'<?xml version="1.0" ?><data>' + ET.tostring(el) + b"</data>")
                        first = ET.fromstring(_read_xml(sock)).find("response")
                        if first is None or first.get("value") != "ACK":
                            raise FakeError(f"{xml_path}: program was refused")
                        sock.sendall(_payload(el, search))
                        done = ET.fromstring(_read_xml(sock)).find("response")
                        if done is None or done.get("value") != "ACK":
                            raise FakeError(f"{xml_path}: program failed")
                    elif _send_xml(sock, el).get("value") != "ACK":
                        raise FakeError(f"{xml_path}: <{el.tag}> was refused")
                    print(f"mock qdl: {el.tag} {el.get('label', '')}".rstrip(), file=out)
            _send_xml(sock, ET.Element("power", value="reset", DelayInSeconds="0"))
    except FakeError as e:
        print(f"mock qdl: {e}", file=err)
        return 1
    except (OSError, ET.ParseError, ValueError, struct.error) as e:
        print(f"mock qdl: {e}", file=err)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(fake_main(sys.argv[1:]))
