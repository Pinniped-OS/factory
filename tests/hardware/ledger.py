#!/usr/bin/env python3
"""The append-only hardware results ledger.

A ledger is a directory with one JSON Lines file per image digest:
sha256-<hex>.jsonl. Each line is one test run, in the format of
result-schema.yaml. Lines are written in canonical form (sorted keys, no
spaces), and each carries "prev", the sha256 of the line before it in the
same file, so an edit to an old line breaks the chain and `verify` sees it.

This module only appends. It has no way to change or remove a record, and
it refuses to append to a ledger that fails `verify`.

  ledger.py append DIR RECORD.json [--catalogue DIR]
  ledger.py verify DIR
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import sys
from pathlib import Path

import catalogue
import schemalite

HERE = Path(__file__).resolve().parent
SCHEMA = HERE / "result-schema.yaml"
LEVELS = ["L0", "L1", "L2", "L3", "L4", "L5", "L6"]
FILE_RE = re.compile(r"^sha256-([0-9a-f]{64})\.jsonl$")
# Runs on real units must name a catalogue entry.
HARDWARE_RUNNERS = {"manual", "lab"}
EMULATOR_RUNNERS = {"qemu", "emulator"}


class LedgerError(Exception):
    pass


def _time(value: str) -> datetime.datetime:
    return datetime.datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")


def check_record(record, schema=None) -> list[str]:
    """Return the problems with one record."""
    schema = schemalite.load(SCHEMA) if schema is None else schema
    errors = schemalite.validate(record, schema)
    if errors:
        return errors

    try:
        if _time(record["started_at"]) > _time(record["finished_at"]):
            errors.append("$.finished_at: earlier than started_at")
    except ValueError as e:
        errors.append(f"$: bad time: {e}")

    if record["runner"] in EMULATOR_RUNNERS and record["substrate"] == "hardware":
        errors.append(f"$.substrate: a {record['runner']} run can't be hardware")
    if record["runner"] == "lab" and record["substrate"] != "hardware":
        errors.append("$.substrate: a lab run is on hardware")
    if (record["runner"] == "mock") != (record["substrate"] == "mock"):
        errors.append("$.substrate: runner and substrate are both mock or neither is")
    if record["runner"] == "mock":
        # A mock peer can answer a flasher. It boots nothing and prints no nonce.
        if record["target_level"] != "L0":
            errors.append("$.target_level: a mock run can aim no higher than L0")
        if record["nonce_seen_on"]:
            errors.append("$.nonce_seen_on: a mock run has no console to read a nonce from")

    levels = record["levels"]
    target = LEVELS.index(record["target_level"])

    # Detection levels build on each other: nothing passes above a failure.
    failed = None
    for name in LEVELS:
        if levels[name] == "fail" and failed is None:
            failed = name
        elif levels[name] == "pass" and failed is not None:
            errors.append(f"$.levels.{name}: passes above the failure at {failed}")
    for name in LEVELS[target + 1:]:
        if levels[name] != "skip":
            errors.append(f"$.levels.{name}: above the target {record['target_level']}, so must be skip")

    # L4 is the nonce check. Without it nothing above L4 proves which
    # deployment it ran on.
    if levels["L4"] == "pass" and not record["nonce_seen_on"]:
        errors.append("$.levels.L4: passes, but nonce_seen_on is empty")
    for name in ("L5", "L6"):
        if levels[name] == "pass" and levels["L4"] != "pass":
            errors.append(f"$.levels.{name}: passes, but L4 (nonce) did not")

    upto = [levels[n] for n in LEVELS[: target + 1]]
    if record["result"] == "pass" and ("fail" in upto or levels[record["target_level"]] != "pass"):
        errors.append("$.result: pass needs no failure up to the target and the target passed")
    if record["result"] == "fail" and "fail" not in upto:
        errors.append("$.result: fail needs a failed level up to the target")
    return errors


def canonical(record: dict) -> str:
    return json.dumps(record, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def _digest_line(line: str) -> str:
    return "sha256:" + hashlib.sha256(line.encode("utf-8")).hexdigest()


def file_for(directory, image_digest: str) -> Path:
    return Path(directory) / ("sha256-" + image_digest.split(":", 1)[1] + ".jsonl")


def verify(directory) -> tuple[list[str], list[dict]]:
    """Check every file in a ledger. Return (problems, records)."""
    directory = Path(directory)
    schema = schemalite.load(SCHEMA)
    problems, records, nonces = [], [], {}
    if not directory.exists():
        return problems, records
    for path in sorted(directory.iterdir()):
        m = FILE_RE.match(path.name)
        if not m:
            problems.append(f"{path}: not a ledger file (want sha256-<hex>.jsonl)")
            continue
        data = path.read_bytes().decode("utf-8")
        if data and not data.endswith("\n"):
            problems.append(f"{path}: last line is cut short")
        prev = None
        for n, line in enumerate(data.splitlines(), 1):
            where = f"{path}:{n}"
            try:
                record = json.loads(line)
            except json.JSONDecodeError as e:
                problems.append(f"{where}: {e}")
                prev = _digest_line(line)
                continue
            if not isinstance(record, dict) or line != canonical(record):
                problems.append(f"{where}: not in canonical form")
            else:
                for e in check_record(record, schema):
                    problems.append(f"{where}: {e}")
                if record.get("prev") != prev:
                    problems.append(f"{where}: prev does not match the line before; the file was edited")
                if record.get("image_digest") != "sha256:" + m.group(1):
                    problems.append(f"{where}: image_digest does not match the file name")
                nonce = record.get("nonce")
                if nonce in nonces:
                    problems.append(f"{where}: nonce already used at {nonces[nonce]}")
                nonces.setdefault(nonce, where)
                records.append(record)
            prev = _digest_line(line)
    return problems, records


def append(directory, record: dict, catalogue_dir=None) -> Path:
    """Validate a record and append it. Return the file it went to."""
    if "prev" in record:
        raise LedgerError("record must not set prev; the ledger sets it")
    errors = check_record(record)
    if errors:
        raise LedgerError("\n".join(errors))
    if catalogue_dir is not None and record["runner"] in HARDWARE_RUNNERS:
        try:
            entry = catalogue.get(catalogue_dir, record["device_id"])
        except catalogue.CatalogueError as e:
            raise LedgerError(str(e)) from None
        if entry["substrate"] != record["substrate"]:
            raise LedgerError(f"substrate {record['substrate']} does not match the catalogue's {entry['substrate']}")
    elif record["runner"] in HARDWARE_RUNNERS and catalogue_dir is None:
        raise LedgerError(f"a {record['runner']} run needs --catalogue to check device_id")

    problems, records = verify(directory)
    if problems:
        raise LedgerError("the ledger fails verify, so nothing was appended:\n" + "\n".join(problems))
    if any(r["nonce"] == record["nonce"] for r in records):
        raise LedgerError(f"nonce {record['nonce']} is already in the ledger; each run needs a new one")

    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    path = file_for(directory, record["image_digest"])
    lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    line = canonical({**record, "prev": _digest_line(lines[-1]) if lines else None})
    # Append mode only: the existing bytes are never rewritten.
    with open(path, "a", encoding="utf-8") as f:
        f.write(line + "\n")
        f.flush()
        os.fsync(f.fileno())
    return path


def counts_for_hardware_gate(record: dict) -> bool:
    """True if this record may count toward a hardware tag's publish gate.

    Emulator and mock runs use the same nonce and record format, but they
    never count: only a passing run on a physical unit does. Runs on the
    placeholder example entries never count either.
    """
    return (record.get("substrate") == "hardware"
            and not str(record.get("device_id", "")).startswith("example-")
            and record.get("runner") in HARDWARE_RUNNERS
            and record.get("result") == "pass")


def hardware_passes(directory, image_digest: str) -> list[dict]:
    """The records for one digest that count toward a hardware tag.

    Raises if the ledger fails verify, so a gate never reads a bad ledger.
    """
    problems, records = verify(directory)
    if problems:
        raise LedgerError("the ledger fails verify:\n" + "\n".join(problems))
    return [r for r in records
            if r["image_digest"] == image_digest and counts_for_hardware_gate(r)]


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("append", help="validate a record and append it")
    a.add_argument("directory")
    a.add_argument("record", help="a JSON file holding one record, or - for stdin")
    a.add_argument("--catalogue", help="catalogue directory, needed for manual and lab runs")
    v = sub.add_parser("verify", help="check every record and the hash chain")
    v.add_argument("directory")
    args = parser.parse_args(argv)

    if args.cmd == "verify":
        problems, records = verify(args.directory)
        for p in problems:
            print(p, file=sys.stderr)
        if not problems:
            print(f"{len(records)} records OK in {args.directory}")
        return 1 if problems else 0

    text = sys.stdin.read() if args.record == "-" else Path(args.record).read_text(encoding="utf-8")
    try:
        path = append(args.directory, json.loads(text), args.catalogue)
    except (LedgerError, json.JSONDecodeError) as e:
        print(e, file=sys.stderr)
        return 1
    print(f"appended to {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
