# Baikal spike: AsteroidOS's shell on Debian, nested, without systemd

Baikal is the watch image. Its first target is a droidc image for Selkie on
Wear OS, on Debian forky, with AsteroidOS's `asteroid-launcher` as the shell
([factory#300](https://github.com/Pinniped-OS/factory/issues/300)). Debian
packages neither the shell nor the Nemo libraries under it, and the shell
normally draws straight to the display under systemd. This spike asks whether
it can be built on Debian and run as a window of another compositor with no
systemd, which is how droidc would start it
([factory#396](https://github.com/Pinniped-OS/factory/issues/396)).

Nothing here is published. `images.toml`, `build.yml` and the catalog are
untouched; `.github/workflows/baikal-spike.yml` is the only gate.

## Result

**It works, with one stand-in.** On x86_64, in a container, with Mesa's
software renderer:

| Run | Launcher | Screen |
| --- | --- | --- |
| First start, with the mce stand-in | stays up | first-run setup ("Language") |
| First-run marked done, with the stand-in | stays up | the default watch face, round |
| The same without the stand-in | stays up | black |

Checked at 384x384, the Pixel Watch 2's screen. Not checked: touch, the
crown, any app, arm64 or armv7, a real GPU, droidc itself or a watch.

## What it needs

- **A session bus and a system bus.** The shell registers
  `org.nemomobile.lipstick` and `org.nemomobile.compositor` on the system
  bus, so the bus policy has to allow that (`files/dbus-system.conf`).
  droidc gives a guest both buses.
- **A Wayland socket name of its own**, `--wayland-socket-name baikal-0`.
  Without it the shell tries to open the host's `WAYLAND_DISPLAY` as its own
  socket and aborts.
- **`QT_QPA_PLATFORM=wayland`** in place of AsteroidOS's `eglfs`.
- **A stand-in for mce.** The shell shows its window only once
  `com.nokia.mce` on the system bus answers `get_display_status` with `on`
  (`LipstickCompositor::reactOnDisplayStateChanges`).
  `build_files/baikal/shell/mce-stand-in.c` answers that and nothing else.
- **`/etc/asteroid/machine.conf`** saying the screen is round.

None of dsme, usb-moded, ngfd, sensorfw, timed or ConnMan has to run for the
shell to draw. Their libraries are linked in, and the shell logs their
absence and carries on (for example "Failed to get connman technologies").
What their absence breaks further in (alarms, haptics, the settings pages)
was not looked at.

Not a problem here but worth knowing: `timerfd_create(CLOCK_REALTIME_ALARM)`
is refused without `CAP_WAKE_ALARM`, so the ambient-mode timer is off, and
first-run tries to start a D-Bus service that isn't there.

## What it builds

`build_files/baikal/shell/components.tsv` lists 25 components in build order, each at the commit
AsteroidOS pins in [meta-asteroid](https://github.com/AsteroidOS/meta-asteroid)
(`META_ASTEROID_REV` in `build.sh`), with the patches its recipe lists:
`asteroid-launcher`, `qml-asteroid`, icons and wallpapers from AsteroidOS, and
the Nemo libraries and QML plugins from Sailfish OS. Debian supplies Qt 6.11,
KCalendarCore, libical and libaccounts-qt6.

Differences from AsteroidOS's own build:

- usb-moded is built without ConnMan support.
- `libusb-moded-qt`'s patch is left out: it only fixes a path in Yocto's
  sysroot.
- `-Werror` is dropped from the qmake projects, since forky's compiler and Qt
  are newer than the ones they were written for.
- mkcal builds against Debian's KCalendarCore, not Sailfish's fork.

## Size and memory

- The shell and its libraries added 1,374 files, 124 MB unpacked, as first
  measured: a debug-info build, unstripped, with headers and test programs.
  The stage now strips it and leaves those out.
- The launcher's resident memory was 210 to 290 MB. That includes the
  software renderer, so it says little about a watch with a GPU. The Pixel
  Watch 2 has about 570 MB available with a container running.

## Run it locally

```sh
docker build -f spikes/baikal/Containerfile -t localhost/baikal-spike .
docker run --rm -v "$PWD/out:/out" localhost/baikal-spike
```

The build takes about 12 minutes on four cores. `out/` gets a screenshot and
the logs of each run. `test.sh` passes when the first two runs draw and the
third doesn't.

## Files

| File | What it does |
| --- | --- |
| `Containerfile` | Runs the image's own build stage, and unpacks its result into a clean runtime image |
| `runtime.sh` | Debian packages for running it and for the test |
| `build_files/baikal/shell/` | The build stage the image shares: the components, `build.sh` (`build.sh <name>` for one, `FROM=<name>` to resume), `stage.sh` and the mce stand-in |
| `run-nested.sh` | One run: headless Weston as the host, both buses, the stand-in, the launcher, a screenshot |
| `test.sh` | The three runs and the pass condition |
| `files/` | The system bus policy for the nested test (droidc's bus needs none) |

## Where it went

The image is `baikal:forky-droidc`
([factory#398](https://github.com/Pinniped-OS/factory/issues/398),
[docs/debian.md](../../docs/debian.md#baikal-the-watch-image)). It uses the
build stage this spike proved, and this spike now runs that stage, so the
weekly run still says whether the shell builds and draws on forky.
