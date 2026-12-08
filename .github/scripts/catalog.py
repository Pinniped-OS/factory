#!/usr/bin/env python3
"""Write the image catalog (catalog.json) from images.toml.

The catalog is what Selkie's image picker reads (factory#46): every tag the
factory publishes, with its pretty name, description, form factors and
architectures. CI signs it with the factory key and publishes it with its
signature at a stable address (docs/catalog.md).

Usage: catalog.py [--digests FILE] [--revision SHA] [images.toml]
  --digests   JSON object of "<repo>:<tag>" -> index digest, read from the
              registry after publishing. Without it, digests are null (PRs).
  --revision  the factory commit the catalog describes.
"""

import argparse
import json
import sys
import tomllib
from datetime import datetime, timezone
from pathlib import Path

import images as imagestoml
import tags

SCHEMA = 1
SOURCE = "https://github.com/Pinniped-OS/factory"
KEY_URL = "https://raw.githubusercontent.com/Pinniped-OS/factory/main/keys/cosign.pub"
# Selkie's device classes (DeviceClass), lowercased. An empty list means any device.
FORM_FACTORS = {"phone", "foldable", "tablet", "desktop", "xr", "tv", "car", "watch"}


def build(data: dict, digests: dict, revision: str | None) -> dict:
    defaults = data["defaults"]
    entries = data["images"]
    images = []
    try:
        resolved = list(imagestoml.entries(data))
    except imagestoml.ConfigError as e:
        sys.exit(str(e))
    for name, cfg in resolved:
        # Built and tested in CI but never pushed (images.toml), so not offered.
        if not cfg.get("publish", True):
            continue
        repo = cfg.get("repo", name)
        platform = cfg.get("platform", "")
        release = str(cfg["release"])
        try:
            tag = tags.release_tag(cfg["base"], release, platform)
            alias = tags.alias_tag(cfg["base"], release, platform)
        except tags.TagError as e:
            sys.exit(f"{name}: {e}")
        base = entries.get(repo, {})
        form_factors = cfg.get("form_factors", base.get("form_factors"))
        if form_factors is None:
            sys.exit(f"{name}: no form_factors (and no [images.{repo}] to inherit them from)")
        unknown = set(form_factors) - FORM_FACTORS
        if unknown:
            sys.exit(f"{name}: unknown form factors {sorted(unknown)}; known: {sorted(FORM_FACTORS)}")
        for key in ("pretty_name", "description"):
            if not cfg.get(key):
                sys.exit(f"{name}: {key} is empty")
        ref = f"{cfg['registry']}/{repo}:{tag}"
        entry = {
            "id": name,
            "repo": repo,
            "tag": tag,
            "ref": ref,
            "digest": digests.get(f"{repo}:{tag}"),
            # The base and its release word (docs/tags.md), and the floating
            # tags that point at the same index.
            "base": cfg["base"],
            "release": release,
            "aliases": [alias],
            "pretty_name": cfg["pretty_name"],
            "description": cfg["description"],
            "platform": platform or None,
            "form_factors": form_factors,
            "any_device": not form_factors,
            "arches": cfg["arches"],
            "signed": True,
        }
        if platform == "droidc":
            entry["session"] = cfg.get("session", "none")
        # Additive (schema 1): only set on images still being proven, such as
        # the Debian lane's, so Fedora entries are unchanged.
        if cfg.get("experimental"):
            entry["experimental"] = True
        images.append(entry)
    return {
        "schema": SCHEMA,
        "generated": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "source": SOURCE,
        "revision": revision,
        "registry": defaults["registry"],
        "release": str(defaults["release"]),
        "key": KEY_URL,
        "images": images,
    }


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--digests")
    ap.add_argument("--revision")
    ap.add_argument("path", nargs="?", default="images.toml")
    a = ap.parse_args()
    digests = json.loads(Path(a.digests).read_text()) if a.digests else {}
    catalog = build(tomllib.loads(Path(a.path).read_text()), digests, a.revision)
    if a.digests:
        missing = [i["ref"] for i in catalog["images"] if not i["digest"]]
        if missing:
            sys.exit(f"no digest for {missing}")
    json.dump(catalog, sys.stdout, indent=2)
    print()


if __name__ == "__main__":
    main()
