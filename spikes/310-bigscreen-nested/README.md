# factory#310: Elephant and Leopard with no GPU

Throwaway; not for merge. Results are on the issue. Each script runs as root inside a disposable x86_64 container of the
image named below, with no `/dev/dri`.

| Script | Container |
|---|---|
| `run-in-selkie-compositor.sh 'CMD'` | `elephant:45`, with Selkie's `selkie-compositor-headless` copied to `/usr/local/bin/selkie-headless`, plus `dbus-daemon`; make user `u` (home `/var/tmp/u`), `/run/u` first |
| `elephant-in-sway.sh` | the same container, plus `sway grim` |
| `elephant-kwin-virtual.sh` | `elephant:45` |
| `leopard-gamescope.sh` | `leopard:45`, set up like the first row |
| `debian-forky-bigscreen-in-sway.sh` | `debian:trixie-slim`, switched to forky by the script |

`bigscreen-6.7.4-no-gpu.png` is the last script's screenshot.
