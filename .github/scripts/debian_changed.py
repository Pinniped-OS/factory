"""Say whether a change touches the Debian lane, for arm32-spike.yml.

  debian_changed.py <old images.toml> <new images.toml> <changed file>...

Prints debian=true or debian=false (for $GITHUB_OUTPUT). True when any
changed file other than images.toml is one the workflow watches, or when the
Debian entries of images.toml resolve differently: their [bases.<base>]
table, their own settings, or a shared default such as the registry. A
change to the default (Fedora) base alone, such as Renovate's Fedora digest
bumps, is false, so it doesn't start the armhf build (about 4 hours).
"""

import json
import sys
import tomllib

import images


def debian_entries(path):
    """The resolved settings of every entry not on the default base."""
    try:
        with open(path, "rb") as f:
            data = tomllib.load(f)
    except FileNotFoundError:
        return None
    return {name: cfg for name, cfg in images.entries(data) if not images.is_default_base(data, cfg)}


def changed(old_toml, new_toml, files):
    if any(f != "images.toml" for f in files):
        return True
    if "images.toml" not in files:
        return False
    old, new = debian_entries(old_toml), debian_entries(new_toml)
    return json.dumps(old, sort_keys=True) != json.dumps(new, sort_keys=True)


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    print(f"debian={'true' if changed(argv[0], argv[1], argv[2:]) else 'false'}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
