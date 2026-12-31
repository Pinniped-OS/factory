#!/usr/bin/env python3
"""Tell chunkah which files belong together, where it can't tell by itself.

  layer_components.py <image root>

chunkah (rechunk.sh) groups files by package, but reads only the RPM and
pacman databases. On a Debian image it would put everything smaller than 1 MB
into one layer that changes every day. It also takes groups from a
user.component extended attribute, so this sets one on every file dpkg
installed, named after the source package, as chunkah does for RPMs.

Only files that are still as their package shipped them are marked. A file the
build changed, a conffile say, carries the time of the build, and would make
its package's layer different every day. Those stay in chunkah's own layer for
what no package owns, together with links and directories, which can't carry
the attribute (links) or belong to many packages (directories).

Byte-compiled Python files are written at install time, by no package. They
get a group of their own per source package, and their module's time in place
of the build's.

On every image, the files that name the build's version get a group of their
own, so that a day with no package updates doesn't change the layer of
whichever packages they would otherwise share one with.
"""

import hashlib
import os
import re
import stat
import sys
from pathlib import Path

ATTR = "user.component"
# How often a group changes, for chunkah's packing: a different figure from
# every other group's keeps the version files in a layer apart.
INTERVAL = "user.update-interval"
VERSION_FILES = ("/usr/lib/os-release", "/usr/share/pinniped-os/image-info.json")
PYC = re.compile(r"^(?P<dir>.*)/__pycache__/(?P<module>[^/]+)\.cpython-[^/]+\.pyc$")


class Root:
    """Paths as dpkg records them, on an image that isn't running.

    dpkg still lists /bin/sh or /lib/x for files that merged-/usr keeps under
    /usr, so directory links have to be followed, inside the image."""

    def __init__(self, root: str):
        self.root = root.rstrip("/")
        self.cache = {"/": "/"}

    def directory(self, path: str, depth: int = 0) -> str:
        if path in self.cache:
            return self.cache[path]
        if depth > 40:
            raise OSError(f"too many links in {path}")
        parent, name = os.path.split(path)
        parent = self.directory(parent, depth)
        real = os.path.join(parent, name)
        try:
            target = os.readlink(self.root + real)
        except OSError:
            pass
        else:
            real = self.directory(os.path.normpath(os.path.join(parent, target)), depth + 1)
        self.cache[path] = real
        return real

    def file(self, path: str) -> str:
        parent, name = os.path.split(path)
        return os.path.join(self.directory(parent), name)


def packages(status: str):
    """(package, architecture, source, {conffile: md5}) for each installed package."""
    for stanza in status.split("\n\n"):
        fields, key = {}, None
        for line in stanza.splitlines():
            if line[:1] in (" ", "\t"):
                fields[key] += "\n" + line.strip()
            else:
                key, _, value = line.partition(":")
                fields[key] = value.strip()
        if not fields.get("Status", "").endswith(" installed"):
            continue
        name = fields["Package"]
        conffiles = {}
        for line in fields.get("Conffiles", "").splitlines():
            words = line.split()
            if len(words) >= 2 and words[0].startswith("/"):
                conffiles[words[0]] = words[1]
        # "Source: glibc (2.42-1)" when the versions differ, absent when the
        # source has the package's own name.
        source = fields.get("Source", name).split()[0]
        yield name, fields.get("Architecture", ""), source, conffiles


def shipped(root: Root) -> dict[str, tuple[str, str]]:
    """{path in the image: (source package, md5 of the file as shipped)}"""
    dpkg = Path(root.root + "/var/lib/dpkg")
    found = {}
    for name, arch, source, conffiles in sorted(packages((dpkg / "status").read_text())):
        sums = dict(conffiles)
        for stem in (f"{name}:{arch}", name):
            listed = dpkg / "info" / f"{stem}.md5sums"
            if listed.is_file():
                for line in listed.read_text().splitlines():
                    md5, _, path = line.partition("  ")
                    sums["/" + path] = md5
                break
        for path, md5 in sums.items():
            found.setdefault(root.file(path), (source, md5))
    return found


def md5sum(path: str) -> str:
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "md5").hexdigest()


def mark(root_path: str) -> dict[str, int]:
    root = Root(root_path)
    counts = {"marked": 0, "changed": 0, "bytecode": 0, "version": 0}
    for path in VERSION_FILES:
        real = root.root + path
        if os.path.isfile(real) and not os.path.islink(real):
            os.setxattr(real, ATTR, b"pinniped-version")
            os.setxattr(real, INTERVAL, b"daily")
            counts["version"] += 1
    if not Path(root.root + "/var/lib/dpkg/status").is_file():
        return counts
    owners = shipped(root)
    for path, (source, md5) in owners.items():
        if path in VERSION_FILES:
            continue
        real = root.root + path
        try:
            info = os.lstat(real)
        except FileNotFoundError:
            continue
        if not stat.S_ISREG(info.st_mode):
            continue
        if md5sum(real) != md5:
            counts["changed"] += 1
            continue
        os.setxattr(real, ATTR, f"deb-{source}".encode())
        counts["marked"] += 1
    for top, dirs, files in os.walk(root.root + "/usr"):
        dirs.sort()
        if os.path.basename(top) != "__pycache__":
            continue
        for name in files:
            real = os.path.join(top, name)
            path = real[len(root.root):]
            m = PYC.match(path)
            module = f"{m['dir']}/{m['module']}.py" if m else None
            if path in owners or module not in owners or not os.path.isfile(root.root + module):
                continue
            os.setxattr(real, ATTR, f"pyc-{owners[module][0]}".encode())
            when = os.stat(root.root + module).st_mtime
            os.utime(real, (when, when))
            counts["bytecode"] += 1
    return counts


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    done = mark(sys.argv[1])
    print(f"{done['marked']} files marked with their Debian package, "
          f"{done['changed']} left out because the build changed them, "
          f"{done['bytecode']} byte-compiled Python files, "
          f"{done['version']} that name the version")
