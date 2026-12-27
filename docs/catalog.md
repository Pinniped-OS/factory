# The image catalog

CI publishes a signed list of every Pinniped OS image, for Selkie's image
picker and anything else that offers the images (factory#46).

## Where it is

It is the asset set of the rolling `catalog` release, replaced on every
publish from `main` (pushes, the daily rebuild and manual runs):

- https://github.com/Pinniped-OS/factory/releases/download/catalog/catalog.json
- https://github.com/Pinniped-OS/factory/releases/download/catalog/catalog.json.sig
- https://github.com/Pinniped-OS/factory/releases/download/catalog/catalog.json.bundle

No sign-in is needed. The catalog job only runs after every tag has been
published and signed, so a failed build leaves the last good catalog in place.

## What is in it

`.github/scripts/catalog.py` writes it from `images.toml`:

```json
{
  "schema": 1,
  "generated": "2026-11-28T10:00:00Z",
  "source": "https://github.com/Pinniped-OS/factory",
  "revision": "<factory commit>",
  "registry": "ghcr.io/pinniped-os",
  "release": "45",
  "key": "https://raw.githubusercontent.com/Pinniped-OS/factory/main/keys/cosign.pub",
  "images": [
    {
      "id": "harbor-droidc",
      "repo": "harbor",
      "tag": "45-droidc",
      "ref": "ghcr.io/pinniped-os/harbor:45-droidc",
      "digest": "sha256:…",
      "base": "fedora",
      "release": "45",
      "aliases": ["fedora-droidc"],
      "pretty_name": "Harbor",
      "description": "…",
      "platform": "droidc",
      "form_factors": ["foldable", "tablet", "desktop", "xr", "car"],
      "any_device": false,
      "arches": ["aarch64", "x86_64"],
      "signed": true,
      "session": "screencast"
    }
  ]
}
```

- `form_factors` uses Selkie's device classes, lowercased: phone, foldable,
  tablet, desktop, xr, tv, car, watch. An empty list (`any_device: true`)
  means any device. Overlays take their repo's list.
- `digest` is the multi-arch index digest as published, so a client can pull
  by digest and know it got what the catalog named.
- `base` and `release` say what the image is built on, and `aliases` lists
  the floating tags that point at the same index ([tags.md](tags.md)). A
  picker that wants the current release of a base can pull
  `<repo>:<alias>`. The top-level `release` is the default base's release.
- `arches` lists what the index holds, by these names: `x86_64`, `aarch64`
  and, on some Debian images, `armv7` (32-bit ARM, `linux/arm/v7`). A 32-bit
  device can only pull an image that lists `armv7`.
- `platform` is `null` for bootc tags and `"droidc"` for tags made to run
  under droidc. Only droidc tags carry `session`: `none`, `screencast` or
  `wayland`, the session the droidc gate started before the tag published.
- New fields may be added within schema 1. A change that breaks readers
  bumps `schema`.

## Checking it

The signature is made with the factory key, the same `keys/cosign.pub` that
signs the images and that droidc trusts for `ghcr.io/pinniped-os/*`.

With cosign:

```sh
cosign verify-blob --key cosign.pub --bundle catalog.json.bundle catalog.json
```

Offline, with only the public key: `catalog.json.sig` is a base64 ECDSA P-256
signature over the SHA-256 of `catalog.json`'s exact bytes.

```sh
base64 -d catalog.json.sig > sig.der
openssl dgst -sha256 -verify cosign.pub -signature sig.der catalog.json
```

A client should keep a built-in list for when the catalog can't be fetched or
doesn't verify, and never use a catalog that fails the check.

## The droidc gate

Every `-droidc` tag is built into a registry on the runner and started under
droidc by `tests/droidc-gate.sh` before it is pushed to ghcr.io (factory#45).
The gate unpacks the tag with `droidc switch`, checks the session `droidc
session show` finds, opens a login shell as an unprivileged user and checks
brew, `$BROWSER` and the dev tools, then starts the session: Harbor's GNOME
through droidc's screencast bridge (one frame must come out), Hooded's Phosh
and Harp's, Ringed's and Elephant's Plasma nested in Selkie's own compositor, built for Linux,
which must show a desktop at a phone's size. The droidc and the compositor
it uses are built from the commits in `tests/droidc.ref` and
`tests/selkie.ref`. After publishing, CI also checks that droidc's default
policy accepts each published `-droidc` tag (`switch --verify-only`).

The script takes any reference, so droidc's own e2e jobs can run it against
the published tags: `tests/droidc-gate.sh ./droidc ghcr.io/pinniped-os/harbor:45-droidc screencast`.
