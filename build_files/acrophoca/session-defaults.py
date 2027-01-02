#!/usr/bin/env python3
"""Set Xfce's lock command in the session defaults its package ships.

    session-defaults.py FILE COMMAND

The file also holds the list of programs a session starts, which changes
between Xfce releases, so this edits the one value and keeps the rest.
"""
import sys
import xml.etree.ElementTree as ET


def main():
    path, command = sys.argv[1:]
    tree = ET.parse(path)
    general = tree.find("property[@name='general']")
    if tree.getroot().get("name") != "xfce4-session" or general is None:
        sys.exit(f"{path} isn't Xfce's session channel")
    lock = general.find("property[@name='LockCommand']")
    if lock is None:
        lock = ET.SubElement(general, "property", name="LockCommand")
    lock.set("type", "string")
    lock.set("value", command)
    tree.write(path, encoding="UTF-8", xml_declaration=True)


main()
