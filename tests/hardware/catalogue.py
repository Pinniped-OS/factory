#!/usr/bin/env python3
"""Load and check the hardware test device catalogue.

One file per unit, named <id>.yaml, checked against schema.yaml plus the
rules a schema can't say. The repo holds only placeholder examples in
tests/hardware/devices; real units live in a private directory passed with
--catalogue, since this repo is public.

  catalogue.py check [DIR]    check every <id>.yaml in DIR
"""

import argparse
import sys
from pathlib import Path

import partitions
import schemalite

HERE = Path(__file__).resolve().parent
SCHEMA = HERE / "schema.yaml"
EXAMPLES = HERE / "devices"


class CatalogueError(Exception):
    pass


def check_entry(entry, name: str | None = None, schema=None) -> list[str]:
    """Return the problems with one catalogue entry."""
    schema = schemalite.load(SCHEMA) if schema is None else schema
    errors = schemalite.validate(entry, schema)
    if errors or not isinstance(entry, dict):
        return errors

    if name is not None and entry["id"] != name:
        errors.append(f"$.id: {entry['id']!r} must match the file name {name!r}")

    is_example = entry["id"].startswith("example-")
    if entry["example"] != is_example:
        errors.append("$.example: must be true exactly when the id starts with 'example-'")
    if entry["example"] and not entry["hold"]:
        errors.append("$.hold: an example entry must be held")

    extra = entry["forbidden_partitions"]
    for part in entry["flash"]["allowed_partitions"]:
        why = partitions.refusal(part, extra)
        if why:
            errors.append(f"$.flash.allowed_partitions: {why}")
    if entry["flash"]["tool"] == "none" and entry["flash"]["allowed_partitions"]:
        errors.append("$.flash.allowed_partitions: must be empty when the tool is 'none'")

    backups = entry["backups_verified"]
    if backups["verified"] and not backups["date"]:
        errors.append("$.backups_verified.date: needed when verified is true")

    locks = entry["account_locks"]
    if locks["locks"] and not locks["checked"]:
        errors.append("$.account_locks.checked: locks are listed, so they were checked")
    return errors


def load_dir(directory) -> dict[str, dict]:
    """Load every <id>.yaml in a directory. Raise if any is invalid."""
    directory = Path(directory)
    schema = schemalite.load(SCHEMA)
    entries, problems = {}, []
    files = sorted(directory.glob("*.yaml"))
    if not files:
        raise CatalogueError(f"{directory}: no <id>.yaml files")
    for path in files:
        try:
            entry = schemalite.load(path)
        except ValueError as e:
            problems.append(str(e))
            continue
        for e in check_entry(entry, path.stem, schema):
            problems.append(f"{path}: {e}")
        if isinstance(entry, dict):
            entries[path.stem] = entry
    if problems:
        raise CatalogueError("\n".join(problems))
    return entries


def get(directory, device_id: str) -> dict:
    entries = load_dir(directory)
    if device_id not in entries:
        raise CatalogueError(f"{directory}: no device {device_id!r}")
    return entries[device_id]


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    check = sub.add_parser("check", help="check a catalogue directory")
    check.add_argument("directory", nargs="?", default=str(EXAMPLES))
    args = parser.parse_args(argv)
    try:
        entries = load_dir(args.directory)
    except CatalogueError as e:
        print(e, file=sys.stderr)
        return 1
    print(f"{len(entries)} catalogue entries OK in {args.directory}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
