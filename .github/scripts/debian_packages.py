#!/usr/bin/env python3
"""Check Debian has the bootc stack for every arch the Debian base lists.

A Debian-lane image needs ostree, composefs, systemd-boot-efi and dracut
(debian/build.sh, bootc install --composefs-backend --bootloader systemd).
This reads [bases.debian] in images.toml and, for each arch in its arches,
looks the packages up in the archive's Packages index for that suite and
arch. An arch added to images.toml that lacks one fails here, in seconds,
before any image builds. build.yml's "Check the Debian bootc stack" job
runs it; nothing is installed.

Usage: debian_packages.py [--mirror URL] [--index-dir DIR] [images.toml]
  --mirror     Debian mirror (default https://deb.debian.org/debian)
  --index-dir  read Packages-<debian arch> files from here instead (tests)
"""

import argparse
import lzma
import sys
import time
import tomllib
import urllib.request
from pathlib import Path

from matrix import DEBIAN_ARCH

REQUIRED = ("ostree", "composefs", "systemd-boot-efi", "dracut")
MIRROR = "https://deb.debian.org/debian"


def parse(text: str) -> dict:
    """{package: (version, architecture)} from a Packages index."""
    found = {}
    for stanza in text.split("\n\n"):
        fields = {}
        for line in stanza.splitlines():
            if line[:1] in (" ", "\t") or ":" not in line:
                continue
            key, _, value = line.partition(":")
            fields[key] = value.strip()
        if "Package" in fields:
            found.setdefault(fields["Package"], (fields.get("Version", "?"), fields.get("Architecture", "?")))
    return found


def missing(index: dict, arch: str, packages=REQUIRED) -> list:
    """The packages not built for arch (or for all) in index."""
    return [p for p in packages if p not in index or index[p][1] not in (arch, "all")]


def fetch(url: str) -> str:
    for attempt in range(4):
        try:
            with urllib.request.urlopen(url, timeout=120) as r:
                return lzma.decompress(r.read()).decode()
        except OSError as e:
            if attempt == 3:
                raise
            print(f"{url}: {e}; retrying", file=sys.stderr)
            time.sleep(10 * (attempt + 1))
    raise AssertionError("unreachable")


def check(path: str, read) -> bool:
    """Print what each arch has; True when every arch has every package."""
    base = tomllib.loads(Path(path).read_text()).get("bases", {}).get("debian")
    if base is None:
        print("No [bases.debian] in images.toml: nothing to check")
        return True
    release = base["release"]
    ok = True
    for arch in base["arches"]:
        deb = DEBIAN_ARCH.get(arch)
        if deb is None:
            print(f"::error::{arch} has no Debian name in matrix.py's DEBIAN_ARCH")
            ok = False
            continue
        index = parse(read(release, deb))
        gaps = missing(index, deb)
        for p in REQUIRED:
            if p in gaps:
                print(f"::error::{p} is not built for {deb} in Debian {release}")
            else:
                print(f"{arch} ({deb}): {p} {index[p][0]} [{index[p][1]}]")
        ok = ok and not gaps
    return ok


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mirror", default=MIRROR)
    ap.add_argument("--index-dir")
    ap.add_argument("path", nargs="?", default="images.toml")
    a = ap.parse_args()
    if a.index_dir:
        def read(release, deb):
            return (Path(a.index_dir) / f"Packages-{deb}").read_text()
    else:
        def read(release, deb):
            return fetch(f"{a.mirror}/dists/{release}/main/binary-{deb}/Packages.xz")
    return 0 if check(a.path, read) else 1


if __name__ == "__main__":
    sys.exit(main())
