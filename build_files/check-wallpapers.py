#!/usr/bin/env python3
"""Check the compiled wallpaper defaults, including Phosh's overrides."""

import ast
import os
from pathlib import Path
import subprocess
from urllib.parse import unquote, urlsplit


for desktop in ("", "Phosh"):
    env = dict(os.environ, GSETTINGS_BACKEND="memory", XDG_CURRENT_DESKTOP=desktop)
    defaults = subprocess.check_output(
        ["gsettings", "list-recursively"], env=env, text=True
    )
    checked = 0
    for line in defaults.splitlines():
        schema, key, value = line.split(maxsplit=2)
        if key not in ("picture-uri", "picture-uri-dark"):
            continue
        uri = urlsplit(ast.literal_eval(value))
        if (
            uri.scheme != "file"
            or uri.netloc not in ("", "localhost")
            or uri.query
            or uri.fragment
            or not Path(unquote(uri.path)).is_file()
        ):
            raise SystemExit(
                f"Wallpaper check failed: {schema} {key} ({desktop or 'generic'}) "
                f"does not resolve to a file: {value}"
            )
        checked += 1
    if not checked:
        raise SystemExit("Wallpaper check failed: no picture-uri defaults found")
    print(f"Wallpaper defaults checked ({desktop or 'generic'}): {checked}")
