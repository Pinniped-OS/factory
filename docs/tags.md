# Tags

Every image the factory publishes carries three tags. The rules live in
`.github/scripts/tags.py`, which CI (`matrix.py`) and the catalog
(`catalog.py`) both use, and `test_tags.py` checks them on every pull
request.

| Tag | Example | Moves? |
| --- | --- | --- |
| `<image>:<release>[-<platform>]` | `harbor:45`, `monk:45-droidc` | Rebuilt daily on the same release |
| `<image>:<release>[-<platform>]-<YYYYMMDD>` | `harbor:45-20261129` | Never |
| `<image>:<base>[-<platform>]` | `harbor:fedora`, `monk:fedora-droidc` | Follows the base's next release |

## The release word

`<release>` is the base's own word for a release, the way its registry tags
it:

| Base | Word | Example |
| --- | --- | --- |
| Fedora | the release number | `45` |
| Debian | the suite codename | `forky` |
| CentOS Stream | `stream` and the number | `stream10` |

The words of different bases never look alike, so a tag names its base
without a prefix, and every Fedora tag published before Debian joined keeps
its meaning. Debian's version number is never used: `14` would read as a
Fedora release, and Debian only gives a suite its number when it releases,
while the codename is fixed from the start.

`tags.py` refuses a release word that another base could also claim, a
word reserved for channels or aliases (`fedora`, `debian`, `centos`,
`latest`, `testing`, `stable`, `next`, `spike`), and an overlay suffix that
isn't a plain lowercase word.

## The base alias

`<image>:<base>[-<platform>]` points at the same index as the release tag
the factory builds now. `harbor:fedora` is `harbor:45` until the factory
moves to 46. Clients that want "the current Fedora Harbor" without
hardcoding the number use the alias; clients that want to stay put pin the
release tag or the digest. Only one release per base and image can hold an
alias, so CI fails if two entries in `images.toml` would claim it.

## What is not in a tag

- Architecture. Each tag is a multi-arch index, so `monk:forky` covers
  every architecture the Debian lane builds, armhf included.
- Channels. Testing and promotion (factory#31) will need their own tags;
  they must not reuse a reserved word as a release, and they must say which
  base they belong to.

## Where the base shows up

- `images.toml`: `base` in `[defaults]` (or per entry) with `release`.
- The catalog: each image has `base`, `release` and `aliases`
  ([catalog.md](catalog.md)).
- The image: the `io.github.pinniped-os.base` label, and `image-base` and
  `base-release` in `/usr/share/pinniped-os/image-info.json`.
  `fedora-version` stays there for readers that already use it.
