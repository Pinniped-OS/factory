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

## How long tags last

[Prune old images](../.github/workflows/prune-images.yml) runs daily and
deletes old versions from every package `images.toml` publishes
([prune_images.py](../.github/scripts/prune_images.py)). The defaults follow
Bluefin: 90 days, and keep the newest 7.

| What | Kept |
| --- | --- |
| Release tag and base alias (`harbor:45`, `harbor:fedora`) | Always |
| Any other tag that isn't a dated tag of an `images.toml` stream (`monk:forky`, `monk:forky-20261205`) | Always |
| Dated tags (`harbor:45-20261129`) | The newest 7 of each stream (`45`, `45-droidc`, `45-sdm845` are separate streams), whatever their age, and every one younger than 90 days |
| Anything created or updated in the last 90 days, tagged or not | Always |
| Per-arch manifests, nested indexes, cosign signatures (`sha256-<digest>.sig`), attestations and other referrers | As long as what they belong to is kept |
| Untagged manifests nothing kept points at, and signatures of digests that are gone | Deleted after 90 days |

Registries delete manifests, not tags, so a manifest goes only when every
tag on it may go. A pinned digest older than 90 days that no kept tag
points at will stop resolving; pin a release tag, or a dated tag among the
newest 7, to keep a digest around.

The job fails closed: if a listing or a manifest can't be read, a release
tag or alias is missing from the listing, or the GitHub Packages API and
the registry disagree on tags, it deletes nothing from that package.
Deletions run parents first (an index before its per-arch manifests, a
digest before its signatures), so a failed delete never leaves a tag that
pulls without its children or its signature.

Scheduled runs only log what they would delete until the `PRUNE_LIVE`
repository variable is `true`. `PRUNE_MAX_AGE_DAYS` and `PRUNE_KEEP`
change the policy (at least 7 days and 1 tag). A package with more than
`PRUNE_MAX_DELETE` (default 1000) deletions is refused and left as it is,
as a brake on a bad listing; raise it for a one-off backlog. A manual run is a dry run
unless `dry_run` is unticked. Deleting needs the factory repository to have
the Admin role under each package's "Manage Actions access".

The bring-up toolbox (`bringup`) and the Fedora base mirror
(`fedora-bootc`) aren't `images.toml` images, so nothing prunes them. The
mirror must keep every digest a commit of `images.toml` has pinned.

## When the daily build fails

[Build failure issues](../.github/workflows/build-failures.yml) reads each
scheduled build on `main` when it finishes
([build_failures.py](../.github/scripts/build_failures.py)). Each image tag
with a failed job (`monk:45-droidc (aarch64)`, `Publish monk:45-droidc`)
gets one issue labelled `build-failure`, titled `Daily build failing:
monk:45-droidc`. Failed jobs that build no one image (the matrix, the base
mirror, droidc, the catalog, the bring-up toolbox) share one issue,
`Daily build failing: shared jobs`. While the issue is open, each failing
day adds a comment instead of a new issue. The first scheduled build in
which every job for that image passes comments and closes it. Pull
request, merge queue, push and manual runs never open or close these
issues.

## Where the base shows up

- `images.toml`: `base` and `release` in `[defaults]` for the default
  base (Fedora). Another base has its own table, `[bases.debian]`, with its
  own `release`, pinned digest, arches and Containerfile, and an entry opts
  in with `base = "debian"`. Such an entry never takes the default base's
  settings, and the Fedora entries' tags don't change when it is added
  (`test_bases.py`).
- The catalog: each image has `base`, `release` and `aliases`
  ([catalog.md](catalog.md)).
- The image: the `io.github.pinniped-os.base` label, and `image-base` and
  `base-release` in `/usr/share/pinniped-os/image-info.json`.
  `fedora-version` stays there for readers that already use it.
