#!/usr/bin/env python3
"""Turn images.toml into GitHub Actions matrices.

Prints two lines for $GITHUB_OUTPUT:
  build=<JSON>  one entry per image and architecture
  merge=<JSON>  one entry per image, for the multi-arch manifest step

Each [images.<id>] entry is one tag. `repo` names the registry repository
and the build_files/ directory (default: the id). `platform` adds a platform
overlay: build_files/platforms/<platform>/ runs after the image's own layer,
and the tag gets a suffix, so [images.monk-droidc] with repo = "monk" and
platform = "droidc" publishes monk:45-droidc. tags.py names every tag
(docs/tags.md): the release tag, the dated tag, the base alias
(monk:fedora-droidc) and the testing tag (monk:45-droidc-testing).

`publish = false` keeps an entry in CI (built, linted and checked on every
pull request) without pushing it to the registry or the catalog, for images
that haven't booted on their hardware yet.
"""

import json
import sys
import tomllib
from pathlib import Path

import tags

# Architecture name (Fedora's) -> container platform and native runner.
ARCHES = {
    "x86_64": {"platform": "linux/amd64", "runner": "ubuntu-24.04"},
    "aarch64": {"platform": "linux/arm64", "runner": "ubuntu-24.04-arm"},
}

# What tests/droidc-gate.sh checks for each droidc overlay.
SESSIONS = {"none", "screencast", "wayland"}


def main(path: str = "images.toml") -> None:
    data = tomllib.loads(Path(path).read_text())
    defaults = data["defaults"]
    build, merge = [], []
    seen = set()

    for name, image in data["images"].items():
        cfg = {**defaults, **image}
        arches = cfg["arches"]
        unknown = set(arches) - ARCHES.keys()
        if unknown:
            sys.exit(f"{name}: unknown arch {sorted(unknown)}; known: {sorted(ARCHES)}")
        repo = cfg.get("repo", name)
        # "overlay" in the matrix: "platform" is already the container platform.
        overlay = cfg.get("platform", "")
        release = str(cfg["release"])
        base = cfg["base"]
        try:
            tag = tags.release_tag(base, release, overlay)
            alias = tags.alias_tag(base, release, overlay)
            testing = tags.testing_tag(base, release, overlay)
        except tags.TagError as e:
            sys.exit(f"{name}: {e}")
        common = {
            "id": name,
            "image": repo,
            "overlay": overlay,
            "tag": tag,
            # Floating tag for the current release of this base (tags.py).
            "alias": alias,
            # Where builds publish before promotion moves tag and alias
            # (factory#31, promote.py).
            "testing": testing,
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
        for t in (tag, alias, testing):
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
        for arch in arches:
            build.append({**common, "arch": arch, **ARCHES[arch]})
        if common["publish"]:
            merge.append({**common, "arches": " ".join(arches)})

    print("build=" + json.dumps({"include": build}))
    print("merge=" + json.dumps({"include": merge}))


if __name__ == "__main__":
    main(*sys.argv[1:])
