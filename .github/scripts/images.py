#!/usr/bin/env python3
"""Read images.toml's entries with their base settings resolved.

matrix.py, catalog.py and the tests all read entries through here, so every
script agrees on which base, release, digest and arches an entry builds.

[defaults] holds the default base (Fedora) and its settings, and every
other default (registry, ...). A second base lives in its own table,
[bases.<base>] (docs/tags.md), and an entry opts in with base = "<base>".
Such an entry takes the base's own settings from [bases.<base>] and never
the default base's: a Debian entry must not inherit Fedora's digest,
mirror or arches. An entry on the default base resolves exactly as before
the second base existed: {**defaults, **entry}.
"""

# Settings that belong to a base, not to the factory as a whole.
BASE_KEYS = frozenset({"base_image", "release", "base_digest", "base_mirror", "arches", "containerfile", "apt_snapshot"})


class ConfigError(ValueError):
    pass


def entries(data: dict):
    """Yield (id, resolved settings) for every [images.<id>] entry, in order."""
    defaults = data["defaults"]
    default_base = defaults["base"]
    bases = data.get("bases", {})
    if default_base in bases:
        raise ConfigError(f"[bases.{default_base}] repeats the default base; its settings live in [defaults]")
    for name, base in bases.items():
        unknown = set(base) - BASE_KEYS
        if unknown:
            raise ConfigError(f"[bases.{name}]: {sorted(unknown)} aren't base settings; known: {sorted(BASE_KEYS)}")
        for key in ("base_image", "release", "arches"):
            if key not in base:
                raise ConfigError(f"[bases.{name}] has no {key}")
    for name, image in data["images"].items():
        base = image.get("base", default_base)
        if base == default_base:
            yield name, {**defaults, **image}
            continue
        if base not in bases:
            raise ConfigError(f"{name}: base {base!r} has no [bases.{base}] table")
        shared = {k: v for k, v in defaults.items() if k not in BASE_KEYS}
        yield name, {**shared, "base": base, **bases[base], **image}


def is_default_base(data: dict, cfg: dict) -> bool:
    return cfg["base"] == data["defaults"]["base"]
