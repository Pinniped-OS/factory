#!/usr/bin/env python3
"""Decide which pull requests may enter the merge queue next.

GitHub's merge queue takes pull requests first come, first served, with one
batch size for everything. This script puts Pinniped OS's ranking on top:

- A pull request takes the priority, risk and complexity labels of the
  issues it closes, unless it has its own.
- Ready pull requests are ranked by priority (P0 first), then age.
- Each pull request costs complexity (S 1, M 2, L 4) times risk (low 1,
  medium 2). A batch holds up to BUDGET. Anything that costs more than the
  budget, and anything risk: high or complexity: XL, merges alone.
- A new batch is let in only when the queue is empty, strictly in rank
  order: if the next pull request doesn't fit, the batch closes and it
  leads the next one.

It does that through one commit status, "Merge order", which the main branch
ruleset requires. Pull requests opt in with auto-merge ("Merge when
ready"); GitHub adds a pull request to the queue once every required check,
"Merge order" included, has passed. So this script only ever flips that
status: success for the pull requests in the next batch, pending with the
reason for everyone else. The policy is in docs/merge-queue.md.

Usage:
  merge_order.py feed          relabel, rank and set statuses (needs gh)
  merge_order.py merge-group   mark a merge queue commit as in order
  merge_order.py cancel-dropped
                               cancel image builds of groups the queue dropped
  merge_order.py plan FILE     print the plan for a JSON snapshot, offline
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from dataclasses import dataclass, field

CONTEXT = "Merge order"
BUDGET = 4

PRIORITIES = ["P0", "P1", "P2", "P3"]
RISKS = ["low", "medium", "high"]
COMPLEXITIES = ["S", "M", "L", "XL"]

# What an unlabeled pull request is treated as: last in line, and big
# enough to fill a batch on its own.
DEFAULT_PRIORITY = "P3"
DEFAULT_RISK = "medium"
DEFAULT_COMPLEXITY = "M"

COMPLEXITY_COST = {"S": 1, "M": 2, "L": 4}
RISK_FACTOR = {"low": 1, "medium": 2}

GREEN_CONCLUSIONS = {"SUCCESS", "NEUTRAL", "SKIPPED"}
# A cancelled or stale run was replaced by a newer one, or will be re-run:
# wait for that rather than call the pull request failed.
WAITING_CONCLUSIONS = {"CANCELLED", "STALE"}

# The Merge order workflow's own jobs, which also show up as checks on a
# pull request. In packages they run as a reusable workflow, so GitHub
# prefixes them with the calling job's name ("merge-order / ...").
OWN_JOBS = {"Rank pull requests", "Mark the batch as in order"}


def is_own_check(name: str) -> bool:
    return name == CONTEXT or name.rsplit(" / ", 1)[-1] in OWN_JOBS


def label_value(labels: list[str], kind: str, values: list[str]) -> str | None:
    """Return e.g. "P2" for kind "priority" from labels like "priority: P2"."""
    found = [
        v
        for name in labels
        if name.startswith(f"{kind}:")
        for v in [name.split(":", 1)[1].strip()]
        if v in values
    ]
    if not found:
        return None
    # More than one label of a kind: take the most cautious reading.
    if kind == "priority":
        return min(found, key=values.index)
    return max(found, key=values.index)


@dataclass
class PR:
    number: int
    created_at: str = ""
    sha: str = ""
    draft: bool = False
    mergeable: str = "MERGEABLE"
    auto_merge: bool = False
    in_queue: bool = False
    labels: list[str] = field(default_factory=list)
    issue_labels: list[list[str]] = field(default_factory=list)
    checks: list[dict] = field(default_factory=list)
    status: str | None = None  # current "Merge order" state, if any
    status_description: str = ""

    def ranking(self, kind: str, values: list[str], default: str) -> str:
        own = label_value(self.labels, kind, values)
        if own:
            return own
        inherited = [
            v for ls in self.issue_labels if (v := label_value(ls, kind, values))
        ]
        if inherited:
            pick = min if kind == "priority" else max
            return pick(inherited, key=values.index)
        return default

    @property
    def priority(self) -> str:
        return self.ranking("priority", PRIORITIES, DEFAULT_PRIORITY)

    @property
    def risk(self) -> str:
        return self.ranking("risk", RISKS, DEFAULT_RISK)

    @property
    def complexity(self) -> str:
        return self.ranking("complexity", COMPLEXITIES, DEFAULT_COMPLEXITY)

    @property
    def cost(self) -> int | None:
        """Batch cost, or None when it must merge alone."""
        if self.risk not in RISK_FACTOR or self.complexity not in COMPLEXITY_COST:
            return None
        cost = COMPLEXITY_COST[self.complexity] * RISK_FACTOR[self.risk]
        return cost if cost <= BUDGET else None

    @property
    def solo(self) -> bool:
        return self.cost is None

    @property
    def rank(self) -> tuple:
        return (PRIORITIES.index(self.priority), self.created_at, self.number)

    def missing_labels(self) -> list[str]:
        """Labels to copy onto the pull request from the issues it closes."""
        out = []
        for kind, values in (
            ("priority", PRIORITIES),
            ("risk", RISKS),
            ("complexity", COMPLEXITIES),
        ):
            if label_value(self.labels, kind, values):
                continue
            inherited = [
                v for ls in self.issue_labels if (v := label_value(ls, kind, values))
            ]
            if inherited:
                pick = min if kind == "priority" else max
                out.append(f"{kind}: {pick(inherited, key=values.index)}")
        return out

    def checks_state(self) -> str:
        """"green", "pending" or "red" for every check but our own."""
        others = [c for c in self.checks if not is_own_check(c.get("name", ""))]
        if not others:
            return "pending"
        latest: dict[tuple[str, str], tuple[int, int]] = {}
        for c in others:
            if (run := workflow_check(c)) is not None:
                key, order = run
                latest[key] = max(latest.get(key, order), order)

        state = "green"
        for c in others:
            if c["type"] == "CheckRun":
                if c.get("status") == "COMPLETED" and c.get("conclusion") == "CANCELLED":
                    if (run := workflow_check(c)) is not None and run[1] < latest[run[0]]:
                        continue
                if c.get("status") != "COMPLETED" or c.get("conclusion") in WAITING_CONCLUSIONS:
                    state = "pending"
                elif c.get("conclusion") not in GREEN_CONCLUSIONS:
                    return "red"
            else:
                s = c.get("state")
                if s in ("PENDING", "EXPECTED"):
                    state = "pending"
                elif s != "SUCCESS":
                    return "red"
        return state

    def blocker(self) -> str | None:
        """Why this pull request can't take a place yet, or None if it can."""
        if self.draft:
            return "Draft"
        if self.mergeable == "CONFLICTING":
            return "Waiting: resolve the conflicts with main"
        if self.mergeable != "MERGEABLE":
            return "Waiting: GitHub is still checking for conflicts"
        checks = self.checks_state()
        if checks == "red":
            return "Waiting: a check failed"
        if checks == "pending":
            return "Waiting for checks to pass"
        if not self.auto_merge:
            return "Ready: turn on auto-merge to queue it"
        return None

    def describe(self) -> str:
        how = "merges alone" if self.solo else f"cost {self.cost}"
        return f"{self.priority}, risk {self.risk}, {self.complexity}: {how}"


def workflow_check(check: dict) -> tuple[tuple[str, str], tuple[int, int]] | None:
    """Identify an Actions job and order its runs within a single workflow."""
    if check["type"] != "CheckRun" or not check.get("workflow_id"):
        return None
    number = check.get("run_number")
    attempt = check.get("run_attempt")
    if number is None or attempt is None:
        return None
    return (check["workflow_id"], check["name"]), (number, attempt)


def plan(prs: list[PR]) -> dict[int, tuple[str, str]]:
    """Map each pull request to the ("success"|"pending", description) it gets."""
    ready = sorted((p for p in prs if p.blocker() is None), key=lambda p: p.rank)
    # A batch is in flight while the queue holds anything, or while a ready
    # pull request already holds a success that GitHub hasn't acted on yet.
    in_flight = [p for p in prs if p.in_queue] + [
        p for p in ready if not p.in_queue and p.status == "success"
    ]

    batch: list[PR] = []
    if not in_flight:
        room = BUDGET
        for p in ready:
            if p.solo:
                if not batch:
                    batch = [p]
                break
            if p.cost > room:
                break
            batch.append(p)
            room -= p.cost

    out: dict[int, tuple[str, str]] = {}
    keep = {p.number for p in in_flight}
    let_in = {p.number for p in batch}
    waiting = [p for p in ready if p.number not in keep | let_in]
    for p in prs:
        if p.number in keep:
            out[p.number] = ("success", f"In this batch ({p.describe()})")
        elif p.number in let_in:
            others = [f"#{b.number}" for b in batch if b is not p]
            with_ = f" with {', '.join(others)}" if others else " alone"
            out[p.number] = ("success", f"Next batch{with_} ({p.describe()})")
        elif (reason := p.blocker()) is not None:
            out[p.number] = ("pending", f"{reason} ({p.describe()})")
        else:
            place = waiting.index(p) + 1
            why = "after the batch in the queue" if keep else "after this batch"
            out[p.number] = ("pending", f"Waiting its turn, #{place} {why} ({p.describe()})")
    return out


# The workflow whose builds are worth cancelling, and the branches the merge
# queue tests its groups on.
BUILD_WORKFLOW = "build.yml"
QUEUE_BRANCH = "gh-readonly-queue/"


def unfinished_group_builds(runs: list[dict]) -> list[dict]:
    """The merge queue's builds that still hold or wait for runners."""
    return [
        r for r in runs
        if r.get("event") == "merge_group"
        and r.get("path", "").split("@")[0] == f".github/workflows/{BUILD_WORKFLOW}"
        and (r.get("head_branch") or "").startswith(QUEUE_BRANCH)
        and r.get("status") != "completed"
    ]


# --- GitHub ------------------------------------------------------------

QUERY = """
query($owner: String!, $name: String!, $base: String!, $cursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequests(states: OPEN, baseRefName: $base, first: 50, after: $cursor,
                 orderBy: {field: CREATED_AT, direction: ASC}) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number createdAt isDraft mergeable isInMergeQueue headRefOid
        autoMergeRequest { enabledAt }
        labels(first: 50) { nodes { name } }
        closingIssuesReferences(first: 10) {
          nodes { labels(first: 50) { nodes { name } } }
        }
        commits(last: 1) { nodes { commit { statusCheckRollup {
          contexts(first: 100) { nodes {
            __typename
            ... on CheckRun {
              name status conclusion
              checkSuite { workflowRun { runNumber runAttempt workflow { id } } }
            }
            ... on StatusContext { context state description }
          } }
        } } } }
      }
    }
  }
}
"""


def gh(*args: str, input: str | None = None) -> str:
    return subprocess.run(
        ["gh", *args], input=input, text=True, check=True, stdout=subprocess.PIPE
    ).stdout


def gh_status(*args: str) -> int:
    """Run `gh api` and return the HTTP status, 404 and the like included."""
    done = subprocess.run(["gh", "api", "--include", *args], text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    first = done.stdout.split("\n", 1)[0].split()
    if len(first) < 2 or not first[0].startswith("HTTP/") or not first[1].isdigit():
        raise RuntimeError(f"gh api {' '.join(args)}: no answer: {done.stderr.strip()}")
    return int(first[1])


def branch_exists(repo: str, branch: str) -> bool:
    """Whether the branch exists. Only GitHub's own 404 counts as gone."""
    status = gh_status(f"repos/{repo}/git/ref/heads/{branch}")
    if status not in (200, 404):
        raise RuntimeError(f"Looking up {branch}: HTTP {status}")
    return status == 200


def cancel_dropped(repo: str) -> None:
    """Cancel image builds of merge groups whose queue branch is gone.

    GitHub deletes a group's branch when it drops or rebuilds the group, but
    leaves its workflow runs going. The branch is made before its run, so the
    runs are listed first and each branch is looked up after that: one that's
    missing by then is gone for good, not still to come.
    """
    runs = json.loads(gh(
        "api", f"repos/{repo}/actions/workflows/{BUILD_WORKFLOW}/runs"
               "?event=merge_group&per_page=100"))["workflow_runs"]
    failed = []
    for run in unfinished_group_builds(runs):
        what = f"run {run['id']} ({run['head_branch']})"
        if branch_exists(repo, run["head_branch"]):
            print(f"{what}: its group is still in the queue")
            continue
        status = gh_status("--method", "POST", f"repos/{repo}/actions/runs/{run['id']}/cancel")
        if status == 202:
            print(f"{what}: cancelled, its group left the queue")
        elif status == 409:
            print(f"{what}: already finished")
        else:
            failed.append(f"{what}: HTTP {status}")
    if failed:
        raise RuntimeError("Couldn't cancel " + "; ".join(failed))


def fetch(repo: str, base: str) -> list[PR]:
    owner, name = repo.split("/")
    prs: list[PR] = []
    cursor = None
    while True:
        args = ["api", "graphql", "-f", f"query={QUERY}", "-F", f"owner={owner}",
                "-F", f"name={name}", "-F", f"base={base}"]
        if cursor:
            args += ["-F", f"cursor={cursor}"]
        data = json.loads(gh(*args))["data"]["repository"]["pullRequests"]
        for n in data["nodes"]:
            commit = (n["commits"]["nodes"] or [{}])[0].get("commit") or {}
            rollup = commit.get("statusCheckRollup") or {}
            checks, status, status_description = [], None, ""
            for c in (rollup.get("contexts") or {}).get("nodes", []):
                if c["__typename"] == "CheckRun":
                    check = {"type": "CheckRun", "name": c["name"],
                             "status": c["status"], "conclusion": c["conclusion"]}
                    run = (c.get("checkSuite") or {}).get("workflowRun") or {}
                    if workflow := run.get("workflow"):
                        check.update(workflow_id=workflow["id"], run_number=run["runNumber"],
                                     run_attempt=run["runAttempt"])
                    checks.append(check)
                elif c["context"] == CONTEXT:
                    status = c["state"].lower()
                    status_description = c.get("description") or ""
                else:
                    checks.append({"type": "StatusContext", "name": c["context"],
                                   "state": c["state"]})
            prs.append(PR(
                number=n["number"],
                created_at=n["createdAt"],
                sha=n["headRefOid"],
                draft=n["isDraft"],
                mergeable=n["mergeable"],
                auto_merge=n["autoMergeRequest"] is not None,
                in_queue=n["isInMergeQueue"],
                labels=[l["name"] for l in n["labels"]["nodes"]],
                issue_labels=[[l["name"] for l in i["labels"]["nodes"]]
                              for i in n["closingIssuesReferences"]["nodes"]],
                checks=checks,
                status=status,
                status_description=status_description,
            ))
        if not data["pageInfo"]["hasNextPage"]:
            return prs
        cursor = data["pageInfo"]["endCursor"]


def set_status(repo: str, sha: str, state: str, description: str) -> None:
    run = os.environ.get("GITHUB_RUN_ID")
    body = {"state": state, "context": CONTEXT, "description": description[:140]}
    if run:
        server = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
        body["target_url"] = f"{server}/{repo}/actions/runs/{run}"
    gh("api", "--method", "POST", f"repos/{repo}/statuses/{sha}", "--input", "-",
       input=json.dumps(body))


def feed(repo: str, base: str) -> None:
    prs = fetch(repo, base)
    for p in prs:
        missing = p.missing_labels()
        if missing:
            gh("api", "--method", "POST", f"repos/{repo}/issues/{p.number}/labels",
               "--input", "-", input=json.dumps({"labels": missing}))
            p.labels += missing
            print(f"#{p.number}: added {', '.join(missing)} from the issues it closes")
    for number, (state, description) in plan(prs).items():
        p = next(x for x in prs if x.number == number)
        print(f"#{number}: {state}: {description}")
        if (p.status, p.status_description) != (state, description[:140]):
            set_status(repo, p.sha, state, description)


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    repo = os.environ.get("GITHUB_REPOSITORY", "")
    base = os.environ.get("BASE_BRANCH", "main")
    if cmd == "feed":
        feed(repo, base)
    elif cmd == "merge-group":
        # The queue tests a batch on its own commit, which needs every
        # required check too. The pull requests in it were already let in.
        set_status(repo, os.environ["GITHUB_SHA"], "success", "Let into the merge queue")
    elif cmd == "cancel-dropped":
        cancel_dropped(repo)
    elif cmd == "plan" and len(sys.argv) == 3:
        with open(sys.argv[2]) as f:
            prs = [PR(**p) for p in json.load(f)]
        for number, (state, description) in plan(prs).items():
            print(f"#{number}: {state}: {description}")
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
