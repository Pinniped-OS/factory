#!/usr/bin/env python3
"""Open, update and close one issue per image when the daily build fails.

Runs after a scheduled "Build images" run on main finishes (factory#39,
.github/workflows/build-failures.yml). For each image tag in images.toml
(`monk:45-droidc`), the run's jobs for that tag are its build jobs
(`monk:45-droidc (aarch64)`), its publish job (`Publish monk:45-droidc`) and
any later job whose name carries the tag. Failed jobs that name no image
(the matrix, the base mirror, droidc, the catalog, the bring-up toolbox) go
to one "shared jobs" issue. "CI passed" only sums the others up, so it
counts only when nothing else failed.

- A failing image with no open issue gets one; with an open issue, a
  comment. So one open issue per image, however many days it fails.
- An image whose jobs all succeeded in a later scheduled run gets a comment
  and its issue closed. Images whose jobs were skipped are left alone.

Issues carry the build-failure label and a hidden marker with the key, so
renaming an issue doesn't make a duplicate.

Environment: GH_TOKEN, GITHUB_REPOSITORY, RUN_ID, RUN_URL, RUN_CONCLUSION.
"""

import contextlib
import io
import json
import os
import re
import sys
import urllib.error
import urllib.request

import matrix

LABEL = "build-failure"
SHARED = "shared jobs"
AGGREGATE = "CI passed"
FAILED = {"failure", "timed_out", "cancelled", "startup_failure"}
MARKER = re.compile(r"<!-- build-failure: (.+?) -->")
REF = re.compile(r"[A-Za-z0-9._-]+:[A-Za-z0-9._-]+")


def known_refs(path="images.toml"):
    """Every <image>:<tag> the build makes, published or not."""
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        matrix.main(path)
    lines = out.getvalue().splitlines()
    # The Fedora lane (build=) and the Debian lane (debian=), which has its
    # own jobs named the same way: "monk:forky (x86_64)".
    build = json.loads(lines[0].removeprefix("build="))["include"]
    debian = json.loads(lines[2].removeprefix("debian="))["include"]
    return {f"{e['image']}:{e['tag']}" for e in build + debian}


def ref_for_job(name, known):
    """The image tag a job builds, publishes or tests, or None."""
    for candidate in REF.findall(name):
        if candidate in known:
            return candidate
    return None


def summarize(jobs, known):
    """({key: [failed jobs]}, {keys whose jobs all succeeded})."""
    jobs_by_key = {}
    for job in jobs:
        if job["name"] == AGGREGATE:
            continue
        key = ref_for_job(job["name"], known) or SHARED
        jobs_by_key.setdefault(key, []).append(job)
    failures, recovered = {}, set()
    for key, group in jobs_by_key.items():
        failed = [j for j in group if j.get("conclusion") in FAILED]
        if failed:
            failures[key] = failed
        elif all(j.get("conclusion") == "success" for j in group):
            recovered.add(key)
    if not failures:
        aggregate = [j for j in jobs if j["name"] == AGGREGATE and j.get("conclusion") in FAILED]
        if aggregate:
            failures[SHARED] = aggregate
            recovered.discard(SHARED)
    return failures, recovered


def title(key):
    return f"Daily build failing: {key}"


def key_of(issue):
    m = MARKER.search(issue.get("body") or "")
    if m:
        return m.group(1)
    prefix = title("")
    if issue["title"].startswith(prefix):
        return issue["title"][len(prefix):]
    return None


def failure_text(key, jobs, run_url):
    lines = [f"The scheduled build of `{key}` failed in {run_url}.", "", "Failed jobs:", ""]
    for job in jobs:
        lines.append(f"- [{job['name']}]({job.get('html_url') or run_url}): {job.get('conclusion')}")
    return "\n".join(lines)


def actions(open_issues, failures, recovered, run_url):
    """What to do: ("create", title, body), ("comment", n, body), ("close", n, body)."""
    by_key = {}
    for issue in sorted(open_issues, key=lambda i: i["number"]):
        key = key_of(issue)
        if key is not None:
            by_key.setdefault(key, issue)
    out = []
    for key in sorted(failures):
        text = failure_text(key, failures[key], run_url)
        if key in by_key:
            out.append(("comment", by_key[key]["number"], f"Still failing.\n\n{text}"))
        else:
            body = (f"{text}\n\nThis issue gets a comment each day the scheduled build keeps "
                    f"failing and closes itself after a scheduled build where `{key}` passes.\n\n"
                    f"<!-- build-failure: {key} -->")
            out.append(("create", title(key), body))
    for key in sorted(recovered - set(failures)):
        if key in by_key:
            out.append(("close", by_key[key]["number"], f"Passed again in {run_url}."))
    return out


# --- GitHub I/O ---------------------------------------------------------------


class GitHub:
    def __init__(self, token, repository):
        self.token, self.repository = token, repository

    def request(self, method, path, body=None):
        url = path if path.startswith("https://") else f"https://api.github.com/repos/{self.repository}/{path}"
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method, headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {self.token}",
            "X-GitHub-Api-Version": "2022-11-28",
        })
        with urllib.request.urlopen(req, timeout=60) as response:
            raw = response.read()
            link = response.headers.get("Link") or ""
        m = re.search(r'<([^>]+)>;\s*rel="next"', link)
        return (json.loads(raw) if raw else None), (m.group(1) if m else None)

    def paged(self, path, key=None):
        items, url = [], path
        while url:
            page, url = self.request("GET", url)
            items += page[key] if key else page
        return items

    def ensure_label(self):
        try:
            self.request("GET", f"labels/{LABEL}")
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
            self.request("POST", "labels", {
                "name": LABEL, "color": "d73a4a",
                "description": "The scheduled build of an image is failing",
            })


def main():
    token = os.environ["GH_TOKEN"]
    run_id = os.environ["RUN_ID"]
    run_url = os.environ["RUN_URL"]
    conclusion = os.environ["RUN_CONCLUSION"]
    if not run_id.isdigit():
        sys.exit(f"RUN_ID {run_id!r} is not a number")
    gh = GitHub(token, os.environ["GITHUB_REPOSITORY"])

    jobs = gh.paged(f"actions/runs/{run_id}/jobs?filter=latest&per_page=100", key="jobs")
    failures, recovered = summarize(jobs, known_refs())
    if conclusion != "success" and not failures:
        # The run failed but no job did (a startup failure, say): say so once.
        failures[SHARED] = [{"name": f"Build images ({conclusion})", "conclusion": conclusion, "html_url": run_url}]
    print(f"Run {run_url}: {conclusion}")
    print(f"Failing: {sorted(failures) or 'nothing'}")
    print(f"Passing: {sorted(recovered) or 'nothing'}")

    open_issues = [i for i in gh.paged(f"issues?state=open&labels={LABEL}&per_page=100")
                   if "pull_request" not in i]
    todo = actions(open_issues, failures, recovered, run_url)
    if any(kind == "create" for kind, *_ in todo):
        gh.ensure_label()
    for kind, target, body in todo:
        if kind == "create":
            issue, _ = gh.request("POST", "issues", {"title": target, "body": body, "labels": [LABEL]})
            print(f"Opened #{issue['number']}: {target}")
        elif kind == "comment":
            gh.request("POST", f"issues/{target}/comments", {"body": body})
            print(f"Commented on #{target}")
        else:
            gh.request("POST", f"issues/{target}/comments", {"body": body})
            gh.request("PATCH", f"issues/{target}", {"state": "closed", "state_reason": "completed"})
            print(f"Closed #{target}")


if __name__ == "__main__":
    main()
