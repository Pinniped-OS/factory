#!/usr/bin/env python3
"""Prune old dated tags and unreachable manifests from ghcr.io (factory#39).

The retention policy is in docs/tags.md. In short, for each package (each
`repo` in images.toml with something published), a version is kept when:

- it carries a tag that is not a dated tag of a known stream and not a
  signature or referrer tag: the release tag, the base alias, and any tag
  this script doesn't recognise (monk:forky from the armhf spike, say);
- it is one of the newest KEEP dated tags of its stream (`45`, `45-droidc`,
  `45-sdm845`), whatever their age;
- it was created or updated after the cutoff, tagged or not;
- something kept needs it: a child manifest of a kept index (recursively),
  a cosign signature or attestation tag (`sha256-<digest>.sig`, `.att`,
  `.sbom`, or a bare `sha256-<digest>` referrers index) of a kept digest, or
  a manifest whose OCI `subject` is a kept digest.

Everything else is deleted: dated tags past the cutoff beyond the newest
KEEP, old untagged manifests nothing kept points at, and the signatures of
digests that are deleted or already gone.

GitHub deletes package versions (manifests), not tags, so a version is
deleted only when every tag on it may go. The script fails closed: a failed
listing, a manifest it can't fetch, a digest that doesn't match, a release
tag or alias missing from the listing, or a listing that disagrees with the
registry's own tag list aborts that package with nothing deleted.

Deletion runs parents first: an index before its children, a digest before
its signatures. If deleting one fails, nothing it points at is deleted, so a
tag that survives a failed delete still pulls and still verifies.

Usage: prune_images.py [--delete] [--max-age-days N] [--keep N]
                       [--max-delete N] [--org ORG] [images.toml]
Without --delete it is a dry run: it prints what it would delete.
GH_TOKEN (packages: write to delete) and GITHUB_ACTOR come from the
environment.
"""

import argparse
import base64
import contextlib
import hashlib
import http.client
import io
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path

import matrix

# cosign's tag scheme for signatures (.sig), attestations (.att) and SBOMs
# (.sbom), and the OCI referrers tag fallback (no suffix).
REFERRER_TAG = re.compile(r"sha256-([0-9a-f]{64})(?:\..+)?")
# tags.dated_tag(): <release>[-<platform>]-YYYYMMDD.
DATED_TAG = re.compile(r"(?P<stream>.+)-(?P<date>[0-9]{8})")
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")

MANIFEST_TYPES = ", ".join([
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.docker.distribution.manifest.v2+json",
])

# Floors the inputs can't go under.
MIN_AGE_DAYS = 7
MIN_KEEP = 1

FETCH_WORKERS = 16

# Reads (GET, HEAD) are retried on timeouts, connection errors, 429 and 5xx.
ATTEMPTS = 4
MAX_WAIT = 30  # seconds, also the cap on a server's Retry-After


class PlanError(RuntimeError):
    """Something is off; delete nothing from this package."""


@dataclass
class Version:
    id: int
    digest: str
    tags: list
    created: datetime
    updated: datetime


@dataclass
class Plan:
    keep: dict = field(default_factory=dict)    # digest -> reason
    delete: dict = field(default_factory=dict)  # digest -> reason
    versions: dict = field(default_factory=dict)  # digest -> Version
    # digest -> digests that must be deleted first (its parents and subject).
    blockers: dict = field(default_factory=dict)


def classify(tag, streams):
    """("referrer", digest), ("dated", stream, date) or ("stable",)."""
    m = REFERRER_TAG.fullmatch(tag)
    if m:
        return ("referrer", "sha256:" + m.group(1))
    m = DATED_TAG.fullmatch(tag)
    if m and m.group("stream") in streams:
        try:
            day = datetime.strptime(m.group("date"), "%Y%m%d").date()
        except ValueError:
            return ("stable",)
        return ("dated", m.group("stream"), day)
    return ("stable",)


def children(manifest):
    """Digests a manifest points at as manifests: an index's entries."""
    return [entry["digest"] for entry in manifest.get("manifests") or []]


def subject(manifest):
    return (manifest.get("subject") or {}).get("digest")


def plan(versions, manifests, streams, required, cutoff, keep):
    """Decide what to keep and what to delete in one package.

    versions   every Version in the package
    manifests  digest -> parsed manifest, for every version
    streams    release tags whose dated tags may be pruned ({"45", "45-droidc"})
    required   tags that must be in the listing (release tags and aliases)
    cutoff     datetime: anything created or updated after it is kept
    keep       newest dated tags kept per stream, whatever their age
    """
    if not versions:
        raise PlanError("the package has no versions")
    if keep < MIN_KEEP:
        raise PlanError(f"keep must be at least {MIN_KEEP}")
    result = Plan()
    for v in versions:
        if not DIGEST.fullmatch(v.digest):
            raise PlanError(f"version {v.id} has no sha256 digest: {v.digest!r}")
        if v.digest in result.versions:
            raise PlanError(f"{v.digest} is listed twice")
        if v.digest not in manifests:
            raise PlanError(f"no manifest for {v.digest}")
        result.versions[v.digest] = v
    listed = {t for v in versions for t in v.tags}
    missing = sorted(set(required) - listed)
    if missing:
        raise PlanError(f"tags missing from the listing: {missing}")

    # Who points at whom, inside this package.
    referrers = {}  # subject digest -> referrer digests
    for v in versions:
        for tag in v.tags:
            kind = classify(tag, streams)
            if kind[0] == "referrer":
                referrers.setdefault(kind[1], set()).add(v.digest)
                result.blockers.setdefault(v.digest, set()).add(kind[1])
        s = subject(manifests[v.digest])
        if s:
            referrers.setdefault(s, set()).add(v.digest)
            result.blockers.setdefault(v.digest, set()).add(s)
        for child in children(manifests[v.digest]):
            result.blockers.setdefault(child, set()).add(v.digest)

    # Roots.
    dated = {}  # stream -> [(date, tag, digest)]
    for v in versions:
        if v.created > cutoff or v.updated > cutoff:
            result.keep.setdefault(v.digest, "younger than the cutoff")
        for tag in v.tags:
            kind = classify(tag, streams)
            if kind[0] == "stable":
                result.keep.setdefault(v.digest, f"tagged {tag}")
            elif kind[0] == "dated":
                dated.setdefault(kind[1], []).append((kind[2], tag, v.digest))
    for stream, entries in dated.items():
        entries.sort(reverse=True)
        for i, (day, tag, digest) in enumerate(entries):
            if i < keep:
                result.keep.setdefault(digest, f"{tag} is one of the newest {keep} of {stream}")
            elif day > cutoff.date():
                result.keep.setdefault(digest, f"{tag} is younger than the cutoff")

    # Everything a kept version needs.
    queue = list(result.keep)
    while queue:
        digest = queue.pop()
        needed = list(children(manifests[digest])) + sorted(referrers.get(digest, ()))
        for other in needed:
            if other in result.versions and other not in result.keep:
                result.keep[other] = f"needed by {digest}"
                queue.append(other)

    for v in versions:
        if v.digest in result.keep:
            continue
        kinds = [classify(t, streams) for t in v.tags]
        if any(k[0] == "dated" for k in kinds):
            reason = "dated tag past the cutoff and not among the newest kept"
        elif any(k[0] == "referrer" for k in kinds) or subject(manifests[v.digest]):
            reason = "signature or referrer of a digest that is not kept"
        else:
            reason = "untagged and not needed by anything kept"
        result.delete[v.digest] = reason
    return result


def execute(result, delete):
    """Delete result.delete, parents and subjects first.

    delete(version) raises on failure. A version is only deleted once every
    version that points at it (an index listing it, the digest it signs) is
    gone, so a failed delete leaves everything under it in place. Returns
    (deleted digests, {digest: error}).
    """
    remaining = set(result.versions)
    pending = set(result.delete)
    deleted, failed = [], {}
    while pending:
        ready = sorted(
            d for d in pending
            if not (result.blockers.get(d, set()) & remaining) - {d}
        )
        if not ready:
            for d in sorted(pending):
                failed[d] = "not deleted: something that points at it is still there"
            break
        for d in ready:
            pending.discard(d)
            try:
                delete(result.versions[d])
            except Exception as e:  # noqa: BLE001 - reported, and blocks its dependents
                failed[d] = str(e)
                continue
            remaining.discard(d)
            deleted.append(d)
    return deleted, failed


# --- GitHub and registry I/O -------------------------------------------------


def _wait(attempt, error):
    """Seconds to wait after failed attempt number `attempt`: Retry-After, else 1, 2, 4."""
    retry_after = error.headers.get("Retry-After") if isinstance(error, urllib.error.HTTPError) else None
    try:
        wait = float(retry_after) if retry_after else 2 ** (attempt - 1)
    except ValueError:  # an HTTP date: fall back to the backoff
        wait = 2 ** (attempt - 1)
    return min(max(wait, 0), MAX_WAIT)


def _request(url, headers=None, method="GET", data=None):
    # Only idempotent reads are retried. A DELETE that timed out may or may
    # not have happened, and a retry would then see a 404, so it is not retried.
    attempts = ATTEMPTS if method in ("GET", "HEAD") else 1
    for attempt in range(1, attempts + 1):
        req = urllib.request.Request(url, headers=headers or {}, method=method, data=data)
        try:
            with urllib.request.urlopen(req, timeout=60) as response:
                return response.read(), response.headers
        except urllib.error.HTTPError as e:
            if e.code != 429 and e.code < 500 or attempt == attempts:
                raise
            error = e
        except (OSError, http.client.HTTPException) as e:  # timeouts, URLError, resets, short reads
            if attempt == attempts:
                raise
            error = e
        wait = _wait(attempt, error)
        print(f"::warning::{method} {url.split('?')[0]}: {error}; retrying in {wait:g}s ({attempt}/{attempts - 1})")
        time.sleep(wait)


def _next_link(headers):
    for part in (headers.get("Link") or "").split(","):
        m = re.search(r'<([^>]+)>;\s*rel="next"', part)
        if m:
            return m.group(1)
    return None


def _parse_time(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def list_versions(org, package, token):
    url = (f"https://api.github.com/orgs/{urllib.parse.quote(org)}/packages/container/"
           f"{urllib.parse.quote(package)}/versions?per_page=100&state=active")
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    versions = []
    while url:
        body, response_headers = _request(url, headers)
        for item in json.loads(body):
            versions.append(Version(
                id=item["id"],
                digest=item["name"],
                tags=list(item.get("metadata", {}).get("container", {}).get("tags") or []),
                created=_parse_time(item["created_at"]),
                updated=_parse_time(item["updated_at"]),
            ))
        url = _next_link(response_headers)
    return versions


def delete_version(org, package, token, version):
    url = (f"https://api.github.com/orgs/{urllib.parse.quote(org)}/packages/container/"
           f"{urllib.parse.quote(package)}/versions/{version.id}")
    _request(url, {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
    }, method="DELETE")


class Registry:
    """Read-only OCI distribution client for one repository."""

    def __init__(self, host, repository, user="", password=""):
        self.host, self.repository = host, repository
        self.basic = {}
        if user and password:
            self.basic["Authorization"] = "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()
        self.token = self._token()

    def _token(self):
        scope = urllib.parse.quote(f"repository:{self.repository}:pull")
        body, _ = _request(f"https://{self.host}/token?scope={scope}&service={self.host}", self.basic)
        return json.loads(body)["token"]

    def _get(self, url, accept=None):
        for attempt in (1, 2):
            headers = {"Authorization": f"Bearer {self.token}"}
            if accept:
                headers["Accept"] = accept
            try:
                return _request(url, headers)
            except urllib.error.HTTPError as e:
                # Registry tokens are short-lived; a long run renews once.
                if e.code != 401 or attempt == 2:
                    raise
                self.token = self._token()

    def tags(self):
        url = f"https://{self.host}/v2/{self.repository}/tags/list?n=1000"
        found = []
        while url:
            body, headers = self._get(url)
            found += json.loads(body).get("tags") or []
            link = _next_link(headers)
            url = urllib.parse.urljoin(f"https://{self.host}", link) if link else None
        return found

    def manifest(self, digest):
        body, _ = self._get(f"https://{self.host}/v2/{self.repository}/manifests/{digest}", MANIFEST_TYPES)
        actual = "sha256:" + hashlib.sha256(body).hexdigest()
        if actual != digest:
            raise PlanError(f"{digest} came back as {actual}")
        return json.loads(body)


def packages(path="images.toml"):
    """{repo: (registry, streams, required tags)} for every published repo."""
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        matrix.main(path)
    lines = out.getvalue().splitlines()
    merge = json.loads(lines[1].removeprefix("merge="))["include"]
    # Bootable Debian images are tagged by their own job (publish-debian).
    merge += json.loads(lines[3].removeprefix("debian_merge="))["include"]
    result = {}
    for entry in merge:
        registry, streams, required = result.setdefault(entry["image"], (entry["registry"], set(), set()))
        if registry != entry["registry"]:
            sys.exit(f"{entry['image']}: published to two registries")
        streams.add(entry["tag"])
        required.update({entry["tag"], entry["alias"]})
    return result


def describe(v):
    tags = ",".join(sorted(v.tags)) or "-"
    return f"{v.digest} tags={tags} created={v.created:%Y-%m-%d} id={v.id}"


def prune_package(repo, registry, streams, required, args, token, actor, summary):
    host, _, namespace = registry.partition("/")
    org = args.org or namespace
    print(f"::group::{registry}/{repo}")
    try:
        versions = list_versions(org, repo, token)
        client = Registry(host, f"{namespace}/{repo}", actor, token)
        registry_tags = set(client.tags())
        api_tags = {t for v in versions for t in v.tags}
        if registry_tags != api_tags:
            raise PlanError(
                "the Packages API and the registry disagree on tags: "
                f"only in the API {sorted(api_tags - registry_tags)[:10]}, "
                f"only in the registry {sorted(registry_tags - api_tags)[:10]}")
        # Every version's manifest, in parallel: a package holds thousands.
        # Any failure raises here and aborts the package.
        with ThreadPoolExecutor(FETCH_WORKERS) as pool:
            fetched = pool.map(client.manifest, [v.digest for v in versions])
            manifests = dict(zip([v.digest for v in versions], fetched))
        cutoff = datetime.now(timezone.utc) - timedelta(days=args.max_age_days)
        result = plan(versions, manifests, streams, required, cutoff, args.keep)
    except (PlanError, OSError, http.client.HTTPException, KeyError, ValueError) as e:
        print(f"::error::{registry}/{repo}: {e}; deleting nothing")
        print("::endgroup::")
        summary.append(f"| {repo} | - | - | aborted: {e} |")
        return False

    print(f"{len(result.versions)} versions: keeping {len(result.keep)}, deleting {len(result.delete)}")
    for digest, reason in sorted(result.delete.items(), key=lambda kv: result.versions[kv[0]].created):
        print(f"{'delete' if args.delete else 'would delete'} {describe(result.versions[digest])}: {reason}")
    ok = True
    if len(result.delete) > args.max_delete:
        print(f"::error::{registry}/{repo}: {len(result.delete)} deletions is over --max-delete {args.max_delete}; deleting nothing")
        status = f"refused: over the limit of {args.max_delete}"
        ok = False
    elif args.delete:
        deleted, failed = execute(result, lambda v: delete_version(org, repo, token, v))
        for digest, error in failed.items():
            print(f"::error::{registry}/{repo}: {describe(result.versions[digest])}: {error}")
        status = f"deleted {len(deleted)}, failed {len(failed)}"
        ok = not failed
    else:
        status = "dry run"
    print("::endgroup::")
    summary.append(f"| {repo} | {len(result.keep)} | {len(result.delete)} | {status} |")
    return ok


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("images", nargs="?", default="images.toml")
    parser.add_argument("--delete", action="store_true", help="delete; without it, a dry run")
    parser.add_argument("--max-age-days", type=int, default=90)
    parser.add_argument("--keep", type=int, default=7)
    parser.add_argument("--max-delete", type=int, default=1000, help="refuse a package with more deletions than this")
    parser.add_argument("--org", default="", help="GitHub organisation (default: the registry namespace)")
    args = parser.parse_args(argv)
    if args.max_age_days < MIN_AGE_DAYS:
        parser.error(f"--max-age-days must be at least {MIN_AGE_DAYS}")
    if args.keep < MIN_KEEP:
        parser.error(f"--keep must be at least {MIN_KEEP}")
    token = os.environ.get("GH_TOKEN", "")
    if not token:
        parser.error("GH_TOKEN is not set")
    actor = os.environ.get("GITHUB_ACTOR", "")

    mode = "Deleting" if args.delete else "Dry run, deleting nothing"
    print(f"{mode}: max age {args.max_age_days} days, keep {args.keep} dated tags per stream")
    summary = [
        f"### Image pruning ({'live' if args.delete else 'dry run'}, {args.max_age_days} days, keep {args.keep})",
        "",
        "| Package | Kept | To delete | Result |",
        "| --- | --- | --- | --- |",
    ]
    ok = True
    for repo, (registry, streams, required) in sorted(packages(args.images).items()):
        ok &= prune_package(repo, registry, streams, required, args, token, actor, summary)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
            f.write("\n".join(summary) + "\n")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
