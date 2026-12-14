"""Scenarios for tests/buffyboard-qemu (#304). Runs inside the builder container.

Three boots of the same disk (changes are thrown away each time):
  A  no input devices. Hand-run buffyboard under kmscon, then under getty/fbcon,
     then the udev rule and units with hot-added and hot-removed devices.
  B  a touchscreen from power-on and no keyboard.
  C  a touchscreen and a keyboard from power-on.
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from guest import Guest  # noqa: E402
from shots import lit_fraction, region_diff, write_png  # noqa: E402

work = sys.argv[1]
out = os.path.join(work, "out")
os.makedirs(out, exist_ok=True)
results = []
failed = []


def note(text):
    print(text, flush=True)
    results.append(text)


def check(label, ok, detail=""):
    line = f"{'PASS' if ok else 'FAIL'}  {label}" + (f"  [{detail}]" if detail else "")
    note(line)
    if not ok:
        failed.append(label)


def state(g, unit):
    return g.sh(f"systemctl is-active {unit}")[1].split("\n")[-1]


def wait_state(g, unit, want, timeout=240):
    end = time.time() + timeout
    while time.time() < end:
        if state(g, unit) == want:
            return True
        time.sleep(2)
    return False


def settle(g, seconds=8):
    g.sh("udevadm settle", timeout=120)
    time.sleep(seconds)


def shot(g, name):
    ppm = g.screendump(name)
    write_png(ppm, ppm[:-4] + ".png")
    return ppm


def tap_grid(g):
    """Tap across the keyboard area with a uinput touchscreen made in the guest.
    QEMU's virtio-multitouch device takes touches over QMP without an error but
    the guest never sees them (see docs/buffyboard.md), so taps use uinput."""
    if "faketouch" not in g.sh("cat /sys/class/input/event*/device/name")[1]:
        g.sh("mkfifo /tmp/touch.fifo; (fakedev faketouch BTN_TOUCH touch /tmp/touch.fifo >/dev/null 2>&1 &); sleep 3")
    for y in (0.72, 0.82, 0.92):
        for x in (0.12, 0.30, 0.48, 0.66, 0.84):
            g.sh(f"echo '{x} {y}' > /tmp/touch.fifo; sleep 0.5")


def watch_keys(g, seconds):
    """Tap the keyboard area while evwatch records buffyboard's key events."""
    g.sh(f"(evwatch buffyboard {seconds} > /tmp/keys.txt 2>&1 &) ; sleep 1")
    tap_grid(g)
    time.sleep(2)
    g.sh(f"sleep {max(1, seconds - 30)}")
    return g.sh("grep -c ' 1$' /tmp/keys.txt; tail -n 3 /tmp/keys.txt")[1]


def keyboards(g):
    return g.sh("cat /proc/bus/input/devices | grep -E '^N: ' ")[1]


# ---------------------------------------------------------------- boot F
note("== boot F: the image's own (Fedora) kernel, touchscreen, hand-run buffyboard")
g = Guest(work, "F", devices=["virtio-multitouch-pci,bus=rp1,id=ts0,display=video0"])
try:
    g.boot(wait_fb=False)
    time.sleep(60)
    note("F kernel: " + g.sh("uname -r")[1])
    note("F kernel config: " + g.sh("grep -E 'CONFIG_FB_DEVICE|CONFIG_FB=|CONFIG_FRAMEBUFFER_CONSOLE=' /usr/lib/modules/$(uname -r)/config | tr '\\n' ' '")[1])
    note("F kernel log: " + g.sh("journalctl -k --no-pager | grep -E 'fb0|bochs-drm.*frame' | tail -2")[1])
    rc, listing = g.sh("ls /dev/fb* /sys/class/graphics/ /proc/fb 2>&1")
    note("F fb nodes:\n" + listing)
    check("F stock Fedora kernel has no /dev/fb0 although the kernel logs fb0",
          "/dev/fb0" not in listing.replace("cannot access '/dev/fb0'", "") and "No such file" in listing)
    g.sh("modprobe uinput")
    rc, text = g.sh("/usr/bin/buffyboard -v 2>&1 | grep -i -E \"fb0|error\" | head -3")
    note("F buffyboard output:\n" + text)
    check("F buffyboard refuses to start: /dev/fb0 is not available", "/dev/fb0 is not available" in text)
finally:
    g.close()

# ---------------------------------------------------------------- boot A
note("== boot A: no input devices, hot-plug (Debian testing kernel with FB_DEVICE)")
g = Guest(work, "A", kernel="debian")
try:
    g.boot()
    g.sh("echo off > /etc/pinniped-os/buffyboard; modprobe uinput")
    check("A baseline: kmscon on tty1", state(g, "kmsconvt@tty1.service") == "active")
    check("A baseline: getty@tty1 inactive", state(g, "getty@tty1.service") == "inactive")
    note("A fb0 driver: " + g.sh("cat /sys/class/graphics/fb0/name")[1])
    note("A input devices at boot:\n" + keyboards(g))
    check("A baseline: no keyboard device", "keyboard" not in keyboards(g).lower()
          and "AT Translated" not in keyboards(g))
    time.sleep(5)
    base = shot(g, "kmscon-before")

    # Inert without the binary: the rule must not fire and kmscon stays.
    runs = lambda: g.sh("journalctl -u pinniped-buffyboard-select.service --no-pager | grep -c 'want='")[1]
    before = runs()
    g.sh("mv /usr/bin/buffyboard /usr/bin/buffyboard.away")
    g.device_add(driver="virtio-multitouch-pci", id="ts0", bus="rp1", display="video0")
    settle(g)
    check("A inert without binary: select service did not run",
          runs() == before, f"{before} runs before, {runs()} after")
    check("A inert without binary: kmscon untouched", state(g, "kmsconvt@tty1.service") == "active")
    g.device_del("ts0")
    time.sleep(5)
    g.sh("mv /usr/bin/buffyboard.away /usr/bin/buffyboard")

    # Touchscreen with the mode forced off: nothing starts.
    g.device_add(driver="virtio-multitouch-pci", id="ts0", bus="rp1", display="video0")
    settle(g)
    props = g.sh("for e in /sys/class/input/event*; do n=$(cat $e/device/name); "
                 "echo \"$n: $(udevadm info -q property -p $(readlink -f $e) | grep -E '^ID_INPUT_(TOUCHSCREEN|KEYBOARD|KEY|TABLET|MOUSE)=' | tr '\\n' ' ')\"; done")[1]
    note("A input classes after adding the touchscreen:\n" + props)
    check("A touchscreen seen by udev", "ID_INPUT_TOUCHSCREEN=1" in props)
    check("A mode off: buffyboard not started", state(g, "buffyboard.service") == "inactive")
    check("A mode off: kmscon still on tty1", state(g, "kmsconvt@tty1.service") == "active")

    # (1) buffyboard by hand while kmscon holds the display.
    note("-- (1) buffyboard under kmscon")
    g.sh("systemd-run --unit=bb-manual --collect -p StandardError=journal /usr/bin/buffyboard -v")
    time.sleep(12)
    check("1 buffyboard runs", state(g, "bb-manual.service") == "active",
          g.sh("journalctl -u bb-manual --no-pager | tail -5")[1][-300:])
    p1 = shot(g, "kmscon-with-buffyboard")
    d_bottom = region_diff(base, p1, 0.5, 1.0)
    note(f"1 bottom-half pixels changed vs kmscon alone: {d_bottom:.4f}")
    check("1 buffyboard NOT visible while kmscon holds the display", d_bottom < 0.01)
    keys = watch_keys(g, 60)
    note("1 key events from buffyboard's uinput device (count of presses, last lines):\n" + keys)
    p1b = shot(g, "kmscon-after-taps")
    d_top = region_diff(p1, p1b, 0.0, 0.5)
    note(f"1 top-half pixels changed after taps (typed text on the kmscon prompt): {d_top:.4f}")
    g.sh("systemctl stop bb-manual.service")

    # (2) swap tty1 to getty on fbcon.
    note("-- (2) getty@tty1 on fbcon")
    g.sh("systemctl start getty@tty1.service")
    time.sleep(8)
    check("2 getty@tty1 active", state(g, "getty@tty1.service") == "active")
    check("2 kmscon stopped by the swap", state(g, "kmsconvt@tty1.service") != "active")
    p2 = shot(g, "getty-before")
    g.sh("systemd-run --unit=bb-manual --collect -p StandardError=journal /usr/bin/buffyboard -v")
    time.sleep(12)
    p2b = shot(g, "getty-with-buffyboard")
    d2 = region_diff(p2, p2b, 0.5, 1.0)
    note(f"2 bottom-half pixels changed vs getty alone: {d2:.4f}")
    check("2 buffyboard visible on fbcon", d2 > 0.05)
    keys = watch_keys(g, 60)
    note("2 key events from buffyboard (count of presses, last lines):\n" + keys)
    p2c = shot(g, "getty-after-taps")
    d2t = region_diff(p2b, p2c, 0.0, 0.5)
    note(f"2 top-half pixels changed after taps (typed text at login): {d2t:.4f}")
    check("2 taps reach the console", d2t > 0.0005)
    g.sh("systemctl stop bb-manual.service; pkill -f 'fakedev faketouch'; systemctl start kmsconvt@tty1.service")
    time.sleep(5)
    check("2 kmscon comes back", state(g, "kmsconvt@tty1.service") == "active")

    # (3) the udev rule and units.
    note("-- (3) udev rule, hot-plug")
    g.sh("rm -f /etc/pinniped-os/buffyboard")
    g.device_del("ts0")
    time.sleep(8)
    g.device_add(driver="virtio-multitouch-pci", id="ts0", bus="rp1", display="video0")
    ok = wait_state(g, "buffyboard.service", "active")
    check("3 touchscreen added, no keyboard: buffyboard starts", ok)
    note("3 select log: " + g.sh("journalctl -u pinniped-buffyboard-select.service --no-pager | grep want= | tail -3")[1])
    check("3 getty@tty1 took tty1", state(g, "getty@tty1.service") == "active"
          and state(g, "kmsconvt@tty1.service") != "active")
    time.sleep(8)
    p3 = shot(g, "udev-started")
    d3 = region_diff(p2, p3, 0.5, 1.0)
    note(f"3 bottom-half pixels changed vs getty alone: {d3:.4f}")
    check("3 buffyboard visible", d3 > 0.05)
    check("3 stays up (own keyboard not counted)", state(g, "buffyboard.service") == "active")
    g.sh("systemctl restart getty@tty1.service")
    time.sleep(10)
    p3r = shot(g, "udev-after-getty-restart")
    note(f"3 after restarting getty@tty1: buffyboard {state(g, 'buffyboard.service')}, "
         f"bottom half differs from before by {region_diff(p3, p3r, 0.5, 1.0):.4f}")
    check("3 keyboard still drawn after getty@tty1 restarts",
          state(g, "buffyboard.service") == "active" and lit_fraction(p3r, 0.6, 1.0) > 0.5)

    g.sh("(fakedev pwr KEY_POWER &) ; (fakedev vol KEY_VOLUMEUP,KEY_VOLUMEDOWN &)")
    settle(g, 10)
    note("3 classes with fake buttons:\n" + g.sh(
        "for e in /sys/class/input/event*; do echo \"$(cat $e/device/name): $(udevadm info -q property -p $(readlink -f $e) | grep -E '^ID_INPUT_(TOUCHSCREEN|KEYBOARD|KEY)=' | tr '\\n' ' ')\"; done")[1])
    check("3 power and volume buttons don't count as keyboards",
          state(g, "buffyboard.service") == "active")

    g.device_add(driver="virtio-keyboard-pci", id="kb0", bus="rp2")
    ok = wait_state(g, "buffyboard.service", "inactive")
    check("3 keyboard added: buffyboard stops", ok)
    check("3 keyboard added: getty@tty1 stays (session not cut off)",
          state(g, "getty@tty1.service") == "active")
    g.device_del("kb0")
    ok = wait_state(g, "buffyboard.service", "active")
    check("3 keyboard removed: buffyboard starts again", ok)

    g.sh("(fakedev fakekbd ALL &)")
    ok = wait_state(g, "buffyboard.service", "inactive")
    check("3 a uinput keyboard also counts", ok)
    g.sh("pkill -f 'fakedev fakekbd'")
    ok = wait_state(g, "buffyboard.service", "active")
    check("3 uinput keyboard gone: buffyboard starts again", ok)

    g.device_del("ts0")
    ok = wait_state(g, "buffyboard.service", "inactive")
    check("3 touchscreen removed: buffyboard stops", ok)
    g.sh("echo on > /etc/pinniped-os/buffyboard; systemctl restart pinniped-buffyboard-select.service")
    check("3 mode on: starts with no touchscreen", wait_state(g, "buffyboard.service", "active", 60))
    g.sh("echo off > /etc/pinniped-os/buffyboard; systemctl restart pinniped-buffyboard-select.service")
    check("3 mode off: stops", wait_state(g, "buffyboard.service", "inactive", 60))
    note("3 select log tail:\n" + g.sh("journalctl -u pinniped-buffyboard-select.service --no-pager | grep want= | tail -12")[1])
    note("A kernel: " + g.sh("uname -r")[1])
finally:
    g.close()

# ---------------------------------------------------------------- boot B, C
for tag, extra, expect_on in (("B", ["virtio-multitouch-pci,bus=rp1,id=ts0,display=video0"], True),
                              ("C", ["virtio-multitouch-pci,bus=rp1,id=ts0,display=video0", "virtio-keyboard-pci,bus=rp2"], False)):
    note(f"== boot {tag}: {'touchscreen only' if expect_on else 'touchscreen and keyboard'} at power-on")
    g = Guest(work, tag, devices=extra, kernel_extra="pinniped.buffyboard=auto", kernel="debian")
    try:
        g.boot()
        if expect_on:
            ok = wait_state(g, "buffyboard.service", "active", 300)
            check(f"{tag} cold boot: buffyboard started", ok)
            check(f"{tag} cold boot: getty@tty1 holds tty1, kmscon off",
                  state(g, "getty@tty1.service") == "active" and state(g, "kmsconvt@tty1.service") != "active")
            time.sleep(8)
            png = shot(g, "final")
            note(f"{tag} lit pixels, bottom half: {lit_fraction(png, 0.5, 1.0):.4f}")
        else:
            time.sleep(40)
            check(f"{tag} cold boot: buffyboard not started", state(g, "buffyboard.service") == "inactive")
            check(f"{tag} cold boot: kmscon unchanged", state(g, "kmsconvt@tty1.service") == "active"
                  and state(g, "getty@tty1.service") != "active")
            shot(g, "final")
            # The package's getty@ drop-in must not leak onto keyboard machines.
            tty2 = g.sh("systemctl show getty@tty2.service -p StandardError -p ExecStartPost")[1]
            note("C getty@tty2 effective settings:\n" + tty2)
            check("C getty@tty2 as Fedora ships it (no journal stderr, no kill)",
                  "StandardError=inherit" in tty2 and "kill" not in tty2)
            fragments = g.sh("systemctl show getty@tty2.service -p DropInPaths")[1]
            note("C " + fragments)
        note(f"{tag} select log: " + g.sh("journalctl -u pinniped-buffyboard-select.service --no-pager | grep want= | tail -3")[1])
    finally:
        g.close()

with open(os.path.join(out, "results.txt"), "w") as f:
    f.write("\n".join(results) + "\n")
print(f"{len(failed)} failed")
sys.exit(1 if failed else 0)
