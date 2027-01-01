#!/usr/bin/env python3
"""Check a retro seal's theme as installed: GTK reads the style sheet without
an error, every picture it names is there, and the icons, pointers and window
frame theme are in place.

Usage: check-retro-theme.py NAME [/usr/share]
"""
import re
import sys
from pathlib import Path

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk  # noqa: E402

name = sys.argv[1]
share = Path(sys.argv[2] if len(sys.argv) > 2 else "/usr/share")
theme, icons = share / "themes" / name, share / "icons" / name
problems = []

sheet = theme / "gtk-3.0/gtk.css"
provider = Gtk.CssProvider()
provider.connect("parsing-error", lambda _provider, section, error: problems.append(
    f"{sheet}:{section.get_start_line() + 1}: {error.message}"))
try:
    provider.load_from_path(str(sheet))
except GLib.Error as error:
    if not problems:
        problems.append(f"{sheet}: {error.message}")
for picture in set(re.findall(r'url\("([^":]+)"\)', sheet.read_text())):
    if not (sheet.parent / picture).is_file():
        problems.append(f"{sheet} names {picture}, which isn't there")

for path in (theme / "labwc/themerc", icons / "index.theme", icons / "cursors/default"):
    if not path.is_file():
        problems.append(f"{path} is missing")
found = Gtk.IconTheme()
found.set_search_path([str(share / "icons")])
found.set_custom_theme(name)
for icon in ("folder", "user-trash", "utilities-terminal", "audio-volume-high-symbolic"):
    picture = found.lookup_icon(icon, 32, 0)
    if not picture or f"/icons/{name}/" not in (picture.get_filename() or ""):
        problems.append(f"{name} doesn't draw {icon}")
for path in icons.rglob("*"):
    if path.is_symlink() and not path.exists():
        problems.append(f"{path} is a broken link")

if problems:
    sys.exit("\n".join(problems))
print(f"{name}'s theme is complete")
