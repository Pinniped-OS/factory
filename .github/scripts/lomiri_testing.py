#!/usr/bin/env python3
"""Say whether Weddell's Debian snapshot can move forward (factory#179).

Weddell is pinned to a snapshot.debian.org date from before Debian's
scheduled removal of Lomiri from forky (testing). A frozen snapshot gets no
security updates, so someone has to notice when it can be moved. Two files
are read, because a package leaves the removal list both when it is safe
again and when it has been removed:

- forky's package index: does testing carry lomiri at all?
- UDD's autoremovals.yaml: is it scheduled to go?

Fails, so that the scheduled run is noticed, only when testing carries
lomiri, no removal is scheduled and the pin is older than MAX_AGE days; or
when a file can't be read as expected.
"""

import datetime
import lzma
import re
import sys
import tomllib
import urllib.request

PACKAGE = "lomiri"
MAX_AGE = 30
PACKAGES = "https://deb.debian.org/debian/dists/forky/main/binary-amd64/Packages.xz"
AUTOREMOVALS = "https://udd.debian.org/cgi-bin/autoremovals.yaml.cgi"


def testing_version(index):
    """The version of lomiri in a Packages index, or None."""
    if "\nPackage: " not in "\n" + index:
        raise ValueError("the package index lists no packages")
    for stanza in index.split("\n\n"):
        fields = dict(line.split(": ", 1) for line in stanza.splitlines()
                      if ": " in line and not line.startswith(" "))
        if fields.get("Package") == PACKAGE:
            return fields["Version"]
    return None


def removal_date(autoremovals):
    """The day lomiri is scheduled to leave testing, or None."""
    if not re.search(r"^\s+removal_date:", autoremovals, re.M):
        raise ValueError("the autoremoval list has no removal dates")
    entry = re.search(rf"^{PACKAGE}:[ \t]*\n((?:[ \t-].*(?:\n|\Z))+)", autoremovals, re.M)
    if not entry:
        return None
    date = re.search(r"^\s+removal_date:\s*['\"]?(\d{4}-\d\d-\d\d)", entry.group(1), re.M)
    if not date:
        raise ValueError(f"the autoremoval entry for {PACKAGE} has no date")
    return date.group(1)


def verdict(version, removal, snapshot, today):
    """(whether the pin should move, what to say)."""
    pinned = datetime.datetime.strptime(snapshot, "%Y%m%dT%H%M%SZ").date()
    age = (today - pinned).days
    if version is None:
        return False, f"forky doesn't carry {PACKAGE}. Keep the snapshot {snapshot}."
    if removal:
        return False, (f"{PACKAGE} {version} is scheduled to leave forky on {removal}. "
                       f"Keep the snapshot {snapshot}.")
    if age <= MAX_AGE:
        return False, f"{PACKAGE} {version} is safe in forky, and the snapshot is {age} days old."
    return True, (f"{PACKAGE} {version} is in forky with no removal scheduled, and the snapshot "
                  f"{snapshot} is {age} days old. Move apt_snapshot forward in images.toml, for "
                  f"security updates.")


def snapshots(path="images.toml"):
    """The apt_snapshot dates of Weddell's images."""
    with open(path, "rb") as f:
        images = tomllib.load(f)["images"]
    return sorted({i["apt_snapshot"] for key, i in images.items()
                   if i.get("repo", key) == "weddell" and "apt_snapshot" in i})


def fetch(url):
    with urllib.request.urlopen(url, timeout=60) as response:
        return response.read()


def main():
    pins = snapshots()
    if not pins:
        print("Weddell isn't pinned to a snapshot.")
        return 0
    version = testing_version(lzma.decompress(fetch(PACKAGES)).decode())
    removal = removal_date(fetch(AUTOREMOVALS).decode())
    today = datetime.datetime.now(datetime.timezone.utc).date()
    move, text = verdict(version, removal, pins[0], today)
    print(f"::{'error' if move else 'notice'}::{text}")
    return 1 if move else 0


if __name__ == "__main__":
    sys.exit(main())
