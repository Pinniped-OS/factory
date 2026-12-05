#!/usr/bin/env python3
"""Check that workflow action references are pinned to full commit SHAs."""

import re
import sys
from pathlib import Path

WORKFLOWS = Path(__file__).resolve().parents[1] / "workflows"
USES = re.compile(
    r"""(?:^\s*(?:-\s+)?|[{,]\s*)(?:uses|"uses"|'uses')\s*:\s*"""
    r"""(?P<value>"[^"]*"|'[^']*'|[^,\s}#]+)?"""
)
BLOCK = re.compile(r":\s*[|>](?:[+-]?[1-9]?|[1-9][+-]?)\s*$")
PINNED = re.compile(r"[^@\s]+@[0-9a-fA-F]{40}")
OWN_WORKFLOW = re.compile(
    r"Pinniped-OS/[^/\s@]+/\.github/workflows/[^/\s@]+\.ya?ml@[^@\s]+"
)


def without_comment(line):
    quote = None
    for i, char in enumerate(line):
        if char in "'\"" and (i == 0 or line[i - 1] != "\\"):
            if quote == char:
                quote = None
            elif quote is None:
                quote = char
        elif char == "#" and quote is None and (i == 0 or line[i - 1].isspace()):
            return line[:i]
    return line


def violations(path):
    block_indent = None
    for number, line in enumerate(path.read_text().splitlines(), 1):
        indent = len(line) - len(line.lstrip())
        if block_indent is not None:
            if not line.strip() or indent > block_indent:
                continue
            block_indent = None
        line = without_comment(line)
        for match in USES.finditer(line):
            value = match.group("value") or ""
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
                value = value[1:-1]
            if not (value.startswith("./") or PINNED.fullmatch(value) or OWN_WORKFLOW.fullmatch(value)):
                yield number, value
        if BLOCK.search(line):
            block_indent = indent + (2 if line.lstrip().startswith("- ") else 0)


def main(directory=WORKFLOWS):
    failed = False
    for path in sorted(Path(directory).glob("*.yml")):
        for number, value in violations(path):
            print(f"{path}:{number}: unpinned uses: {value!r}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]) if len(sys.argv) > 1 else WORKFLOWS))
