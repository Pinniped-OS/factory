#!/usr/bin/env python3
"""Turn images.toml into GitHub Actions matrices.

Prints four lines for $GITHUB_OUTPUT:
  build=<JSON>   one entry per image and architecture, default base (Fedora)
  merge=<JSON>   one entry per image, for the multi-arch manifest step
  debian=<JSON>  one entry per image and architecture on the Debian base
  debian_merge=<JSON>  one entry per published bootable Debian image

Entries on the default base resolve as they always have, so the first two
lines don't change when a Debian entry is added (test_matrix.py checks that
against a snapshot). Debian entries ([bases.debian], base = "debian") go to
their own line and their own job in build.yml: the Fedora jobs (rechunk,
SBOM, publish, the VM gates) never see them. A bootable Debian image with
`publish = true` is pushed by its own job once it has booted, and tagged and
signed by build.yml's publish-debian job (the debian_merge line). Monk is the
exception: arm32-spike.yml publishes monk:forky for armhf, and a second
publisher of the same tag would overwrite it (factory#147).

Each [images.<id>] entry is one tag. `repo` names the registry repository
and the build_files/ directory (default: the id). `platform` adds a platform
overlay: build_files/platforms/<platform>/ runs after the image's own layer,
and the tag gets a suffix, so [images.monk-droidc] with repo = "monk" and
platform = "droidc" publishes monk:45-droidc. tags.py names every tag
(docs/tags.md): the release tag, the dated tag and the base alias
(monk:fedora-droidc).

`publish = false` keeps an entry in CI (built, linted and checked on every
pull request) without pushing it to the registry or the catalog, for images
that haven't booted on their hardware yet.
"""

import json
import re
import sys
import tomllib
from pathlib import Path

import images
import tags

# Architecture name (Fedora's) -> container platform and native runner.
ARCHES = {
    "x86_64": {"platform": "linux/amd64", "runner": "ubuntu-24.04"},
    "aarch64": {"platform": "linux/arm64", "runner": "ubuntu-24.04-arm"},
    # 32-bit ARM (Debian armhf), emulated on x86_64: GitHub has no native
    # AArch32 runners.
    "armv7": {"platform": "linux/arm/v7", "runner": "ubuntu-24.04"},
}

# Which architectures each base builds at all.
BASE_ARCHES = {
    "fedora": {"x86_64", "aarch64"},
    "debian": {"x86_64", "aarch64", "armv7"},
}

# The Debian name of each architecture, for apt and the QEMU gate.
DEBIAN_ARCH = {"x86_64": "amd64", "aarch64": "arm64", "armv7": "armhf"}

# snapshot.debian.org's timestamp form, for apt_snapshot.
APT_SNAPSHOT = re.compile(r"[0-9]{8}T[0-9]{6}Z")

# A process name, for desktop. It ends up in a shell command in the VM.
PROCESS = re.compile(r"[A-Za-z0-9._-]+")

# What tests/droidc-gate.sh checks for each droidc overlay.
SESSIONS = {"none", "screencast", "wayland"}


def main(path: str = "images.toml") -> None:
    data = tomllib.loads(Path(path).read_text())
    build, merge, debian, debian_merge = [], [], [], []
    seen = set()

    try:
        resolved = list(images.entries(data))
    except images.ConfigError as e:
        sys.exit(str(e))
    for name, base_cfg in data.get("bases", {}).items():
        unknown = set(base_cfg["arches"]) - BASE_ARCHES.get(name, set())
        if unknown:
            sys.exit(f"[bases.{name}]: {name} doesn't build {sorted(unknown)}")

    for name, cfg in resolved:
        arches = cfg["arches"]
        unknown = set(arches) - ARCHES.keys()
        if unknown:
            sys.exit(f"{name}: unknown arch {sorted(unknown)}; known: {sorted(ARCHES)}")
        unsupported = set(arches) - BASE_ARCHES.get(cfg["base"], set())
        if unsupported:
            sys.exit(f"{name}: {cfg['base']} doesn't build {sorted(unsupported)}")
        repo = cfg.get("repo", name)
        # "overlay" in the matrix: "platform" is already the container platform.
        overlay = cfg.get("platform", "")
        release = str(cfg["release"])
        base = cfg["base"]
        try:
            tag = tags.release_tag(base, release, overlay)
            alias = tags.alias_tag(base, release, overlay)
        except tags.TagError as e:
            sys.exit(f"{name}: {e}")
        common = {
            "id": name,
            "image": repo,
            "overlay": overlay,
            "tag": tag,
            # Floating tag for the current release of this base (tags.py).
            "alias": alias,
            "base": base,
            "pretty_name": cfg.get("pretty_name", repo.capitalize()),
            "description": cfg.get("description", ""),
            "base_image": cfg["base_mirror"] if cfg.get("base_digest") and cfg.get("base_mirror") else cfg["base_image"],
            "release": release,
            # Passed as BASE_DIGEST, which the Containerfile appends to the tag.
            "base_digest": f"@{cfg['base_digest']}" if cfg.get("base_digest") else "",
            "registry": cfg["registry"],
            # droidc overlays: the session tests/droidc-gate.sh must start.
            "session": cfg.get("session", ""),
            "session_compat": cfg.get("session_compat", "none"),
            "publish": cfg.get("publish", True),
        }
        if not isinstance(common["publish"], bool):
            sys.exit(f"{name}: publish must be true or false")
        # Additive, like experimental: only images that install from
        # Pinniped-OS/packages' repository (docs/packages.md) carry it, as
        # the Containerfile's PINNIPED_PACKAGES_USE. The workflow passes
        # "none" for the rest.
        packages = cfg.get("packages", False)
        if not isinstance(packages, bool):
            sys.exit(f"{name}: packages must be true or false")
        if packages:
            if not images.is_default_base(data, cfg):
                sys.exit(f"{name}: packages is for the Fedora base only")
            common["packages"] = "repo"
        # Additive too: what the VM boot test must find running once it has
        # logged a user in (tests/vm/boot.sh). Only the rows that boot and
        # have a login screen can have it.
        desktop = cfg.get("desktop", [])
        if not isinstance(desktop, list) or not all(isinstance(p, str) and PROCESS.fullmatch(p) for p in desktop):
            sys.exit(f"{name}: desktop must be a list of process names")
        if desktop:
            if overlay or not images.is_default_base(data, cfg):
                sys.exit(f"{name}: desktop is for bootable images on the Fedora base only")
            common["desktop"] = " ".join(desktop)
        for t in (tag, alias):
            if (repo, t) in seen:
                sys.exit(f"{name}: {repo}:{t} is already built by another entry")
            seen.add((repo, t))
        if overlay and not Path(f"build_files/platforms/{overlay}").is_dir():
            sys.exit(f"{name}: no build_files/platforms/{overlay}/ directory")
        if overlay == "droidc" and common["session"] not in SESSIONS:
            sys.exit(f"{name}: session must be one of {sorted(SESSIONS)} for a droidc overlay")
        if overlay != "droidc" and common["session"]:
            sys.exit(f"{name}: session only applies to droidc overlays")
        if common["session_compat"] not in {"none", "phosh"}:
            sys.exit(f"{name}: unknown session_compat {common['session_compat']!r}")
        if common["session_compat"] == "phosh" and (overlay != "droidc" or repo != "hooded" or common["session"] != "wayland"):
            sys.exit(f"{name}: phosh session compatibility requires hooded-droidc with a wayland session")
        if images.is_default_base(data, cfg):
            if "apt_snapshot" in cfg:
                sys.exit(f"{name}: apt_snapshot is for the Debian base only")
            for arch in arches:
                build.append({**common, "arch": arch, **ARCHES[arch]})
            if common["publish"]:
                merge.append({**common, "arches": " ".join(arches)})
            continue

        if cfg["base"] != "debian":
            sys.exit(f"{name}: build.yml has no job for base {cfg['base']!r}")
        if overlay not in {"", "droidc"}:
            sys.exit(f"{name}: the Debian lane has no {overlay} overlay")
        # The lane's shared parts are Monk; every other image adds its own.
        if repo != "monk" and not Path(f"build_files/{repo}/install.sh").is_file():
            sys.exit(f"{name}: no build_files/{repo}/install.sh for the Debian lane")
        if common["publish"] and not overlay and repo == "monk":
            sys.exit(f"{name}: build.yml doesn't publish monk on Debian yet "
                     "(arm32-spike.yml publishes monk:forky); set publish = false")
        if not cfg.get("containerfile"):
            sys.exit(f"{name}: [bases.{cfg['base']}] has no containerfile")
        if not Path(cfg["containerfile"]).is_file():
            sys.exit(f"{name}: no {cfg['containerfile']}")
        # Optional: install from one snapshot.debian.org date instead of the
        # live suite (debian/build.sh), for an image that must not follow a
        # package out of testing (factory#179).
        apt_snapshot = cfg.get("apt_snapshot", "")
        if apt_snapshot and not APT_SNAPSHOT.fullmatch(str(apt_snapshot)):
            sys.exit(f"{name}: apt_snapshot must look like 20261203T000000Z")
        # A droidc image never boots: it goes with the other -droidc rows, to
        # the same gate, signing and publishing, from Debian's Containerfile.
        if overlay == "droidc":
            for arch in arches:
                # 32-bit ARM runs natively on GitHub's arm64 runners (their
                # CPUs still run AArch32 programs), so armv7 builds and the
                # gate's guest need no emulation there (factory#397).
                runner = {"runner": ARCHES["aarch64"]["runner"]} if arch == "armv7" else {}
                build.append({**common, "arch": arch, **ARCHES[arch], **runner,
                              "containerfile": cfg["containerfile"], "apt_snapshot": apt_snapshot})
            if common["publish"]:
                merge.append({**common, "arches": " ".join(arches)})
            continue
        # What the boot test must see started besides a console login: a
        # graphical image's login screen.
        boot_unit = cfg.get("boot_unit", "")
        if cfg.get("form_factors") and not boot_unit:
            sys.exit(f"{name}: a graphical Debian image needs boot_unit, its login screen's unit")
        experimental = cfg.get("experimental", False)
        if not isinstance(experimental, bool):
            sys.exit(f"{name}: experimental must be true or false")
        for arch in arches:
            debian.append({
                **common,
                "arch": arch,
                **ARCHES[arch],
                "deb_arch": DEBIAN_ARCH[arch],
                "containerfile": cfg["containerfile"],
                "experimental": experimental,
                "apt_snapshot": apt_snapshot,
                "boot_unit": boot_unit,
                # The build cache (bootc's source build above all) per base,
                # release and arch.
                "cache": f"{cfg['base']}-{release}-{arch}",
            })
        if common["publish"]:
            debian_merge.append({**common, "arches": " ".join(arches)})

    print("build=" + json.dumps({"include": build}))
    print("merge=" + json.dumps({"include": merge}))
    print("debian=" + json.dumps({"include": debian}))
    print("debian_merge=" + json.dumps({"include": debian_merge}))


if __name__ == "__main__":
    main(*sys.argv[1:])
