#!/usr/bin/env python3
import ast
import configparser
import os
from pathlib import Path
import subprocess
import sys
import tempfile


image = sys.argv[1]
applications = Path(sys.argv[2]) if len(sys.argv) > 2 else Path("/usr/share/applications")
bazaar = "io.github.kolunmi.Bazaar.desktop"
if not (applications / bazaar).is_file():
    sys.exit("Bazaar desktop file is missing")

software = applications / "org.gnome.Software.desktop"
if software.exists():
    desktop = configparser.ConfigParser(interpolation=None)
    desktop.read(software)
    if not desktop.getboolean("Desktop Entry", "NoDisplay", fallback=False):
        sys.exit("GNOME Software is visible")

schema, key, desktop_name = (
    ("org.gnome.shell", "favorite-apps", "GNOME")
    if image == "harbor" else ("sm.puri.phosh", "favorites", "Phosh")
)
with tempfile.TemporaryDirectory(prefix="gtk-desktop-check-") as tmp:
    env = dict(os.environ, XDG_CONFIG_HOME=tmp, XDG_DATA_HOME=tmp,
               XDG_CURRENT_DESKTOP=desktop_name, LC_ALL="C")
    favorites = ast.literal_eval(subprocess.check_output(
        ["gsettings", "get", schema, key], env=env, text=True
    ))
    if not isinstance(favorites, list) or bazaar not in favorites:
        sys.exit("Favorites must include Bazaar")
    for favorite in favorites:
        if (not isinstance(favorite, str) or "/" in favorite
                or not favorite.endswith(".desktop")
                or not (applications / favorite).is_file()):
            sys.exit(f"Invalid or missing favorite: {favorite!r}")

    for mime in ("application/vnd.flatpak.ref", "x-scheme-handler/appstream"):
        result = subprocess.check_output(["gio", "mime", mime], env=env, text=True)
        if not result.splitlines()[0].endswith(f": {bazaar}"):
            sys.exit(f"Bazaar is not the default handler for {mime}: {result}")
