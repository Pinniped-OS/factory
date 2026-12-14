#!/usr/bin/env python3
"""Scan the repo's scripts for fastboot, qdl, dd and bmaptool writes.

  flash_lint.py [ROOT]

It reads every tracked shell script (*.sh, *.bash, a sh or bash shebang),
Justfile and workflow file, and flags:

- fastboot flash, erase or format of a forbidden partition, the partition
  table or a whole LUN (partitions.py), and fastboot flashing, oem,
  flashall and update, which are never scripted;
- qdl with an XML file that writes such a partition, or that can't be read;
- dd of= or bmaptool copy onto a whole disk or a numbered partition;
- any of these where the target is a shell variable, since it can't be
  checked.

A line can carry "# hw-lint: allow <reason>" to accept a whole-disk or
unresolved target, such as writing an SD card the user picked. A forbidden
partition, a partition table write or an unlock can't be waived.

Markdown and tests/hardware itself are not scanned: they show bad commands
on purpose. Python scripts are not scanned either.
"""

import re
import shlex
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

import flash
import partitions

SHELL_SUFFIXES = {".sh", ".bash"}
JUST_NAMES = {"justfile", ".justfile"}
SHEBANG_RE = re.compile(rb"^#!\s*(?:/usr)?/bin/(?:env\s+)?(?:ba|da|z)?sh\b")
EXCLUDE = ("tests/hardware/",)
WAIVER_RE = re.compile(r"#\s*hw-lint:\s*allow\s+(\S.*)$")
SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "{", "}", ";;", "|&", "\n"}
TOOLS = {"fastboot", "qdl", "dd", "bmaptool"}
FASTBOOT_WRITE_VERBS = {"flash", "erase", "format"}
FASTBOOT_NEVER = {"flashing", "oem", "flashall", "update"}


@dataclass
class Finding:
    path: str
    line: int
    message: str
    waivable: bool

    def __str__(self):
        return f"{self.path}:{self.line}: {self.message}"


def tracked_files(root: Path) -> list[str]:
    try:
        out = subprocess.run(["git", "-C", str(root), "ls-files", "-z"],
                             check=True, capture_output=True).stdout
        return [p for p in out.decode().split("\0") if p]
    except (OSError, subprocess.CalledProcessError):
        return [str(p.relative_to(root)) for p in root.rglob("*")
                if p.is_file() and ".git" not in p.parts]


def wanted(root: Path, rel: str) -> bool:
    if rel.startswith(EXCLUDE) or rel.endswith(".md"):
        return False
    path = root / rel
    if path.suffix in SHELL_SUFFIXES or path.suffix == ".just":
        return True
    if path.name.lower() in JUST_NAMES:
        return True
    if rel.startswith(".github/workflows/") and path.suffix in (".yml", ".yaml"):
        return True
    try:
        with open(path, "rb") as f:
            return bool(SHEBANG_RE.match(f.readline()))
    except OSError:
        return False


def logical_lines(text: str):
    """Yield (first line number, joined text, raw text) with \\ joined."""
    buf, raw, start = [], [], None
    for n, line in enumerate(text.splitlines(), 1):
        if start is None:
            start = n
        raw.append(line)
        if line.endswith("\\"):
            buf.append(line[:-1])
            continue
        buf.append(line)
        yield start, " ".join(buf), "\n".join(raw)
        buf, raw, start = [], [], None
    if buf:
        yield start, " ".join(buf), "\n".join(raw)


def strip_comment(line: str) -> str:
    """Drop a shell comment: # at the start or after whitespace."""
    return re.sub(r"(^|\s)#.*$", "", line)


def tokens(line: str) -> list[str]:
    lex = shlex.shlex(line, posix=True, punctuation_chars=";&|()")
    lex.whitespace_split = True
    lex.commenters = ""
    try:
        return list(lex)
    except ValueError:
        return line.split()


def commands(toks: list[str]):
    """Split tokens into simple commands, then yield the tool and its args."""
    current: list[str] = []
    for t in toks + [";"]:
        if t in SEPARATORS:
            for i, word in enumerate(current):
                if Path(word).name in TOOLS:
                    yield Path(word).name, current[i + 1:]
                    break
            current = []
        else:
            current.append(t)


def unresolved(word: str) -> bool:
    return "$" in word or "`" in word or "*" in word


def check_fastboot(args):
    for i, a in enumerate(args):
        verb = a.split(":", 1)[0]
        if verb in FASTBOOT_NEVER:
            yield f"fastboot {a} is never scripted", False
        elif verb in FASTBOOT_WRITE_VERBS:
            if i + 1 >= len(args):
                yield f"fastboot {a} with no partition", True
                continue
            part = args[i + 1]
            if unresolved(part):
                yield f"fastboot {a} {part}: can't check a partition held in a variable", True
                continue
            why = partitions.refusal(part)
            if why:
                yield f"fastboot {a}: {why}", False


def check_qdl(args, root: Path):
    xmls = [a for a in args if not a.startswith("-") and a.endswith(".xml")]
    if not xmls:
        yield "qdl with no XML file named, so its writes can't be checked", True
    for x in xmls:
        if unresolved(x):
            yield f"qdl {x}: can't check an XML file held in a variable", True
            continue
        try:
            labels = flash._qdl_xml_writes(root / x)
        except flash.Refused as e:
            yield f"qdl: {e}", False
            continue
        for label in labels:
            why = partitions.refusal(label)
            if why:
                yield f"qdl {x}: {why}", False


def check_target(tool, target):
    if unresolved(target):
        yield f"{tool} writes to {target}, which can't be checked", True
        return
    why = partitions.device_target_refusal(target)
    if why:
        # A forbidden partition label can't be waived; a whole disk can.
        forbidden = "forbidden" in why or "whole-LUN" in why
        yield f"{tool}: {why}", not forbidden


def check_dd(args):
    for a in args:
        if a.startswith("of="):
            yield from check_target("dd", a[3:])


def check_bmaptool(args):
    if not args or args[0] != "copy":
        return
    positional = [a for a in args[1:] if not a.startswith("-")]
    if positional:
        yield from check_target("bmaptool", positional[-1])


def lint_text(rel: str, text: str, root: Path) -> list[Finding]:
    found = []
    for n, line, raw in logical_lines(text):
        waiver = WAIVER_RE.search(raw)
        for tool, args in commands(tokens(strip_comment(line))):
            if tool == "fastboot":
                hits = check_fastboot(args)
            elif tool == "qdl":
                hits = check_qdl(args, root)
            elif tool == "dd":
                hits = check_dd(args)
            else:
                hits = check_bmaptool(args)
            for message, waivable in hits:
                if waivable and waiver:
                    continue
                found.append(Finding(rel, n, message, waivable))
    return found


def lint(root) -> tuple[list[str], list[Finding]]:
    root = Path(root).resolve()
    files = [rel for rel in tracked_files(root) if wanted(root, rel)]
    findings = []
    for rel in files:
        try:
            text = (root / rel).read_text(encoding="utf-8", errors="replace")
        except OSError as e:
            findings.append(Finding(rel, 0, f"can't read: {e}", False))
            continue
        findings += lint_text(rel, text, root)
    return files, findings


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if argv[:1] in (["-h"], ["--help"]):
        print(__doc__)
        return 0
    root = Path(argv[0]) if argv else Path(__file__).resolve().parents[2]
    files, findings = lint(root)
    for f in findings:
        print(f, file=sys.stderr)
    print(f"flash lint: scanned {len(files)} files, {len(findings)} findings")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
