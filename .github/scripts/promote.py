#!/usr/bin/env python3
"""Promote a published index to the stable tags, or roll them back (factory#31).

Builds on main publish to the testing tag (hooded:45-sdm845-testing) and the
dated tag. Promotion points the stable tags, the release tag and its base
alias (hooded:45-sdm845, hooded:fedora-sdm845), at that same index digest:
a retag in the same repository, never a rebuild, so the index signature,
the per-arch signatures and every attestation attached to those digests
still apply. docs/tags.md has the whole scheme.

  promote.py plan [--hold HOLD] [images.toml]
      Print every testing -> stable move and whether PROMOTE_HOLD holds it.
      Reads nothing from a registry; CI prints it on every run.

  promote.py run --target IMAGE:TAG --source SOURCE [options] [images.toml]
      Point IMAGE:TAG and its alias at SOURCE, which is the testing tag, a
      dated tag of the same stream (45-sdm845-20261201) or an index digest
      (sha256:...). Before moving anything it checks, and refuses on any
      mismatch:
        - the source is an index in the same repository whose platforms
          are exactly the entry's arches, and every child carries the
          org.opencontainers.image.version label "<tag>.<date>" of this
          stream, so a generic hooded:45 digest can never land on
          hooded:45-sdm845;
        - cosign verifies the index and every child with keys/cosign.pub;
        - with --expect, the source still resolves to that digest.
      Afterwards it reads every stable tag back and checks its digest and
      signature.

      --hold VALUE       PROMOTE_HOLD: "" (promote everything), "all", or
                         stable refs to hold ("hooded:45-sdm845 harbor:45").
                         An unknown ref is an error, so a typo never
                         silently releases a hold.
      --if-not-held      exit 0 without moving anything when the target is
                         held (automatic promotion).
      --rollback         a manual run: the target must be held unless the
                         source is the current testing digest, or the next
                         build would promote testing straight back.
      --confirm REF      must equal --target (manual runs).
      --dry-run          check everything, print the plan, move nothing.
      --registry R       registry prefix instead of images.toml's (tests).
      --insecure-registry  plain HTTP and no transparency log (tests only).
      --key PATH         cosign public key (default keys/cosign.pub).
      --summary FILE     append a Markdown table (default $GITHUB_STEP_SUMMARY).
"""

import argparse
import contextlib
import hashlib
import io
import json
import os
import re
import subprocess
import sys
from datetime import datetime
from pathlib import Path

import matrix

DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
PLATFORMS = {v["platform"]: k for k, v in matrix.ARCHES.items()}
VERSION_LABEL = "org.opencontainers.image.version"


class PromoteError(RuntimeError):
    """Refuse: move nothing."""


# --- Pure logic ---------------------------------------------------------------


def entries(path="images.toml"):
    """The published images.toml entries, as matrix.py's merge list."""
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        matrix.main(path)
    return json.loads(out.getvalue().splitlines()[1].removeprefix("merge="))["include"]


def stable_ref(entry):
    return f"{entry['image']}:{entry['tag']}"


def find(all_entries, target):
    for entry in all_entries:
        if stable_ref(entry) == target:
            return entry
    known = ", ".join(sorted(stable_ref(e) for e in all_entries))
    raise PromoteError(f"{target!r} is not a published stable tag; known: {known}")


def parse_hold(value, all_entries):
    """PROMOTE_HOLD -> set of held stable refs. Unknown refs are an error."""
    words = (value or "").replace(",", " ").split()
    known = {stable_ref(e) for e in all_entries}
    if "all" in words:
        if words != ["all"]:
            raise PromoteError(f"PROMOTE_HOLD {value!r}: 'all' stands alone")
        return set(known)
    unknown = sorted(set(words) - known)
    if unknown:
        raise PromoteError(f"PROMOTE_HOLD names {unknown}, which are not published stable tags; known: {sorted(known)}")
    return set(words)


def classify_source(entry, source):
    """("digest", sha256:...) or ("tag", tag), for a source of this stream only."""
    if DIGEST.fullmatch(source):
        return ("digest", source)
    if source == entry["testing"]:
        return ("tag", source)
    m = re.fullmatch(re.escape(entry["tag"]) + r"-([0-9]{8})", source)
    if m:
        try:
            datetime.strptime(m[1], "%Y%m%d")
        except ValueError:
            raise PromoteError(f"{source!r}: {m[1]} is not a date") from None
        return ("tag", source)
    raise PromoteError(
        f"source {source!r} must be {entry['testing']}, a dated tag {entry['tag']}-YYYYMMDD "
        "or an index digest sha256:<64 hex>"
    )


def check_index(entry, index, labels):
    """Refuse unless index is a multi-arch index of entry's stream.

    index   the parsed index manifest
    labels  child digest -> its image config labels
    """
    if "manifests" not in index:
        raise PromoteError("the source is a single image, not a multi-arch index")
    found = {}
    for child in index["manifests"]:
        platform = child.get("platform") or {}
        if platform.get("os") == "unknown":
            continue  # attestation manifests, which publish doesn't make; skip if present
        name = f"{platform.get('os')}/{platform.get('architecture')}"
        if name not in PLATFORMS:
            raise PromoteError(f"the index has an unexpected platform {name}")
        if PLATFORMS[name] in found:
            raise PromoteError(f"the index lists {name} twice")
        found[PLATFORMS[name]] = child["digest"]
    want = set(entry["arches"].split())
    if set(found) != want:
        raise PromoteError(f"the index covers {sorted(found)}, but {stable_ref(entry)} is {sorted(want)}")
    prefix = f"{entry['tag']}."
    for arch, digest in sorted(found.items()):
        version = (labels.get(digest) or {}).get(VERSION_LABEL, "")
        if not version.startswith(prefix):
            raise PromoteError(
                f"the {arch} image is version {version or '(none)'!r}, not a {stable_ref(entry)} build ({prefix}<date>)"
            )
    return found


def stable_tags(entry):
    """The tags promotion moves: the release tag and its base alias."""
    return [entry["tag"], entry["alias"]]


def plan_lines(all_entries, held):
    lines = []
    for entry in all_entries:
        repo = f"{entry['registry']}/{entry['image']}"
        state = "held" if stable_ref(entry) in held else "promote"
        targets = ", ".join(f"{entry['image']}:{t}" for t in stable_tags(entry))
        lines.append(f"{state:8} {repo}:{entry['testing']} -> {targets}")
    return lines


# --- Registry -------------------------------------------------------------------


class Registry:
    """skopeo and cosign against one repository."""

    def __init__(self, repo, key, insecure=False):
        self.repo, self.key, self.insecure = repo, key, insecure

    def _run(self, *args):
        result = subprocess.run(args, text=True, capture_output=True)
        if result.returncode:
            lines = [line for line in result.stderr.splitlines() if line.strip() and not line.startswith("WARNING")]
            raise PromoteError(f"{' '.join(args[:2])} {args[-1]} failed: {' / '.join(lines[-3:])}")
        return result.stdout

    def _skopeo(self, *args):
        tls = ["--tls-verify=false"] if self.insecure else []
        return self._run("skopeo", args[0], *tls, *args[1:])

    def ref(self, tag_or_digest):
        sep = "@" if DIGEST.fullmatch(tag_or_digest) else ":"
        return f"{self.repo}{sep}{tag_or_digest}"

    def raw(self, tag_or_digest):
        """(digest, parsed manifest) as the registry serves it."""
        out = subprocess.run(
            ["skopeo", "inspect", "--raw", *(["--tls-verify=false"] if self.insecure else []),
             f"docker://{self.ref(tag_or_digest)}"],
            capture_output=True,
        )
        if out.returncode:
            err = out.stderr.decode(errors="replace").strip()
            if "manifest unknown" in err.lower():
                return None, None
            raise PromoteError(f"can't read {self.ref(tag_or_digest)}: {err}")
        return "sha256:" + hashlib.sha256(out.stdout).hexdigest(), json.loads(out.stdout)

    def labels(self, digest):
        config = json.loads(self._skopeo("inspect", "--config", "--raw", f"docker://{self.ref(digest)}"))
        return (config.get("config") or {}).get("Labels") or {}

    def verify(self, ref):
        args = ["cosign", "verify", "--key", str(self.key)]
        if self.insecure:
            args += ["--allow-insecure-registry", "--insecure-ignore-tlog=true"]
        self._run(*args, ref)

    def retag(self, digest, tag):
        # The same bytes under another tag in the same repository: no rebuild,
        # no new annotations, so the digest and everything attached to it stay.
        # cosign checked the signature before this; skopeo's own policy has
        # nothing more to add for a copy that changes no bytes.
        tls = ["--src-tls-verify=false", "--dest-tls-verify=false"] if self.insecure else []
        self._run(
            "skopeo", "copy", "--all", "--preserve-digests", "--insecure-policy",
            "--remove-signatures", "--retry-times", "3", *tls,
            f"docker://{self.ref(digest)}", f"docker://{self.ref(tag)}",
        )


# --- Command -------------------------------------------------------------------


def run(args, registry=None, out=sys.stdout):
    all_entries = entries(args.images)
    entry = find(all_entries, args.target)
    if args.confirm is not None and args.confirm != args.target:
        raise PromoteError(f"confirm {args.confirm!r} doesn't match target {args.target!r}")
    held = parse_hold(args.hold, all_entries)
    is_held = args.target in held
    if is_held and args.if_not_held:
        print(f"::notice::{args.target} is held by PROMOTE_HOLD; stable stays where it is", file=out)
        return []
    kind, value = classify_source(entry, args.source)
    repo = f"{args.registry or entry['registry']}/{entry['image']}"
    reg = registry or Registry(repo, args.key, args.insecure_registry)

    digest, index = reg.raw(value)
    if digest is None:
        raise PromoteError(f"{reg.ref(value)} doesn't exist")
    if kind == "digest" and digest != value:
        raise PromoteError(f"{reg.ref(value)} came back as {digest}")
    if args.expect and digest != args.expect:
        raise PromoteError(f"{reg.ref(value)} is {digest}, not {args.expect} that this run published")
    children = check_index(entry, index, {
        c["digest"]: reg.labels(c["digest"]) for c in index.get("manifests", [])
        if (c.get("platform") or {}).get("os") != "unknown"
    })

    testing, _ = reg.raw(entry["testing"])
    if args.rollback and not is_held and digest != testing:
        raise PromoteError(
            f"{args.target} is not held, so the next build would promote {entry['testing']} again. "
            f"Add {args.target} (or all) to the PROMOTE_HOLD repository variable first."
        )

    signed = Path(args.key).is_file()
    if signed:
        for d in [digest, *children.values()]:
            reg.verify(reg.ref(d))
        print(f"cosign verified {reg.ref(digest)} and its {len(children)} images", file=out)
    else:
        print(f"::warning::No {args.key}: promoting {reg.ref(digest)} without checking a signature", file=out)

    moves = []
    for tag in stable_tags(entry):
        before, _ = reg.raw(tag)
        moves.append((tag, before, digest))
    print(f"{'Would move' if args.dry_run else 'Moving'} {repo} to {digest} (from {args.source}):", file=out)
    for tag, before, after in moves:
        print(f"  {tag}: {before or '(none)'} -> {after}", file=out)
    if args.dry_run:
        return moves

    for tag, before, after in moves:
        if before != after:
            reg.retag(after, tag)
    for tag, _, after in moves:
        now, _ = reg.raw(tag)
        if now != after:
            raise PromoteError(f"{reg.ref(tag)} is {now} after the retag, not {after}")
        if signed:
            reg.verify(reg.ref(tag))
    print(f"{', '.join(reg.ref(t) for t, _, _ in moves)} now {digest}{', signature verified' if signed else ''}", file=out)

    summary = args.summary or os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a") as f:
            f.write(f"### {args.target} from `{args.source}`\n\n| Tag | Before | After |\n| --- | --- | --- |\n")
            for tag, before, after in moves:
                f.write(f"| `{entry['image']}:{tag}` | `{before or '(none)'}` | `{after}` |\n")
            f.write("\n")
    return moves


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="command", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--hold", default="")
    p.add_argument("images", nargs="?", default="images.toml")
    r = sub.add_parser("run")
    r.add_argument("--target", required=True)
    r.add_argument("--source", required=True)
    r.add_argument("--expect", default="")
    r.add_argument("--hold", default="")
    r.add_argument("--if-not-held", action="store_true")
    r.add_argument("--rollback", action="store_true")
    r.add_argument("--confirm")
    r.add_argument("--dry-run", action="store_true")
    r.add_argument("--registry", default="")
    r.add_argument("--insecure-registry", action="store_true")
    r.add_argument("--key", default="keys/cosign.pub")
    r.add_argument("--summary", default="")
    r.add_argument("images", nargs="?", default="images.toml")
    args = ap.parse_args(argv)
    try:
        if args.command == "plan":
            all_entries = entries(args.images)
            held = parse_hold(args.hold, all_entries)
            print("\n".join(plan_lines(all_entries, held)))
        else:
            if args.expect and not DIGEST.fullmatch(args.expect):
                raise PromoteError(f"--expect {args.expect!r} is not a digest")
            run(args)
    except PromoteError as e:
        print(f"::error::{e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
