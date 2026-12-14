"""The partitions no Pinniped tool may ever write.

The flash wrapper (flash.py), the flash script lint (flash_lint.py) and the
catalogue check (catalogue.py) all import this file, so they can't drift.

These are the Qualcomm boot firmware, TrustZone and modem calibration
partitions. A bad write to any of them can leave a phone unbootable even in
fastboot, or lose its IMEI and radio calibration for good. A write to a
whole LUN or to the partition table (GPT) can do the same to every
partition at once.
"""

import fnmatch
import re

# Always refused, on every device. A device's own catalogue entry can add
# names to this list but never remove one.
FORBIDDEN = (
    "xbl*",
    "abl",
    "tz",
    "persist",
    "modemst*",
    "fsg",
    "fsc",
)

# Writes that cover a whole LUN or the partition table. fastboot names the
# GPT of UFS LUN n "partition:n"; Qualcomm's rawprogram XML calls it
# PrimaryGPT and BackupGPT.
WHOLE_LUN = (
    "partition",
    "partition:*",
    "gpt*",
    "primarygpt",
    "backupgpt",
    "lun*",
)

# A partition name we can check. Anything else (a shell variable, a
# command substitution, a glob) can't be resolved and is refused.
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:-]*$")

# A/B slot suffixes. "abl_a" is still "abl".
SLOT_RE = re.compile(r"_(a|b)$")


def base_name(name: str) -> str:
    """Lower-case the name and drop an A/B slot suffix."""
    return SLOT_RE.sub("", name.strip().lower())


def _matches(name: str, patterns) -> str | None:
    """Return the first pattern the name or its base name matches."""
    raw = name.strip().lower()
    base = base_name(name)
    for pattern in patterns:
        pattern = pattern.lower()
        if fnmatch.fnmatchcase(raw, pattern) or fnmatch.fnmatchcase(base, pattern):
            return pattern
    return None


def refusal(name: str, extra_forbidden=()) -> str | None:
    """Why this partition may never be written, or None if it may be.

    None only means the name is not forbidden. The wrapper still needs the
    device's allowlist to say yes.
    """
    if not NAME_RE.match(name or ""):
        return f"can't resolve partition name {name!r}"
    hit = _matches(name, WHOLE_LUN)
    if hit:
        return f"{name!r} is a whole-LUN or partition table write ({hit})"
    hit = _matches(name, FORBIDDEN)
    if hit:
        return f"{name!r} is on the global forbidden list ({hit})"
    hit = _matches(name, extra_forbidden)
    if hit:
        return f"{name!r} is forbidden for this device ({hit})"
    return None


def allowed(name: str, allowlist) -> bool:
    """True if the name, or its base name, is on the device's allowlist."""
    return _matches(name, allowlist) is not None


# Whole disks as Linux names them: /dev/sda, /dev/mmcblk0, /dev/nvme0n1,
# /dev/vda. A partition has a number (sda1) or a pN suffix (mmcblk0p3,
# nvme0n1p2). Any other /dev path, apart from the harmless character
# devices, is refused as unresolvable.
WHOLE_DISK_RE = re.compile(
    r"^/dev/(?:(?:sd|vd|hd|xvd)[a-z]+|mmcblk\d+|nvme\d+n\d+|disk/by-(?:id|path)/[^/]*?)$"
)
PART_DEV_RE = re.compile(
    r"^/dev/(?:(?:sd|vd|hd|xvd)[a-z]+\d+|mmcblk\d+p\d+|nvme\d+n\d+p\d+)$"
)
HARMLESS_DEV_RE = re.compile(r"^/dev/(?:null|zero|full|stdout|stderr|tty|fd/\d+)$")
PARTLABEL_RE = re.compile(r"^/dev/(?:disk/by-partlabel|block/by-name|block/bootdevice/by-name)/(.+)$")


def device_target_refusal(path: str) -> str | None:
    """Why a raw block device write target is unsafe, or None.

    Used by the lint for dd and bmaptool. A by-partlabel path is checked
    like a fastboot partition name. A bare whole disk is refused. A
    numbered partition (/dev/sda3) is refused too, since its name can't be
    checked from the script.
    """
    if not path.startswith("/dev/"):
        return None  # a file, not a device
    if HARMLESS_DEV_RE.match(path):
        return None
    m = PARTLABEL_RE.match(path)
    if m:
        return refusal(m.group(1))
    if path.startswith("/dev/disk/by-id/") or path.startswith("/dev/disk/by-path/"):
        if re.search(r"-part\d+$", path):
            return f"{path} is a partition whose name can't be checked from here"
        return f"{path} is a whole disk"
    if WHOLE_DISK_RE.match(path):
        return f"{path} is a whole disk"
    if PART_DEV_RE.match(path):
        return f"{path} is a partition whose name can't be checked from here"
    return f"can't resolve block device {path!r}"
