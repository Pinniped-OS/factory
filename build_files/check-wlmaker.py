#!/usr/bin/env python3
"""Check Enaliarctos's settings for wlmaker: every program and picture they
name is in the image.

Usage: check-wlmaker.py [ROOT]
"""
import re
import shutil
import sys
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else "/")
settings = {name: re.sub(r"(?m)^\s*//.*$", "", (root / f"etc/xdg/wlmaker/{name}.plist").read_text())
            for name in ("Config", "State", "RootMenu")}
problems = []

commands = re.findall(r'CommandLine = "([^"]+)"', settings["State"])
commands += re.findall(r'(?:Shell)?Execute, "([^"]+)"', settings["Config"] + settings["RootMenu"])
commands += re.findall(r'GeneratePlistMenu, "([^"]+)"', settings["RootMenu"])
commands += re.findall(r'\bCommand = "([^"]+)"', settings["Config"])
commands += re.findall(r'"([^"]+)"', re.search(r"Autostart = \((.*?)\)", settings["Config"], re.S)[1])
# Programs Fedora may drop (build_files/enaliarctos/10-wlmaker.sh).
optional = {"blueman-manager", "wdisplays"}
for command in sorted(set(commands)):
    program = command.split()[0]
    found = (root / program.lstrip("/")).exists() if program.startswith("/") else shutil.which(program)
    if not found and program not in optional:
        problems.append(f"{program} is missing, which wlmaker's settings start")
pictures = re.findall(r'Icon = "([^"]+)"', settings["State"])
if not pictures:
    problems.append("the dock is empty")
for picture in pictures:
    if not (root / "usr/share/wlmaker/icons" / picture).is_file():
        problems.append(f"{picture} is missing from the dock")
theme = re.search(r'ThemeFile = "([^"]+)"', settings["Config"])[1]
if not (root / theme.lstrip("/")).is_file():
    problems.append(f"{theme} is missing")
for name, text in settings.items():
    bare = re.sub(r'"[^"]*"', "", text)
    for opening, closing in ("{}", "()"):
        if bare.count(opening) != bare.count(closing):
            problems.append(f"{name}.plist has {bare.count(opening)} {opening} and {bare.count(closing)} {closing}")
if problems:
    sys.exit("\n".join(problems))
print(f"wlmaker's settings name {len(set(commands))} programs and {len(pictures)} pictures, all there")
