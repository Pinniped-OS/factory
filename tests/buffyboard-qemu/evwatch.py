#!/usr/bin/env python3
"""Print key events from the input device with the given name (test only).

  evwatch NAME SECONDS [all]

One line per EV_KEY event: "CODE VALUE". With "all", every event: "TYPE CODE VALUE". Used to see what buffyboard's uinput
keyboard sends when the screen is tapped.
"""
import glob
import os
import select
import struct
import sys
import time

name, seconds = sys.argv[1], float(sys.argv[2])
show_all = len(sys.argv) > 3 and sys.argv[3] == "all"
node = None
for dev in sorted(glob.glob("/sys/class/input/event*")):
    with open(dev + "/device/name") as f:
        if f.read().strip() == name:
            node = "/dev/input/" + os.path.basename(dev)
if node is None:
    sys.exit("no input device named " + name)
fd = os.open(node, os.O_RDONLY | os.O_NONBLOCK)
end = time.time() + seconds
print("watching " + node, flush=True)
while time.time() < end:
    if select.select([fd], [], [], 0.2)[0]:
        data = os.read(fd, 24 * 64)
        for off in range(0, len(data) - 23, 24):
            _, _, etype, code, value = struct.unpack_from("=qqHHi", data, off)
            if show_all:
                print(etype, code, value, flush=True)
            elif etype == 1:
                print(code, value, flush=True)
