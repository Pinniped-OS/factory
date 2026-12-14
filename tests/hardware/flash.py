#!/usr/bin/env python3
"""A guard in front of fastboot and qdl.

  flash.py --catalogue DIR --device ID [--execute] -- fastboot [options] COMMAND ...
  flash.py --catalogue DIR --device ID [--execute] -- qdl [options] PROGRAMMER XML...

It checks the command against the device's catalogue entry and prints what
it would run. That is all it does unless --execute is given. With
--execute it still refuses unless:

- the device is not an example and not on hold,
- its backups are verified and its account locks were checked and cleared,
- every partition the command writes is on the device's allowlist and on
  no forbidden list (partitions.py, plus the device's own), and
- a person at a terminal types the device id to confirm.

Nothing here is meant to run unattended. See docs/hardware-testing.md.
"""

import argparse
import shlex
import subprocess
import sys
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from pathlib import Path

import catalogue
import partitions


class Refused(Exception):
    pass


@dataclass
class Plan:
    tool: str
    argv: list[str]
    writes: list[str] = field(default_factory=list)


# fastboot options that take a value, and flags that don't.
FASTBOOT_VALUE_OPTS = {
    "-s", "-S", "--slot", "-i", "-b", "-n", "--cmdline", "--base",
    "--kernel-offset", "--ramdisk-offset", "--tags-offset", "--dtb",
    "--dtb-offset", "--header-version", "--os-version", "--os-patch-level",
    "--page-size",
}
FASTBOOT_FLAGS = {
    "-w", "-u", "-v", "--verbose", "--skip-secondary", "--skip-reboot",
    "--disable-verity", "--disable-verification", "--force", "--unbuffered",
}
# Commands that write nothing to storage.
FASTBOOT_READ_ONLY = {
    "devices": (0, 1), "getvar": (1, 1), "boot": (1, 3), "reboot": (0, 1),
    "reboot-bootloader": (0, 0), "continue": (0, 0), "fetch": (2, 2),
}
# Commands that write one named partition: (min args, max args).
FASTBOOT_WRITES = {"flash": (1, 2), "erase": (1, 1), "format": (1, 1)}


def plan_fastboot(args: list[str]) -> Plan:
    """Parse one fastboot call and list the partitions it writes."""
    writes: list[str] = []
    i = 0
    while i < len(args) and args[i].startswith("-"):
        opt = args[i]
        name = opt.split("=", 1)[0]
        if opt == "-w":
            # -w erases userdata and cache (and metadata on newer devices).
            writes += ["userdata", "cache", "metadata"]
        elif opt.startswith("--set-active"):
            raise Refused("--set-active changes the boot slot; do that by hand")
        elif name in FASTBOOT_VALUE_OPTS:
            if "=" not in opt:
                i += 1
                if i >= len(args):
                    raise Refused(f"{opt} needs a value")
        elif opt not in FASTBOOT_FLAGS:
            raise Refused(f"unknown fastboot option {opt}")
        i += 1
    if i >= len(args):
        raise Refused("no fastboot command")
    command, rest = args[i], args[i + 1:]
    verb = command.split(":", 1)[0]  # flash:raw, format:ext4

    if verb in ("flashing", "oem"):
        raise Refused(f"fastboot {verb} is never automated (unlocks and vendor commands stay manual)")
    if verb in ("flashall", "update"):
        raise Refused(f"fastboot {verb} writes partitions it doesn't name")
    if verb in FASTBOOT_READ_ONLY and verb == command:
        low, high = FASTBOOT_READ_ONLY[verb]
    elif verb in FASTBOOT_WRITES:
        low, high = FASTBOOT_WRITES[verb]
    else:
        raise Refused(f"fastboot {command} is not a command this wrapper knows")
    if not low <= len(rest) <= high:
        raise Refused(f"fastboot {command} takes {low} to {high} arguments; give one command per call")
    if verb in FASTBOOT_WRITES:
        writes.append(rest[0])
    return Plan("fastboot", ["fastboot", *args], writes)


QDL_VALUE_OPTS = {"--storage", "--serial", "--include", "-s", "-S", "-i"}
QDL_FLAGS = {"--debug", "-d"}
GPT_LABELS = {"primarygpt", "backupgpt"}


def _qdl_xml_writes(path: Path) -> list[str]:
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError) as e:
        raise Refused(f"can't read {path}: {e}") from None
    writes = []
    for el in root:
        tag = el.tag.lower()
        if tag == "patch":
            raise Refused(f"{path}: patch entries rewrite the partition table")
        if tag in ("program", "erase"):
            label = (el.get("label") or "").strip()
            if not label:
                raise Refused(f"{path}: a {tag} entry with no label could cover a whole LUN")
            if el.get("start_sector", "").strip() == "0" or label.lower() in GPT_LABELS:
                raise Refused(f"{path}: {label} starts at sector 0, a whole-LUN or GPT write")
            writes.append(label)
        elif tag != "read":
            raise Refused(f"{path}: <{el.tag}> is not an entry this wrapper knows (provisioning stays manual)")
    return writes


def plan_qdl(args: list[str]) -> Plan:
    """Parse one qdl call and list the partitions its XML files write."""
    positional = []
    i = 0
    while i < len(args):
        a = args[i]
        if a.startswith("-"):
            name = a.split("=", 1)[0]
            if name in QDL_VALUE_OPTS:
                if "=" not in a:
                    i += 1
                    if i >= len(args):
                        raise Refused(f"{a} needs a value")
            elif a not in QDL_FLAGS:
                raise Refused(f"unknown or refused qdl option {a}")
        else:
            positional.append(a)
        i += 1
    if len(positional) < 2:
        raise Refused("qdl needs a programmer and at least one XML file")
    writes = []
    for xml in positional[1:]:
        writes += _qdl_xml_writes(Path(xml))
    return Plan("qdl", ["qdl", *args], writes)


def plan(command: list[str]) -> Plan:
    if not command:
        raise Refused("no command given")
    tool = Path(command[0]).name
    if tool == "fastboot":
        return plan_fastboot(command[1:])
    if tool == "qdl":
        return plan_qdl(command[1:])
    raise Refused(f"{command[0]}: only fastboot and qdl are wrapped")


def check_partitions(p: Plan, device: dict) -> list[str]:
    """Return why any write in the plan is refused."""
    problems = []
    extra = device["forbidden_partitions"]
    allow = device["flash"]["allowed_partitions"]
    for part in p.writes:
        why = partitions.refusal(part, extra)
        if why:
            problems.append(why)
        elif not partitions.allowed(part, allow):
            problems.append(f"{part!r} is not on {device['id']}'s allowlist")
    return problems


def check_device(p: Plan, device: dict) -> list[str]:
    """Return why the device isn't ready for this tool at all."""
    problems = []
    if device["flash"]["tool"] != p.tool:
        problems.append(f"{device['id']} is flashed with {device['flash']['tool']}, not {p.tool}")
    return problems


def check_execute(device: dict, writes: bool) -> list[str]:
    """Return why the command may not run on this device now.

    An example or a held unit runs nothing. A write also needs verified
    backups and cleared account locks.
    """
    problems = []
    if device["example"]:
        problems.append(f"{device['id']} is an example entry")
    if device["hold"]:
        problems.append(f"{device['id']} is on hold: {device.get('hold_reason', 'no reason given')}")
    if not writes:
        return problems
    if not device["backups_verified"]["verified"]:
        problems.append(f"{device['id']}'s backups are not verified")
    locks = device["account_locks"]
    if not locks["checked"]:
        problems.append(f"{device['id']}'s account locks were not checked")
    elif locks["locks"]:
        problems.append(f"{device['id']} still has account locks: {', '.join(locks['locks'])}")
    return problems


def _refuse_runner(cmd):
    raise AssertionError("no runner given")


def _tty_confirm(device_id: str) -> bool:
    if not sys.stdin.isatty():
        return False
    return input(f"Type {device_id} to run this: ").strip() == device_id


def run(device: dict, command: list[str], execute: bool = False,
        runner=_refuse_runner, confirm=_tty_confirm, out=None) -> int:
    """Check and print a command; run it only when everything allows it."""
    out = sys.stdout if out is None else out
    try:
        p = plan(command)
    except Refused as e:
        print(f"refused: {e}", file=out)
        return 2
    problems = check_device(p, device) + check_partitions(p, device)
    print(f"device:  {device['id']}", file=out)
    print(f"writes:  {', '.join(p.writes) if p.writes else 'nothing'}", file=out)
    print(f"command: {shlex.join(p.argv)}", file=out)
    for why in problems:
        print(f"refused: {why}", file=out)
    if problems:
        return 2
    if not execute:
        print("dry run: nothing was run (add --execute to run it)", file=out)
        return 0
    blockers = check_execute(device, bool(p.writes))
    for why in blockers:
        print(f"refused: {why}", file=out)
    if blockers:
        return 2
    if not confirm(device["id"]):
        print("refused: not confirmed at a terminal", file=out)
        return 2
    runner(p.argv)
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--catalogue", required=True, help="catalogue directory")
    parser.add_argument("--device", required=True, help="device id in the catalogue")
    parser.add_argument("--execute", action="store_true",
                        help="run the command if every check passes (default: print only)")
    parser.add_argument("command", nargs=argparse.REMAINDER,
                        help="the fastboot or qdl command, after --")
    args = parser.parse_args(argv)
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    try:
        device = catalogue.get(args.catalogue, args.device)
    except catalogue.CatalogueError as e:
        print(e, file=sys.stderr)
        return 1
    return run(device, command, args.execute,
               runner=lambda cmd: subprocess.run(cmd, check=True))


if __name__ == "__main__":
    sys.exit(main())
