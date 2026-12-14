#!/usr/bin/env python3
"""Make a virtual input device with uinput (test only) and keep it until killed.

  fakedev NAME KEY[,KEY...] [touch [FIFO]]

Keys are names from linux/input-event-codes.h, for example KEY_POWER, or ALL
for a full keyboard. With
"touch" the device is a direct-input touchscreen. With a FIFO path too, it
reads lines of "X Y" (fractions of the screen) from it and taps there. The bus is BUS_USB, so it
isn't mistaken for buffyboard's own BUS_VIRTUAL device.
"""
import fcntl
import os
import signal
import struct
import sys

KEYS = {"KEY_ESC": 1, "KEY_A": 30, "KEY_Q": 16, "KEY_ENTER": 28, "KEY_SPACE": 57,
        "KEY_POWER": 116, "KEY_VOLUMEUP": 115, "KEY_VOLUMEDOWN": 114,
        "BTN_TOUCH": 0x14A}
for n, code in enumerate("QWERTYUIOP"):
    KEYS["KEY_" + code] = [16, 17, 18, 19, 20, 21, 22, 23, 24, 25][n]
for n, code in enumerate("ASDFGHJKL"):
    KEYS["KEY_" + code] = 30 + n
for n, code in enumerate("ZXCVBNM"):
    KEYS["KEY_" + code] = 44 + n
for n in range(1, 10):
    KEYS["KEY_%d" % n] = 1 + n
KEYS["KEY_0"] = 11


def ioc(direction, typ, nr, size):
    return (direction << 30) | (size << 16) | (ord(typ) << 8) | nr


UI_SET_EVBIT = ioc(1, "U", 100, 4)
UI_SET_KEYBIT = ioc(1, "U", 101, 4)
UI_SET_ABSBIT = ioc(1, "U", 103, 4)
UI_SET_PROPBIT = ioc(1, "U", 110, 4)
UI_DEV_SETUP = ioc(1, "U", 3, 92)
UI_ABS_SETUP = ioc(1, "U", 4, 28)
UI_DEV_CREATE = ioc(0, "U", 1, 0)
EV_KEY, EV_ABS = 1, 3
INPUT_PROP_DIRECT = 1
ABS_X, ABS_Y = 0, 1
ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID = 0x2F, 0x35, 0x36, 0x39


def main():
    name, keys = sys.argv[1], sys.argv[2].split(",")
    touch = len(sys.argv) > 3 and sys.argv[3] == "touch"
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    if keys == ["ALL"]:
        codes = range(1, 120)  # enough for udev to call it a keyboard
    else:
        codes = [KEYS[key] for key in keys]
    for code in codes:
        fcntl.ioctl(fd, UI_SET_KEYBIT, code)
    if touch:
        fcntl.ioctl(fd, UI_SET_EVBIT, EV_ABS)
        fcntl.ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_DIRECT)
        for axis, top in ((ABS_X, 4095), (ABS_Y, 4095), (ABS_MT_SLOT, 9), (ABS_MT_POSITION_X, 4095),
                          (ABS_MT_POSITION_Y, 4095), (ABS_MT_TRACKING_ID, 65535)):
            fcntl.ioctl(fd, UI_SET_ABSBIT, axis)
            fcntl.ioctl(fd, UI_ABS_SETUP, struct.pack("=H2xiiiiii", axis, 0, 0, top, 0, 0, 0))
    setup = struct.pack("=HHHH80sI", 0x03, 0x1234, 0x5678, 1, name.encode(), 0)
    fcntl.ioctl(fd, UI_DEV_SETUP, setup)
    fcntl.ioctl(fd, UI_DEV_CREATE)
    if touch and len(sys.argv) > 4:
        tap_loop(fd, sys.argv[4])
    signal.pause()


def emit(fd, etype, code, value):
    os.write(fd, struct.pack("=qqHHi", 0, 0, etype, code, value))


def tap_loop(fd, fifo):
    import time
    while True:
        with open(fifo) as f:
            for line in f:
                x, y = (float(v) for v in line.split()[:2])
                emit(fd, EV_ABS, ABS_MT_SLOT, 0)
                emit(fd, EV_ABS, ABS_MT_TRACKING_ID, 1)
                emit(fd, EV_ABS, ABS_MT_POSITION_X, int(x * 4095))
                emit(fd, EV_ABS, ABS_MT_POSITION_Y, int(y * 4095))
                emit(fd, EV_ABS, ABS_X, int(x * 4095))
                emit(fd, EV_ABS, ABS_Y, int(y * 4095))
                emit(fd, EV_KEY, KEYS["BTN_TOUCH"], 1)
                emit(fd, 0, 0, 0)
                time.sleep(0.15)
                emit(fd, EV_ABS, ABS_MT_TRACKING_ID, -1)
                emit(fd, EV_KEY, KEYS["BTN_TOUCH"], 0)
                emit(fd, 0, 0, 0)
                time.sleep(0.15)


if __name__ == "__main__":
    main()
