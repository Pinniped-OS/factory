#!/usr/bin/env python3
"""Check that config fragments survived `make olddefconfig` (factory#256).

  check_config.py TREE DOTCONFIG FRAGMENT...

For every line of each fragment, CONFIG_X=value or "# CONFIG_X is not set":

  - X must be defined ("config X" or "menuconfig X") in a Kconfig file under
    TREE, so a symbol that was renamed or removed upstream is named, not
    silently dropped;
  - DOTCONFIG must hold the same value. Kconfig drops or lowers a value whose
    dependencies are not met (=y becomes =m, or the line goes), and that is
    reported too.

Exit 0 when every line survived, 1 when any did not, 2 on bad arguments.
"""

import re
import sys
from pathlib import Path

SET = re.compile(r"^CONFIG_([A-Za-z0-9_]+)=(.*)$")
UNSET = re.compile(r"^# CONFIG_([A-Za-z0-9_]+) is not set$")
DEFINED = re.compile(r"^\s*(?:menu)?config\s+([A-Za-z0-9_]+)\s*$", re.MULTILINE)


def parse(text):
    """{symbol: value} from a fragment or .config; None means not set."""
    values = {}
    for line in text.splitlines():
        line = line.strip()
        if match := SET.match(line):
            values[match.group(1)] = match.group(2)
        elif match := UNSET.match(line):
            values[match.group(1)] = None
    return values


def kconfig_symbols(tree):
    """Every symbol a Kconfig file under tree defines."""
    symbols = set()
    for path in Path(tree).rglob("Kconfig*"):
        if path.is_file():
            symbols.update(DEFINED.findall(path.read_text(errors="replace")))
    return symbols


def problems(wanted, actual, defined):
    """One message per fragment line that did not survive."""
    for symbol, value in wanted.items():
        if symbol not in defined:
            yield f"CONFIG_{symbol}: no such symbol in this kernel's Kconfig"
            continue
        got = actual.get(symbol)
        if got != value:
            want = "not set" if value is None else value
            have = "not set" if got is None else got
            yield f"CONFIG_{symbol}: wanted {want}, .config has {have}"


def main(argv):
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    tree, dotconfig, fragments = argv[0], argv[1], argv[2:]
    actual = parse(Path(dotconfig).read_text())
    defined = kconfig_symbols(tree)
    failed = False
    for fragment in fragments:
        wanted = parse(Path(fragment).read_text())
        found = list(problems(wanted, actual, defined))
        for message in found:
            print(f"{fragment}: {message}", file=sys.stderr)
        failed = failed or bool(found)
        print(f"{fragment}: {len(wanted) - len(found)} of {len(wanted)} lines survived")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
