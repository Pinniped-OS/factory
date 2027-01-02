#!/usr/bin/env python3
"""Fit Enaliarctos's wlmaker settings to droidc.

    settings.py DIRECTORY     with Config.plist and RootMenu.plist

- Android locks the screen, and the guest has no password to unlock it with: no
  lock in the menu, on a key or after five minutes.
- The guest can't suspend, restart or shut down the device.
- droidc-nested-start goes ahead of the desktop's own helpers.

Fails if a line to change isn't there, so a change to the settings can't leave
the lock in.
"""
import pathlib
import sys

CONFIG = [
    ('        "Ctrl+Alt+L" = LockScreen;\n', ""),
    ('        "Logo+L" = LockScreen;\n', ""),
    ("        IdleSeconds = 300;\n", ""),
    ('"/usr/libexec/pinniped-os/enaliarctos-start"',
     '"/usr/libexec/pinniped-os/droidc-nested-start /usr/libexec/pinniped-os/enaliarctos-start"'),
]
MENU = [
    (' ("Lock", LockScreen),\n', ""),
    (' ("Log Out", Quit),\n', ' ("Log Out", Quit))\n'),
    (' ("Suspend", ShellExecute, "systemctl suspend"),\n', ""),
    (' ("Restart", ShellExecute, "systemctl reboot"),\n', ""),
    (' ("Shut Down", ShellExecute, "systemctl poweroff"))', ""),
]


def main():
    directory, = map(pathlib.Path, sys.argv[1:])
    for name, changes in (("Config.plist", CONFIG), ("RootMenu.plist", MENU)):
        path = directory / name
        text = path.read_text()
        for old, new in changes:
            if text.count(old) != 1:
                sys.exit(f"{path}: want this once: {old.strip()}")
            text = text.replace(old, new)
        path.write_text(text.rstrip("\n") + "\n")


main()
