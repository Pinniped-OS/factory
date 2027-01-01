# Pinniped OS's own packages

Most of what an image installs is Fedora's. What Fedora doesn't ship is
built in [Pinniped-OS/packages](https://github.com/Pinniped-OS/packages),
which holds the RPM specs. Its `Publish RPMs` workflow builds every package
for x86_64 and aarch64 and publishes the result to GitHub Packages as
`ghcr.io/pinniped-os/packages:f45`.

GitHub Packages has no RPM registry, so the repository travels as a
container image. The image is `FROM scratch` and holds one thing: a dnf
repository in `/repo` (the RPMs and their `repodata`), for the
architecture it was pulled for. It is not a system and nothing runs from
it.

## How an image uses it

An image that needs these packages sets `packages = true` in `images.toml`:

```toml
[images.caspian]
packages = true
```

The `Containerfile` then mounts the repository at
`/var/cache/pinniped-packages` while that image's `build_files/<name>/`
scripts (and a platform overlay's) run. A script installs from it with
`pinniped_dnf`, which is `dnf` with the repository added for that one
command:

```bash
source "${CTX}/build_files/pinniped-packages.sh"
pinniped_dnf -y install luna-next-cardshell
```

The mount is gone when the step ends. No repository file is left in the
image, so a running system never tries to reach it; like everything else
in a bootc image, these packages are updated by the next image.

Images without `packages = true` get an empty directory in its place, and
their builds never pull the repository image.

Today Caspian and Nanophoca use it ([variants.md](variants.md)).

## The pin

`Containerfile` names the repository by digest:

```dockerfile
ARG PINNIPED_PACKAGES=ghcr.io/pinniped-os/packages:f45@sha256:...
```

Every run of `Publish RPMs` rebuilds every package, so `f45` moves often
and two runs never give the same bytes. The digest makes a factory build
repeatable, and it is what the image's trust in these packages rests on:
the RPMs are not signed, so `pinniped_dnf` turns the signature check off
for this repository only. Fedora's own packages are checked as always.

Renovate opens a pull request when `f45` moves (`renovate.json`). That pull
request builds every image that uses the repository, so a new package set
reaches a published image only after it has built there.

To build against other RPMs, such as a pull request's from
Pinniped-OS/packages, make an image of your own and pass it:

```bash
# repo/ holds the RPMs; createrepo_c repo
printf 'FROM scratch\nCOPY repo /repo\n' > Containerfile.packages
podman build -f Containerfile.packages -t localhost/packages:test .
podman build --build-arg PINNIPED_PACKAGES=localhost/packages:test \
    --build-arg PINNIPED_PACKAGES_USE=repo \
    --build-arg IMAGE_NAME=caspian --target bootc -t localhost/caspian:45 .
```

## What it costs

- **Qt.** The LuneOS compositor uses Qt's private API, so its RPM only
  installs on the exact Qt it was built with. When Fedora updates Qt, the
  packages have to be rebuilt and the pin moved before Caspian builds
  again; until then Caspian's build fails at `pinniped_dnf` with an
  unsatisfied dependency, and the published image stays as it was
  (Pinniped-OS/packages#77).
- **One Fedora release.** The tag is per release (`f45`). A new release in
  `images.toml` needs the packages built for it first.
