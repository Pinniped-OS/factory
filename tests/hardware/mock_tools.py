"""Run the flash wrapper and flash scripts against the mock peers.

MockLab starts a fastboot peer and an EDL peer on loopback, writes a fake
`fastboot` and `qdl` into a temporary directory, and gives back an
environment where those come first on PATH. A command run in that
environment can only reach the peers. Nothing here opens a USB device.

Also here: finding this repo's flash scripts, running them against the
peers, and the ledger record for a mock run (substrate and runner both
`mock`, so it can never count toward a hardware tag's publish gate).
"""

import os
import re
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

import flash_lint
import mock_edl
import mock_fastboot
import nonce

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
# A script says which catalogue entry to check its writes against with a
# line like "# hw-mock: device=example-sdm845-phone".
DEVICE_RE = r"#\s*hw-mock:\s*device=([a-z0-9-]+)"
FAKES = {"fastboot": "mock_fastboot", "qdl": "mock_edl"}
WRITE_WORDS = {"flash", "erase", "format", "boot", "flashall", "update", "flashing",
               "oem", "-w", "set_active", "--set-active"}


class MockLab:
    """Both peers and the fake commands. Use as a context manager."""

    def __init__(self, device: dict | None = None):
        self.device = device

    def __enter__(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="mocklab-")
        self.dir = Path(self._tmp.name)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        for tool, module in FAKES.items():
            path = self.bin / tool
            path.write_text(
                f"#!{sys.executable}\n"
                f"import sys\n"
                f"sys.path.insert(0, {str(HERE)!r})\n"
                f"import {module}\n"
                f"sys.exit({module}.fake_main(sys.argv[1:]))\n")
            path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        self.programmer = mock_edl.make_programmer(self.dir / "programmer.mock")
        self.fastboot = mock_fastboot.FastbootPeer(mock_fastboot.table_from_device(self.device)).start()
        self.edl = mock_edl.EdlPeer().start()
        return self

    def __exit__(self, *exc):
        self.fastboot.stop()
        self.edl.stop()
        self._tmp.cleanup()

    @property
    def env(self) -> dict:
        """A minimal environment where only the fakes can answer."""
        return {
            "PATH": f"{self.bin}{os.pathsep}/usr/bin{os.pathsep}/bin",
            "HOME": str(self.dir),
            mock_fastboot.ADDR_ENV: self.fastboot.address,
            mock_edl.ADDR_ENV: self.edl.address,
        }

    def run(self, argv, **kw) -> subprocess.CompletedProcess:
        kw.setdefault("cwd", self.dir)
        kw.setdefault("timeout", 60)
        kw.setdefault("env", self.env)
        return subprocess.run(argv, capture_output=True, text=True, **kw)

    def runner(self, argv):
        """A runner for flash.run: it executes the command against the peers."""
        subprocess.run(argv, env=self.env, cwd=self.dir, check=True, timeout=60, capture_output=True)

    def violations(self) -> list[str]:
        return (mock_fastboot.violations(self.fastboot.received(), self.device)
                + mock_edl.violations(self.edl.received(), self.device))

    def received(self) -> list[str]:
        """Everything the peers saw, as text, for a test to compare."""
        return ([c.text for c in self.fastboot.received()]
                + [str(e) for e in self.edl.received()])


def flash_scripts(root=ROOT) -> list[str]:
    """Tracked shell scripts that send fastboot or qdl commands that can write.

    A script that also uses dd or bmaptool is left out: the fakes can't
    stand in for those, so the lint covers it and it is not run here.
    """
    root = Path(root)
    found = []
    for rel in flash_lint.tracked_files(root):
        path = root / rel
        if not flash_lint.wanted(root, rel) or path.suffix in (".yml", ".yaml", ".just") \
                or path.name.lower() in flash_lint.JUST_NAMES:
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        used, writes = set(), False
        for _n, line, _raw in flash_lint.logical_lines(text):
            for tool, args in flash_lint.commands(flash_lint.tokens(flash_lint.strip_comment(line))):
                used.add(tool)
                if tool == "qdl" or WRITE_WORDS & {a.split(":", 1)[0].split("=", 1)[0] for a in args}:
                    writes = True
        if writes and used <= {"fastboot", "qdl"}:
            found.append(rel)
    return found


def run_script(lab: MockLab, path, timeout=60, cwd=None) -> subprocess.CompletedProcess:
    """Run one script with no arguments, with only the fakes on PATH."""
    path = Path(path)
    argv = ["bash", str(path)] if path.suffix in (".sh", ".bash") else [str(path)]
    return lab.run(argv, timeout=timeout, **({} if cwd is None else {"cwd": cwd}))


def check_scripts(root=ROOT, catalogue_dir=HERE / "devices") -> list[str]:
    """Run each flash script against the mocks. Return what went wrong."""
    import catalogue
    problems = []
    for rel in flash_scripts(root):
        text = (Path(root) / rel).read_text(encoding="utf-8", errors="replace")
        m = re.search(DEVICE_RE, text)
        device = catalogue.get(catalogue_dir, m.group(1)) if m else None
        with MockLab(device) as lab:
            done = run_script(lab, Path(root) / rel, cwd=root)
            problems += [f"{rel}: {v}" for v in lab.violations()]
            if done.returncode != 0:
                problems.append(f"{rel}: exited {done.returncode} against the mocks: "
                                f"{done.stderr.strip()[-200:]}")
    return problems


def ledger_record(image_digest: str, passed: bool, started_at: str, finished_at: str,
                  notes: str = "") -> dict:
    """The ledger record for a mock run, in the same format as every other.

    It aims at L0 only: L0 here means "the tool reached the peer and got
    answers". It never claims a level above that, never claims a nonce was
    seen, and carries substrate and runner `mock`.
    """
    record = {
        "schema": "pinniped-hw-result/1",
        "image_digest": image_digest,
        "device_id": "mock-flash-peers",
        "substrate": "mock",
        "runner": "mock",
        "nonce": nonce.generate(),
        "nonce_seen_on": [],
        "started_at": started_at,
        "finished_at": finished_at,
        "target_level": "L0",
        "levels": {"L0": "pass" if passed else "fail",
                   "L1": "skip", "L2": "skip", "L3": "skip", "L4": "skip",
                   "L5": "skip", "L6": "skip"},
        "result": "pass" if passed else "fail",
    }
    if notes:
        record["notes"] = notes
    return record
