# Updates and rollbacks

Pinniped OS checks for a new image in the background
(`bootc-fetch-apply-updates.timer`, an hour after boot and then about every
eight hours), downloads it and stages it. The new image starts on your next
reboot. Pinniped OS never reboots for you.

## Update ready

When an update has been staged, Pinniped OS says so, once per staged
image:

- In graphical sessions (GNOME on Harbor, Phosh on Hooded, Plasma on
  Ringed, and the other desktops), a notification says "Update ready.
  Restart to finish updating to Pinniped OS Harbor 45.20261206." Its
  Restart button opens the desktop's own restart dialog (or restarts
  straight away where there is none); dismiss it to restart later. You
  get it once for each staged image, not at every login.
- On every image, including Monk, the login message says the same, until
  you restart.

To check by hand:

```bash
/usr/libexec/pinniped-os/update-notify status
```

How it works: whenever ostree stages a deployment (an automatic update, a
manual `bootc upgrade` or a `bootc switch`) or drops one,
`pinniped-update-staged.path` starts `pinniped-update-staged.service`,
which also runs after each automatic update. It reads `bootc status` and
writes what is staged to `/run/pinniped-os/staged-update.json` and the
login message to `/run/motd.d/40-pinniped-update-staged`, or removes both
when nothing is staged. In each graphical session, the user units
`pinniped-update-notify.path` and `.service` show the notification with
`notify-send` (libnotify, in every image) through the freedesktop
notification service, at login and whenever that file changes. The image
you were last notified about is kept in
`~/.local/state/pinniped-os/notified-update`; delete it to be notified
again.

`bootc status` shows what is running (booted), what starts on the next
reboot (staged) and the image you had before (rollback).

## Going back with `bootc rollback`

If an update breaks something, go back to the image you had before:

```bash
sudo bootc rollback
sudo reboot
```

After that, the next automatic update would normally download the same
image you just left, and it would start again on the next reboot. To stop
that, Pinniped OS pauses automatic updates after a rollback:

- The login message (and `journalctl -u pinniped-update-guard`) says that
  automatic updates are paused, and which image you rolled back from.
- Automatic updates stay paused while the image you rolled back from (or
  the one you're on) is still the newest one published.
- They start again by themselves as soon as a newer image is published.
- Between `bootc rollback` and the reboot, automatic updates are skipped
  too, so a new image can't jump in front of the rollback.

To check:

```bash
/usr/libexec/pinniped-os/update-guard status
```

To start automatic updates again now, without waiting for a newer image:

```bash
sudo /usr/libexec/pinniped-os/update-guard resume
```

`sudo bootc upgrade` still works while updates are paused: running it
yourself is your choice. If nothing newer has been published, it downloads
and stages the image you rolled back from. Once you boot another image (by
an upgrade or a `bootc switch`), the pause ends.

## How it works

`bootc upgrade` only compares what the registry has with the booted and the
staged image, not with the rollback image, so it can't tell that you just
left the image it is about to download.

- `pinniped-update-guard.service` runs at every boot. It records the booted
  and rollback image digests in `/var/lib/pinniped-os/last-boot.json`. If
  this boot's booted image was the last boot's rollback image, and the other
  way around, the boot is the result of a rollback: it writes
  `/var/lib/pinniped-os/updates-paused.json` and the login message in
  `/run/motd.d/50-pinniped-updates-paused`.
- `bootc-fetch-apply-updates.service` runs `update-guard check` first (an
  `ExecCondition=`). While paused, it asks the registry (with `skopeo`) what
  the booted image's reference points at now. If that's the image you rolled
  back from or the one you're on, or if the registry can't be reached, the
  update is skipped for this run. Anything else ends the pause and the
  update goes ahead.

The pause is noticed by the image you roll back to, so it needs that image
to have the guard: rolling back to an image from before it was added
doesn't pause updates. The image you roll back from must have run the guard
too, so there is a boot to compare with.
