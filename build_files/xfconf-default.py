#!/usr/bin/env python3
"""Set system-wide defaults in Xfce's settings (xfconf).

    xfconf-default.py CHANNEL [/PROPERTY/PATH TYPE VALUE]...

CHANNEL is a file name in /etc/xdg/xfce4/xfconf/xfce-perchannel-xml, without
.xml: made if it isn't there, and otherwise kept but for these. What someone
picks in Settings still wins.
"""
import pathlib
import sys
import xml.etree.ElementTree as ET

DIRECTORY = pathlib.Path("/etc/xdg/xfce4/xfconf/xfce-perchannel-xml")


def main():
    channel, *rest = sys.argv[1:]
    if not rest or len(rest) % 3:
        sys.exit(__doc__)
    path = DIRECTORY / f"{channel}.xml"
    if path.exists():
        root = ET.parse(path).getroot()
        if root.get("name") != channel:
            sys.exit(f"{path} isn't the {channel} channel")
    else:
        root = ET.Element("channel", name=channel, version="1.0")
    for name, kind, value in zip(rest[::3], rest[1::3], rest[2::3]):
        node = root
        for part in name.strip("/").split("/"):
            child = node.find(f"property[@name='{part}']")
            if child is None:
                child = ET.SubElement(node, "property", name=part, type="empty")
            node = child
        node.set("type", kind)
        node.set("value", value)
        print(f"{channel}{name} = {value}")
    ET.indent(root)
    path.parent.mkdir(parents=True, exist_ok=True)
    ET.ElementTree(root).write(path, encoding="UTF-8", xml_declaration=True)
    path.chmod(0o644)


main()
