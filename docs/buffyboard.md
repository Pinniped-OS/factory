# On-screen console keyboard on touch devices (buffyboard)

A phone or tablet running Monk has no way to type at the console. This is
the plan and the test results for adding
[buffyboard](https://gitlab.postmarketos.org/postmarketOS/buffybox), a
touch keyboard that draws on the framebuffer, to the generic Monk image
(factory#304). The package is `buffyboard` in Pinniped-OS/packages
(packages#106).

**Status: blocked on the kernel.** The test below shows buffyboard needs
`/dev/fb0`, and neither Fedora's kernel nor the SDM845 Copr kernel creates it.
Everything else in the design works, tested in QEMU on a kernel that does.
Nothing here is wired into the image build.

## What was tested

`tests/buffyboard-qemu/run.sh` boots a Monk image in QEMU (no KVM, so
slow, a few minutes a boot) with a virtual display and no keyboard.
Everything runs in a throwaway podman container: buffyboard 3.6.0 is built
from source there, and the image's own files are the guest's root.

```sh
tests/buffyboard-qemu/run.sh [IMAGE]      # IMAGE defaults to ghcr.io/pinniped-os/monk:45
PODMAN="host-spawn podman" tests/buffyboard-qemu/run.sh   # from a distrobox
```

It needs podman, about 8 GB of disk and network access. It is not run in CI.
It prints PASS and FAIL lines and writes screenshots, serial logs and
`results.txt` to `$BUFFY_WORK/out` (default `~/.cache/pinniped-buffyboard-qemu`).
The files under `system_files/monk` are copied into the guest, so the test
runs what the image would ship.

The guest, and how it differs from a phone:

| | Guest | Phone |
| --- | --- | --- |
| Userspace | The Monk image: kmscon 10.1.2, `autovt@` linked to `kmsconvt@`, `kmsconvt@tty1` enabled, systemd 262 | Same |
| Display | `bochs-display`: DRM, with fbdev emulation | msm DRM |
| Touch | `virtio-multitouch-pci`, hot-plugged with `device_add` | Real touch controller |
| Keyboards | None. `i8042.nokbd i8042.noaux` removes the PC keyboard QEMU always adds | None |
| Kernel | The image's Fedora 7.3.6 kernel for result F; Debian testing's 7.3.8 kernel for the rest (see F) | Fedora or Copr |

Taps use a touchscreen made inside the guest with uinput. QEMU's
`virtio-multitouch` accepted touch events over QMP without an error, but the
guest never saw one, in four event layouts. That is a gap in the test, not in
buffyboard.

### F: Fedora's kernel has no /dev/fb0 (tested)

Fedora's kernel 7.3.6 is built with `# CONFIG_FB_DEVICE is not set`. With
the bochs driver the kernel logs `fb0: bochs-drmdrmfb frame buffer device`,
but there is no `/dev/fb0`, no `/sys/class/graphics/fb0` and no `/proc/fb`.
buffyboard exits with `/dev/fb0 is not available`. It draws only to
`/dev/fb0` (its source has no DRM path), so it cannot run at all on this
kernel, whichever program holds tty1.

The SDM845 Copr kernel (`kernel-core` 6.16.7, `sdm845`, aarch64) has the same
line, read from its `config` file in the RPM. That one was not booted. The
OnePlus 6 boot logs in the issue show "fb0 registered", and the Fedora guest
logs the same line with no node behind it, so they do not show a usable
`/dev/fb0`.

Options, not decided:

- Build the kernel with `CONFIG_FB_DEVICE=y`. For Fedora's kernel that
  means our own kernel build, or asking Fedora to turn it on. For the SDM845
  kernel it means asking Pocketblue.
- Find another touch keyboard that draws through DRM. None is known for the
  Linux console; unl0kr has a DRM backend but is a password prompt.

To test everything else, the guest boots the same Monk root on Debian
testing's kernel 7.3.8, which has `/dev/fb0` (it is fetched by
`fetch-debian-kernel.py` and its initramfs is made with dracut). The results
below are from that kernel unless they say otherwise.

### 1: buffyboard while kmscon holds the display (tested)

Not visible and not usable. With the touchscreen present and `kmsconvt@tty1`
active, buffyboard starts without an error and its own virtual keyboard
appears, but:

- the screen is pixel-for-pixel the same as with kmscon alone (0.0000 of the
  bottom half changed);
- it logs `libinput is suspended`, and taps made 0 key events.

The suspension is buffyboard's own: kmscon has put tty1 in graphics mode.
That confirms the issue's inference.

### 2: tty1 swapped to getty on fbcon (tested)

`systemctl start getty@tty1` stops `kmsconvt@tty1` (it conflicts with getty
on the same VT). Then buffyboard:

- is drawn over the bottom half of the screen, and shrinks the VT to the top
  half, so the login prompt is not covered;
- takes touch: 15 taps over the keys made 17 key events from its uinput
  device, and the login prompt on tty1 shows the typed letters and has moved
  on to `Password:`.

Stopping `getty@tty1` and starting `kmsconvt@tty1` brings kmscon back.

### 3: a udev rule that starts and stops it (tested, hot-plugged)

A rule can't decide "no keyboard anywhere" from one device, and
`SYSTEMD_WANTS` does nothing when a device goes away. So the rule only asks
for a fresh look, and a oneshot service decides.

| File | What it does |
| --- | --- |
| `usr/lib/udev/rules.d/90-pinniped-buffyboard.rules` | On add or remove of any input event device, `systemctl --no-block restart pinniped-buffyboard-select.service`. `restart`, so an event that arrives mid-check gets another check. Only if `/usr/bin/buffyboard` exists. |
| `usr/lib/systemd/system/pinniped-buffyboard-select.service` | Oneshot that runs the helper. |
| `usr/libexec/pinniped-os/buffyboard-select` | Counts touchscreens (`ID_INPUT_TOUCHSCREEN=1`) and keyboards (`ID_INPUT_KEYBOARD=1`) after `udevadm settle`. With a touchscreen, no keyboard and `/dev/fb0`, it starts `buffyboard.service`. Otherwise it stops it. |
| `usr/lib/systemd/system/buffyboard.service.d/10-pinniped-tty1.conf` | `Wants=` and `After=getty@tty1.service`, so starting buffyboard moves tty1 from kmscon to getty. Stopping buffyboard leaves getty alone. |
| `usr/lib/systemd/system/getty@tty1.service.d/10-pinniped-buffyboard.conf` and `etc/systemd/system/getty@.service.d/buffyboard.conf` | See "The package's getty drop-in" below. |

The force switch is the mode: `pinniped.buffyboard=on|off|auto` on the kernel
command line, or one word in `/etc/pinniped-os/buffyboard`. The command line
wins. The default is `auto`.

Results, with devices added and removed while the guest ran:

| Action | Result |
| --- | --- |
| Touchscreen added, no keyboard | buffyboard starts, tty1 moves to getty, the keyboard is drawn |
| Power button and volume keys added (uinput) | They get only `ID_INPUT_KEY`, are not counted, buffyboard stays up |
| buffyboard's own `buffyboard` uinput keyboard | It gets `ID_INPUT_KEYBOARD=1`, so the helper skips it by name and virtual bus. Without that it would stop itself. |
| virtio keyboard added | buffyboard stops, getty@tty1 stays up, so a login is not cut off |
| virtio keyboard removed | buffyboard starts again |
| uinput keyboard added, then removed | Same: stop, then start |
| Touchscreen removed | buffyboard stops |
| Mode `on`, then `off` | Starts with no touchscreen, then stops |
| `/usr/bin/buffyboard` moved away, touchscreen added | The rule does not run the helper, kmscon is untouched |
| Cold boot with a touchscreen only | buffyboard started, getty@tty1 holds tty1, keyboard drawn |
| Cold boot with a touchscreen and a keyboard | kmscon on tty1, buffyboard not started, getty@tty2 as Fedora ships it |

A keyboard plugged in mid-session stops buffyboard but leaves tty1 on getty
until the next boot. That is on purpose: swapping back would kill a session
logged in on tty1. The next boot has kmscon again.

### The package's getty drop-in (tested, and a choice)

The buffyboard package (packages#106) installs
`/usr/lib/systemd/system/getty@.service.d/buffyboard.conf`. It sets
`StandardError=journal` and a `kill -s SIGUSR1 buffyboard` after start for
every `getty@` instance. That does not touch the console on a machine with a
keyboard, which runs kmscon, but it changes `getty@` for every other VT and
for kmscon's fallback to getty, so it does not meet "the console is
unchanged" by itself. (The `kill` names a process, so procps `kill` rejects
it and the `-` hides that.)

What the image would ship: an empty `/etc/systemd/system/getty@.service.d/buffyboard.conf`,
which replaces the package's file by name, and a `getty@tty1` drop-in with
`StandardError=journal` and `pkill -USR1 -x buffyboard`. Tested: on a
keyboard machine `getty@tty2` has `StandardError=inherit` and its drop-in
list shows the `/etc` file in place of the `/usr/lib` one. On tty1 the
keyboard is still drawn after `getty@tty1` restarts.

The empty file also sits in the image with no package installed. It does
nothing there.

## What was inferred, not tested

- A real phone. The rule's keyboard and touchscreen tests use udev's
  classification of the QEMU virtio touchscreen and of uinput devices. A
  phone's own touch controller and power key drivers should classify the same
  way but were not seen.
- Boot order on a phone. The tests show the swap works when the touchscreen
  appears before or after kmscon starts, but kmscon will draw first, so the
  screen shows kmscon and then switches to getty with the keyboard.
- The SDM845 kernel's missing `/dev/fb0`: read from the RPM's config, not
  booted.
- Keymap. buffyboard sends US key codes, so the console keymap must be the
  US one. The default Monk keymap was not checked against its layout.
- `/dev/uinput`. The cold boots started buffyboard with no `modprobe`, so
  the module loads on demand on the Debian kernel. Fedora's kernel builds it
  as a module too, but that was not booted with buffyboard.
- Whether the `pkill -USR1` redraw hook matters. After `getty@tty1` restarts
  the keyboard is still drawn with the hook in place; the test did not run
  without it.
- `monk-droidc` inherits these files. It has no framebuffer console, so
  `/dev/fb0` would not exist and the helper would never start buffyboard.
  Not run.

## What the image needs

buffyboard is not in any package list yet, and `libinput` is not in Monk
(the build in the test copied `libinput`, `libevdev`, `libmtdev` and
`libwacom` from the builder). The package pulls those in.

When the kernel question is settled, the one-line addition is
`dnf -y install buffyboard` in `build_files/monk/10-monk.sh` once the
Pinniped packages repository is configured for the Fedora build. Neither the
repository nor the line is added here. `system_files/monk/` already ships
with the next Monk build, because `build.sh` copies it whole; every file in
it does nothing until `/usr/bin/buffyboard` exists.

## Not done

- Nothing is enabled or preset; the select service has no `[Install]`.
- The console keymap and the "log in at the console on a real touch device"
  box of the issue need a phone.
