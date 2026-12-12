# System Image app

Recommendation for [factory#236](https://github.com/Pinniped-OS/factory/issues/236):
build one adaptive GTK 4/libadwaita app for installed graphical bootc systems.
Start with deployment status and restarting into an update, then add rollback
and seal switching. Put the app and the privileged helper in a
`pinniped-system-image` package in Pinniped-OS/packages. Factory selects the
images that ship it and tests the integrated update flow. A separate source
repository can wait until the app needs an independent release. Keep a single
UI for GNOME, Phosh and Plasma. Test focus and activation with touch, keyboard
and remote/controller input before adding the TV or handheld launchers.
[Libadwaita adaptive layouts](https://gnome.pages.gitlab.gnome.org/libadwaita/doc/main/adaptive-layouts.html)

## What existing tools cover

| Tool | What it can do here |
| --- | --- |
| Bazaar | Flatpak search, installation and updates. Harbor, Hooded and Ribbon already ship it. [Bazaar](https://apps.gnome.org/Bazaar/) |
| GNOME Software | Fedora 45 ships an optional rpm-ostree plugin. The plugin calls rpm-ostreed for deployment operations. The upstream plugin list has no dedicated bootc backend. [Fedora package](https://packages.fedoraproject.org/pkgs/gnome-software/gnome-software-rpm-ostree/) · [GNOME plugin list](https://github.com/GNOME/gnome-software/blob/main/plugins/meson.build) · [rpm-ostree plugin](https://github.com/GNOME/gnome-software/blob/main/plugins/rpm-ostree/gs-plugin-rpm-ostree.c) |
| Plasma Discover | Ringed ships Discover with Flatpak. Fedora 45 also offers an rpm-ostree backend, which reads deployments and talks to rpm-ostreed on the system bus. The upstream backend list has no dedicated bootc backend. [Fedora package](https://packages.fedoraproject.org/pkgs/plasma-discover/plasma-discover-rpm-ostree/) · [KDE backend list](https://github.com/KDE/discover/blob/master/libdiscover/backends/CMakeLists.txt) · [rpm-ostree backend](https://github.com/KDE/discover/blob/master/libdiscover/backends/RpmOstreeBackend/RpmOstreeBackend.cpp) |
| bootc | Provides versioned deployment status and commands to stage an update, queue a rollback or track a different reference. Its documented integration is CLI plus JSON. [bootc API](https://bootc.dev/bootc/bootc-api.7.html) |

The rpm-ostree plugins may see deployments on a compatible OSTree host
running rpm-ostreed. That is a different integration and leaves the Pinniped
rollback pause, published seal picker and target policy to implement. Keep
the existing app stores for Flatpaks. [Factory variants](variants.md) ·
[bootc status](https://bootc.dev/bootc/man/bootc-status.8.html)

## Status and actions

- Read `bootc status --json --format-version=1` to show the booted, staged
  and rollback entries. Show the image name, tracked tag and version when
  present, using the digest as a fallback build identifier. Show a queued
  rollback as the next boot even if the staged slot is empty. When there is
  no booted image, or the deployment is read-only or incompatible, disable
  operations and explain why. Selkie manages the lifecycle of droidc
  guests. Monk keeps the shell and login-message workflow.
  [bootc status](https://bootc.dev/bootc/man/bootc-status.8.html) ·
  [droidc overlay](droidc.md)
- Keep the existing update timer, notification and login message. Use
  `/run/pinniped-os/staged-update.json` as a prompt to refresh live status,
  since it contains only the staged image. Have the backend expose a
  structured pause state from the existing guard, using the marker only if
  it still matches the booted deployment. Label a normal stage, a seal
  switch and a queued rollback differently. Read the actual slots again
  after each operation and at the next boot. [Factory update flow](updates.md)
- Restart is a separate, explicit action. Open the desktop session's
  confirmation or confirm in-app before requesting an interactive logind
  reboot. Leave inhibitors and multi-user policy to the session or logind.
  Stage with `bootc upgrade` and queue with `bootc rollback`, without
  `--apply`. Show which staged deployment rollback will discard before
  confirming. If updates are paused, “Try the update again” should stage
  explicitly after confirmation and preserve the automatic pause if it
  fails. The guard already permits manual upgrade and resumes after a
  different image boots. [Factory update flow](updates.md) ·
  [bootc upgrade](https://bootc.dev/bootc/man/bootc-upgrade.8.html) ·
  [bootc rollback](https://bootc.dev/bootc/man/bootc-rollback.8.html) ·
  [logind](https://www.freedesktop.org/software/systemd/man/latest/org.freedesktop.login1.html)

The desktop and phone boards also show “What changed” and a “Verified”
badge. Link to release notes when a matching build has notes. Report
signature verification only when it was observed for the displayed image
and digest. The status JSON identifies deployments but cannot establish how
they were verified. Describe recovery as availability of the current
rollback entry. It can change on later updates, so avoid promising a fixed
retention period. Home and Flatpak data in persistent storage stay across
supported switches. Shell-specific options do not migrate, and rollback
does not rewind user data. [Desktop board](https://github.com/Pinniped-OS/branding/blob/e1be2ad2651da9e9559e5c8615fa84772865db75/design/Updates.html) ·
[Phone board](https://github.com/Pinniped-OS/branding/blob/e1be2ad2651da9e9559e5c8615fa84772865db75/design/PhoneUpdate.html) ·
[bootc filesystem](https://github.com/bootc-dev/bootc/blob/main/docs/src/bootc-filesystem.7.md)

## Host service and seal policy

Use a small system D-Bus service. The UI runs as the session user.
Provide a sanitized read-only status method and explicit mutating methods
for staging an update, queuing rollback and switching by catalog ID. Check a
separate polkit action for each mutation against the caller's unique bus
name. Require active local administrator authentication by default. Keep
reboot outside this service. Resolve targets and run fixed bootc commands
server-side with an argument vector and controlled environment. Clients
supply neither command-line flags nor filesystem paths or registry references.
Serialize operations with the timer, recheck the deployment after
authentication, and return a busy or changed-state result for overlapping
operations. Let bootc handle its own deployment locking and surface failures
from external CLI use. Report simple running/completed/failed states first.
[polkit](https://polkit.pages.freedesktop.org/polkit/polkit.8.html) ·
[bootc API](https://bootc.dev/bootc/bootc-api.7.html)

For switching, read the signed factory catalog using the packaged public
key. Start with explicitly tested pairs of published generic Fedora seals
on the same release and supported architecture. Match the booted image's
base, release and platform, and use the catalog's form factors plus the
tested-pair list to limit choices. A shared architecture is insufficient
for hardware overlays. Exclude droidc and defer cross-base, cross-release
and hardware-overlay switches until each path is tested. Require Pinniped's
container signature policy and use
`bootc switch --enforce-container-sigpolicy <catalog-release-ref>`. Treat
the release tag as a moving update stream and display the actual staged
digest after the operation. A digest-only tracking reference would prevent
future automatic updates. If the signed catalog or verification policy is
unavailable, disable switching and preserve local deployment status.
[Image catalog](catalog.md) · [Tag policy](tags.md) ·
[Factory signing policy](../README.md#signing) ·
[bootc switch](https://bootc.dev/bootc/man/bootc-switch.8.html)

## Delivery order

1. Pilot a status and restart screen on Harbor and Hooded. Test no staged
   update, an update staged by the timer, missing or invalid version
   metadata, dismissal and next-boot status. Exercise the same UI on Ringed
   for keyboard focus, Plasma restart and polkit integration before wider
   rollout.
2. Add authenticated rollback and manual restaging. In the VM, confirm
   staged replacement is disclosed, denial does not change deployments,
   reboot selects the queued deployment and the guard pauses automatic
   restaging. Confirm data in home persists.
3. Add the signed catalog picker for one tested pair, such as Harbor and
   Ringed. In both directions check staging with no automatic reboot,
   reboot into the target, retention of test files and Flatpak data,
   rollback to the previous seal and ordinary updates on the target
   stream. Reject an invalid catalog, an unsupported architecture and
   an overlay mismatch before running bootc.
