#!/usr/bin/env python3
"""Turn images.toml into GitHub Actions matrices.

Prints two lines for $GITHUB_OUTPUT:
  build=<JSON>  one entry per image and architecture
  merge=<JSON>  one entry per image, for the multi-arch manifest step
"""

import json
import sys
import tomllib
from pathlib import Path

# Architecture name (Fedora's) -> container platform and native runner.
ARCHES = {
    "x86_64": {"platform": "linux/amd64", "runner": "ubuntu-24.04"},
    "aarch64": {"platform": "linux/arm64", "runner": "ubuntu-24.04-arm"},
}


def main(path: str = "images.toml") -> None:
    data = tomllib.loads(Path(path).read_text())
    defaults = data["defaults"]
    build, merge = [], []

    for name, image in data["images"].items():
        cfg = {**defaults, **image}
        arches = cfg["arches"]
        unknown = set(arches) - ARCHES.keys()
        if unknown:
            sys.exit(f"{name}: unknown arch {sorted(unknown)}; known: {sorted(ARCHES)}")
        common = {
            "image": name,
            "pretty_name": cfg.get("pretty_name", name.capitalize()),
            "description": cfg.get("description", ""),
            "base_image": cfg["base_image"],
            "release": str(cfg["release"]),
            "registry": cfg["registry"],
        }
        for arch in arches:
            build.append({**common, "arch": arch, **ARCHES[arch]})
        merge.append({**common, "arches": " ".join(arches)})

    print("build=" + json.dumps({"include": build}))
    print("merge=" + json.dumps({"include": merge}))


if __name__ == "__main__":
    main(*sys.argv[1:])
