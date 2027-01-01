#!/usr/bin/env python3
"""Check Bazaar as the software center on the GTK desktops (factory#194).

Usage: check-gtk-desktop.py harbor|hooded|ribbon|acrophoca|enaliarctos [applications-dir]
"""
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
        sys.exit("GNOME Software has a visible launcher")

# Xfce has no favorites, so Acrophoca has no schema or key to check.
schema, key, desktop_name = {
    "harbor": ("org.gnome.shell", "favorite-apps", "GNOME"),
    "ribbon": ("org.gnome.shell", "favorite-apps", "GNOME"),
    "hooded": ("sm.puri.phosh", "favorites", "Phosh:GNOME"),
    "acrophoca": (None, None, "XFCE"),
    "enaliarctos": (None, None, "Enaliarctos:wlroots"),
}[image]
with tempfile.TemporaryDirectory(prefix="gtk-desktop-check-") as tmp:
    # No user settings, no session bus: only what the image ships, as the
    # desktop session sees it. Desktop-specific overrides and
    # <desktop>-mimeapps.list files only apply with XDG_CURRENT_DESKTOP set.
    env = dict(os.environ, XDG_CONFIG_HOME=tmp, XDG_DATA_HOME=tmp,
               XDG_CURRENT_DESKTOP=desktop_name, GSETTINGS_BACKEND="memory",
               LC_ALL="C")
    if schema:
        favorites = ast.literal_eval(subprocess.check_output(
            ["gsettings", "get", schema, key], env=env, text=True
        ))
        if not isinstance(favorites, list):
            sys.exit(f"{schema} {key} is not a list: {favorites!r}")
        if bazaar not in favorites:
            sys.exit(f"{schema} {key} must include Bazaar: {favorites}")
        for favorite in favorites:
            if (not isinstance(favorite, str) or "/" in favorite
                    or not favorite.endswith(".desktop")
                    or not (applications / favorite).is_file()):
                sys.exit(f"Favorite is not an installed desktop file: {favorite!r}")
        if "org.gnome.Software.desktop" in favorites:
            sys.exit("GNOME Software is still a favorite")

    for mime in ("application/vnd.flatpak.ref", "x-scheme-handler/appstream"):
        result = subprocess.check_output(["gio", "mime", mime], env=env, text=True)
        if not result.splitlines()[0].endswith(f": {bazaar}"):
            sys.exit(f"Bazaar is not the default handler for {mime}: {result}")
