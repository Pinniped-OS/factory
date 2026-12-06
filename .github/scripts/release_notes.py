#!/usr/bin/env python3
"""Generate release notes from published RPM inventories."""

import argparse
import contextlib
import datetime as dt
import io
import json
import re
import subprocess
from pathlib import Path

import matrix


def parse_packages(text):
    packages = set()
    for line in text.splitlines():
        if not line.strip():
            continue
        parts = line.split()
        if len(parts) != 2 or "." not in parts[1]:
            raise ValueError(f"invalid package line: {line!r}")
        version, arch = parts[1].rsplit(".", 1)
        if not version or not arch:
            raise ValueError(f"invalid package line: {line!r}")
        packages.add((parts[0], arch, version))
    return packages


def diff_packages(old, new):
    removed, added = old - new, new - old
    changed = []
    for name, arch in sorted({(name, arch) for name, arch, _ in removed}):
        before = sorted(p for p in removed if p[:2] == (name, arch))
        after = sorted(p for p in added if p[:2] == (name, arch))
        if len(before) == len(after) == 1:
            changed.append((before[0], after[0]))
            removed.remove(before[0])
            added.remove(after[0])
    return sorted(added), sorted(removed), changed


def previous_tag(tags, prefix, date):
    matches = []
    for tag in tags:
        match = re.fullmatch(re.escape(prefix) + r"-(\d{8})", tag)
        if match:
            try:
                dt.datetime.strptime(match[1], "%Y%m%d")
            except ValueError:
                continue
            if match[1] < date:
                matches.append(tag)
    return max(matches, default=None)


def previous_release(releases, date):
    candidates = [
        release for release in releases
        if re.fullmatch(r"\d{8}", release["tag_name"])
        and release["tag_name"] < date
        and not release["draft"] and not release["prerelease"]
    ]
    return max(candidates, key=lambda release: release["tag_name"], default=None)


def package_text(package):
    name, arch, version = package
    return f"{name} {version}.{arch}"


def render_notes(images, pull_requests, cutoff=None):
    lines = ["# Package changes", "", "Package inventories are for x86_64, or for aarch64 where an image has no x86_64 build.", ""]
    for name, old, new in images:
        lines += [f"## {name}", ""]
        if old is None:
            lines += ["First build; no previous dated image was found.", ""]
            continue
        added, removed, changed = diff_packages(old, new)
        if not (added or removed or changed):
            lines += ["No package changes.", ""]
            continue
        for heading, packages in (("Added", added), ("Removed", removed)):
            if packages:
                lines += [f"### {heading}", ""]
                lines += [f"- `{package_text(package)}`" for package in packages]
                lines.append("")
        if changed:
            lines += ["### Changed", ""]
            lines += [
                f"- `{package_text(before)}` → `{package_text(after)}`"
                for before, after in changed
            ]
            lines.append("")
    lines += ["# Merged pull requests", ""]
    if not pull_requests:
        lines.append("No merged pull requests.")
    for pr in pull_requests:
        title = re.sub(r"([\\`*_{}\[\]<>])", r"\\\1", pr["title"]).replace("\n", " ")
        lines.append(f"- {title} ([#{pr['number']}]({pr['html_url']}))")
    if cutoff:
        lines += ["", f"<!-- release-notes-cutoff: {cutoff} -->"]
    return "\n".join(lines) + "\n"


def command(*args):
    return subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE).stdout


def gh_pages(*args):
    return [item for page in json.loads(command("gh", "api", "--paginate", "--slurp", *args))
            for item in page]


PLATFORMS = (("x86_64", "linux/amd64"), ("aarch64", "linux/arm64"))


def inventory_platform(entry):
    """The platform to read an image's packages from: x86_64 when it has one."""
    arches = entry["arches"].split()
    for arch, platform in PLATFORMS:
        if arch in arches:
            return platform
    raise ValueError(f"{entry['id']}: no x86_64 or aarch64 image for package comparison")


def package_list(ref, platform="linux/amd64"):
    packages = parse_packages(command(
        "docker", "run", "--rm", "--platform", platform, "--network", "none",
        "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
        "--entrypoint", "rpm", ref, "-qa", "--qf",
        "%{NAME} %{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n",
    ))
    if not packages:
        raise ValueError(f"{ref}: empty package inventory")
    return packages


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--date", required=True)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--metadata", required=True)
    args = parser.parse_args()
    dt.datetime.strptime(args.date, "%Y%m%d")
    with contextlib.redirect_stdout(io.StringIO()) as output:
        matrix.main()
    entries = json.loads(output.getvalue().splitlines()[1].removeprefix("merge="))["include"]
    releases = gh_pages(f"repos/{args.repository}/releases?per_page=100")
    previous = previous_release(releases, args.date)
    existing = any(release["tag_name"] == args.date for release in releases)
    cutoff = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    query = f"repo:{args.repository} is:pr is:merged base:main"
    if previous:
        match = re.search(
            r"<!-- release-notes-cutoff: (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z) -->",
            previous.get("body") or "",
        )
        start = match[1] if match else previous["published_at"]
        query += f" merged:{start}..{cutoff}"
    else:
        query += f" merged:<={cutoff}"
    pages = json.loads(command(
        "gh", "api", "--method", "GET", "--paginate", "--slurp", "search/issues",
        "-f", f"q={query}", "-f", "per_page=100",
    ))
    if pages[0]["total_count"] > 1000 or any(page.get("incomplete_results") for page in pages):
        raise RuntimeError("GitHub pull request search was incomplete")
    prs = sorted((pr for page in pages for pr in page["items"]), key=lambda pr: pr["number"])
    images = []
    for entry in entries:
        platform = inventory_platform(entry)
        repo = f"{entry['registry']}/{entry['image']}"
        tag = f"{entry['tag']}-{args.date}"
        tags = json.loads(command("skopeo", "list-tags", f"docker://{repo}"))["Tags"]
        if tag not in tags:
            raise ValueError(f"missing current image {repo}:{tag}")
        prior = previous_tag(tags, entry["tag"], args.date)
        old = package_list(f"{repo}:{prior}", platform) if prior else None
        new = package_list(f"{repo}:{tag}", platform)
        images.append((entry["id"], old, new))
    Path(args.output).write_text(render_notes(images, prs, cutoff))
    Path(args.metadata).write_text(json.dumps({"exists": existing}))


if __name__ == "__main__":
    main()
