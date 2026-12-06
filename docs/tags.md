# Tags

Every image the factory publishes carries four tags. The rules live in
`.github/scripts/tags.py`, which CI (`matrix.py`), the catalog
(`catalog.py`) and promotion (`promote.py`) all use, and `test_tags.py`
checks them on every pull request.

| Tag | Example | Moves? |
| --- | --- | --- |
| `<image>:<release>[-<platform>]` | `harbor:45`, `monk:45-droidc` | Stable: when a build is promoted |
| `<image>:<base>[-<platform>]` | `harbor:fedora`, `monk:fedora-droidc` | Stable, with the release tag; follows the base's next release |
| `<image>:<release>[-<platform>]-testing` | `harbor:45-testing`, `hooded:45-sdm845-testing` | On every build from `main` |
| `<image>:<release>[-<platform>]-<YYYYMMDD>` | `harbor:45-20261129` | Never (a second build the same day replaces it) |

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
- Stable as a word. Stable is the release tag itself, so nothing
  installed has to rebase. The only channel word is `testing`, and it goes
  after the whole release tag, so it always names the release and with it
  the base: `harbor:45-testing` is Fedora 45, and a Debian image's
  `monk:forky-testing` can't be mistaken for Debian's own testing suite.
  Overlays are one word, so `45-sdm845-testing` can't read as an overlay
  called `sdm845-testing`, and `testing` is reserved, so it can't be an
  overlay or a release.

## Testing and stable

Every build on `main` (pushes, the daily rebuild, manual runs) publishes
its multi-arch index, signed, to the testing tag and the dated tag only
(`harbor:45-testing`, `harbor:45-20261205`). The promote job in the same
run then points the stable tags, the release tag and its alias (`harbor:45`,
`harbor:fedora`), at that same index digest
([promote.py](../.github/scripts/promote.py)). That is a retag in the same
repository, not a rebuild, so the signature, the per-architecture
signatures and every attestation on those digests carry over. Before it
moves anything, promote.py checks that cosign verifies the index and each
architecture with `keys/cosign.pub`, that the index covers exactly the
image's architectures, and that each architecture's
`org.opencontainers.image.version` label is a build of that stream
(`45-sdm845.<date>` for `hooded:45-sdm845`); after, it reads every tag back
and checks its digest and signature.

Dated tags are stamped when a build is published, as before, so a dated
tag names one build whether or not it reached stable. The release notes
compare dated tags, so they describe what was built that day; with
promotion automatic, that is also what reached stable.

A build is promoted when the promotion gate passes, which is the promote
job's `needs` in `build.yml`. Today that is every build job (with the
image's build-time checks and, for droidc tags, the droidc gate) and that
image's own publish and signature. One image failing to publish or promote
doesn't hold back the others. The VM jobs are in the gate too: nothing is
promoted from a run whose Monk didn't boot in a VM (factory#29), or didn't
survive a `bootc switch` from the published Monk and a rollback
(factory#184). Those test Monk on x86_64 only until factory#183 boots the
other images, so for them stable still moves on every green run on `main`;
what changes is that every build is on `-testing` first and stable can be
held and rolled back.

### Following testing

To test builds before they reach stable, switch to the testing twin of the
tag you follow, and back the same way:

```bash
sudo bootc switch ghcr.io/pinniped-os/harbor:45-testing
sudo bootc switch ghcr.io/pinniped-os/harbor:45
```

Testing tags are signed like every other tag. Aliases have no testing twin:
when the factory moves to 46, switch to `46-testing`.

### Holding promotion

The `PROMOTE_HOLD` repository variable stops automatic promotion:

| `PROMOTE_HOLD` | What happens on `main` |
| --- | --- |
| unset or empty | Every image is promoted when the gate passes |
| `hooded:45-sdm845 harbor:45` | Those stable tags stay put; the rest are promoted |
| `all` | No stable tag moves; builds still publish to testing |

Any word that isn't `all` or a published stable tag makes every promote
job fail, so a typo never quietly releases a hold: no stable tag moves until
it is fixed, while builds still reach testing and pull requests still
merge. Held tags move only through the
[Promote or roll back](../.github/workflows/promote.yml) workflow, which
promotes by hand (source: the testing tag) after a soak, or rolls back.

### Rolling back

When a bad build has reached stable:

1. Hold it: add the stable tag (`hooded:45-sdm845`), or `all`, to
   `PROMOTE_HOLD` under Settings, Secrets and variables, Actions,
   Variables. Otherwise the next build, even the daily rebuild of the same
   commit, promotes it again, and the rollback workflow refuses to run.
2. Run **Promote or roll back** from `main` with the target
   (`hooded:45-sdm845`), the source (a dated tag such as
   `45-sdm845-20261201`, or an index digest) and the target again as
   confirmation. Tick dry run first to see the plan.
3. It moves the release tag and the alias, checks the signature before and
   after, and writes what they pointed at before and after to the job
   summary, so the step can be undone with the old digest.
4. Fix the build. Once the fix is on testing and looks right, promote it
   by hand (source: the testing tag) or clear `PROMOTE_HOLD`.

A rollback reaches as far back as the dated tags go. Once pruning
(factory#39) runs, that is the newest 7 dated tags of each stream and every
one younger than 90 days. Every dated tag published so far (from
2026-11-28 on) carries the version label and the recursive signature
promote.py checks; one that didn't would be refused.

The catalog names the old digest until the next Build images run publishes
it again; run Build images by hand to refresh it sooner. Installed systems
follow the tag's digest: bootc's documentation describes no version ordering
for tags, so `bootc upgrade` sees the rolled-back digest as a new image and
stages it like any update (not yet tested on a device). A machine that
can't wait can `bootc rollback` to its previous deployment.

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

- `images.toml`: `base` in `[defaults]` (or per entry) with `release`.
- The catalog: each image has `base`, `release` and `aliases`
  ([catalog.md](catalog.md)).
- The image: the `io.github.pinniped-os.base` label, and `image-base` and
  `base-release` in `/usr/share/pinniped-os/image-info.json`.
  `fedora-version` stays there for readers that already use it.
