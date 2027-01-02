"""Tests for merge_order.py's ranking. Run: python3 -m unittest -v"""

import json
import re
import unittest
from pathlib import Path
from unittest import mock

import merge_order
from merge_order import BUDGET, PR, plan

GREEN = [{"type": "CheckRun", "name": "CI passed", "status": "COMPLETED", "conclusion": "SUCCESS"}]


def pr(number, *labels, created=None, **kw):
    kw.setdefault("checks", GREEN)
    kw.setdefault("auto_merge", True)
    return PR(number=number, created_at=created or f"2026-11-28T00:{number:02d}:00Z",
              sha=f"sha{number}", labels=list(labels), **kw)


def let_in(prs):
    return sorted(n for n, (state, _) in plan(prs).items() if state == "success")


class Cost(unittest.TestCase):
    def test_costs(self):
        self.assertEqual(pr(1, "risk: low", "complexity: S").cost, 1)
        self.assertEqual(pr(1, "risk: low", "complexity: M").cost, 2)
        self.assertEqual(pr(1, "risk: low", "complexity: L").cost, 4)
        self.assertEqual(pr(1, "risk: medium", "complexity: M").cost, 4)

    def test_solo(self):
        self.assertTrue(pr(1, "risk: high", "complexity: S").solo)
        self.assertTrue(pr(1, "risk: low", "complexity: XL").solo)
        self.assertTrue(pr(1, "risk: medium", "complexity: L").solo)

    def test_unlabeled_defaults(self):
        p = pr(1)
        self.assertEqual((p.priority, p.risk, p.complexity), ("P3", "medium", "M"))
        self.assertEqual(p.cost, BUDGET)


class Inherit(unittest.TestCase):
    def test_copies_from_issue(self):
        p = pr(1, issue_labels=[["priority: P1", "risk: low", "complexity: S", "work"]])
        self.assertEqual(p.missing_labels(), ["priority: P1", "risk: low", "complexity: S"])
        self.assertEqual(p.priority, "P1")

    def test_own_labels_win(self):
        p = pr(1, "risk: high", issue_labels=[["risk: low", "priority: P2"]])
        self.assertEqual(p.missing_labels(), ["priority: P2"])
        self.assertEqual(p.risk, "high")

    def test_several_issues_take_the_cautious_reading(self):
        p = pr(1, issue_labels=[["priority: P3", "risk: low", "complexity: S"],
                                ["priority: P1", "risk: medium", "complexity: L"]])
        self.assertEqual(p.missing_labels(), ["priority: P1", "risk: medium", "complexity: L"])


class Plan(unittest.TestCase):
    def test_small_low_risk_batch_together(self):
        prs = [pr(n, "priority: P2", "risk: low", "complexity: S") for n in range(1, 6)]
        self.assertEqual(let_in(prs), [1, 2, 3, 4])

    def test_priority_first(self):
        prs = [pr(1, "priority: P3", "risk: low", "complexity: L"),
               pr(2, "priority: P1", "risk: low", "complexity: S")]
        self.assertEqual(let_in(prs), [2])

    def test_high_risk_alone(self):
        prs = [pr(1, "priority: P1", "risk: high", "complexity: S"),
               pr(2, "priority: P2", "risk: low", "complexity: S")]
        self.assertEqual(let_in(prs), [1])

    def test_solo_waits_for_its_own_batch(self):
        # The P2 small one goes first; the P2 XL behind it is not jumped
        # by the P3, it leads the next batch on its own.
        prs = [pr(1, "priority: P2", "risk: low", "complexity: S"),
               pr(2, "priority: P2", "risk: low", "complexity: XL"),
               pr(3, "priority: P3", "risk: low", "complexity: S")]
        self.assertEqual(let_in(prs), [1])

    def test_next_too_big_closes_the_batch(self):
        prs = [pr(1, "priority: P1", "risk: low", "complexity: M"),
               pr(2, "priority: P1", "risk: medium", "complexity: M"),
               pr(3, "priority: P2", "risk: low", "complexity: S")]
        self.assertEqual(let_in(prs), [1])

    def test_nothing_new_while_queue_busy(self):
        prs = [pr(1, "risk: low", "complexity: S", in_queue=True),
               pr(2, "priority: P0", "risk: low", "complexity: S")]
        result = plan(prs)
        self.assertEqual(result[1][0], "success")
        self.assertEqual(result[2][0], "pending")
        self.assertIn("after the batch in the queue", result[2][1])

    def test_granted_but_not_yet_queued_counts_as_busy(self):
        prs = [pr(1, "risk: low", "complexity: S", status="success"),
               pr(2, "priority: P0", "risk: low", "complexity: S")]
        self.assertEqual(let_in(prs), [1])

    def test_not_ready(self):
        red = [{"type": "CheckRun", "name": "CI passed", "status": "COMPLETED", "conclusion": "FAILURE"}]
        running = [{"type": "CheckRun", "name": "CI passed", "status": "IN_PROGRESS", "conclusion": None}]
        prs = [pr(1, draft=True), pr(2, mergeable="CONFLICTING"), pr(3, checks=red),
               pr(4, checks=running), pr(5, auto_merge=False), pr(6, checks=[])]
        result = plan(prs)
        self.assertEqual(let_in(prs), [])
        self.assertIn("Draft", result[1][1])
        self.assertIn("conflicts", result[2][1])
        self.assertIn("failed", result[3][1])
        self.assertIn("checks", result[4][1])
        self.assertIn("auto-merge", result[5][1])
        self.assertIn("checks", result[6][1])

    def test_our_own_status_is_not_a_check(self):
        mine = GREEN + [{"type": "StatusContext", "name": "Merge order", "state": "PENDING"}]
        self.assertEqual(let_in([pr(1, "risk: low", "complexity: S", checks=mine)]), [1])

    def test_own_jobs_are_not_checks(self):
        for name in ("Rank pull requests", "merge-order / Rank pull requests",
                     "Mark the batch as in order"):
            mine = GREEN + [{"type": "CheckRun", "name": name, "status": "COMPLETED",
                             "conclusion": "CANCELLED"}]
            self.assertEqual(let_in([pr(1, "risk: low", "complexity: S", checks=mine)]), [1])

    def test_cancelled_check_waits(self):
        cancelled = GREEN + [{"type": "CheckRun", "name": "monk:45 (x86_64)",
                              "status": "COMPLETED", "conclusion": "CANCELLED"}]
        p = pr(1, checks=cancelled)
        self.assertEqual(p.blocker(), "Waiting for checks to pass")

    def test_cancelled_check_can_be_replaced_by_a_newer_run(self):
        cancelled = dict(GREEN[0], conclusion="CANCELLED", workflow_id="images",
                         run_number=4, run_attempt=1)
        replacement = dict(cancelled, conclusion="SUCCESS", run_number=5)
        for checks in ([cancelled, replacement], [replacement, cancelled]):
            self.assertEqual(pr(1, checks=checks).checks_state(), "green")
        for changes, expected in (
            ({"status": "IN_PROGRESS", "conclusion": None}, "pending"),
            ({"conclusion": "FAILURE"}, "red"),
            ({"run_number": 3}, "pending"),
            ({"run_number": 4}, "pending"),
            ({"run_number": 4, "run_attempt": 2}, "green"),
            ({"workflow_id": "other"}, "pending"),
        ):
            with self.subTest(changes=changes):
                self.assertEqual(
                    pr(1, checks=[cancelled, dict(replacement, **changes)]).checks_state(),
                    expected,
                )

    def test_other_failures_remain_blocking(self):
        failed = dict(GREEN[0], conclusion="FAILURE", workflow_id="images",
                      run_number=4, run_attempt=1)
        replacement = dict(failed, conclusion="SUCCESS", run_number=5)
        self.assertEqual(pr(1, checks=[failed, replacement]).checks_state(), "red")

    def test_descriptions_fit(self):
        prs = [pr(n, "priority: P2", "risk: low", "complexity: S") for n in range(1, 9)]
        for _, description in plan(prs).values():
            self.assertLessEqual(len(description), 140)


class Fetch(unittest.TestCase):
    """fetch() reads the GraphQL answer the way GitHub shapes it."""

    ANSWER = {"data": {"repository": {"pullRequests": {
        "pageInfo": {"hasNextPage": False, "endCursor": None},
        "nodes": [{
            "number": 7, "createdAt": "2026-11-28T09:00:00Z", "isDraft": False,
            "mergeable": "MERGEABLE", "isInMergeQueue": False, "headRefOid": "abc",
            "autoMergeRequest": {"enabledAt": "2026-11-28T09:05:00Z"},
            "labels": {"nodes": [{"name": "work"}]},
            "closingIssuesReferences": {"nodes": [{"labels": {"nodes": [
                {"name": "priority: P1"}, {"name": "risk: low"}, {"name": "complexity: S"}]}}]},
            "commits": {"nodes": [{"commit": {"statusCheckRollup": {"contexts": {"nodes": [
                {"__typename": "CheckRun", "name": "CI passed", "status": "COMPLETED",
                 "conclusion": "SUCCESS", "checkSuite": {"workflowRun": {
                     "runNumber": 42, "runAttempt": 1, "workflow": {"id": "images"},
                 }}},
                {"__typename": "StatusContext", "context": "Merge order", "state": "PENDING",
                 "description": "Waiting"},
            ]}}}}]},
        }],
    }}}}

    def test_parse(self):
        with mock.patch.object(merge_order, "gh", return_value=json.dumps(self.ANSWER)):
            [p] = merge_order.fetch("pinniped-os/factory", "main")
        self.assertEqual((p.number, p.auto_merge, p.status), (7, True, "pending"))
        self.assertEqual(p.checks, [dict(GREEN[0], workflow_id="images",
                                         run_number=42, run_attempt=1)])
        self.assertEqual(p.missing_labels(), ["priority: P1", "risk: low", "complexity: S"])
        self.assertIsNone(p.blocker())

    def test_no_checks_yet(self):
        answer = json.loads(json.dumps(self.ANSWER))
        answer["data"]["repository"]["pullRequests"]["nodes"][0]["commits"] = {
            "nodes": [{"commit": {"statusCheckRollup": None}}]}
        with mock.patch.object(merge_order, "gh", return_value=json.dumps(answer)):
            [p] = merge_order.fetch("pinniped-os/factory", "main")
        self.assertEqual(p.blocker(), "Waiting for checks to pass")


WORKFLOWS = Path(__file__).resolve().parents[1] / "workflows"


def top_level(text, key):
    """Return the lines indented under a top-level `key:` of a workflow file."""
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if re.fullmatch(rf"{key}:\s*(#.*)?", line):
            block = []
            for follow in lines[i + 1:]:
                if follow.strip() and not follow.startswith((" ", "#")):
                    break
                block.append(follow)
            return block
    return []


def workflow_name(text):
    match = re.search(r"^name:\s*(.+?)\s*$", text, re.MULTILINE)
    return match.group(1).strip("\"'") if match else None


class Triggers(unittest.TestCase):
    """The ranker must re-run when any workflow that checks a pull request ends.

    GitHub doesn't start workflows from check_suite events that Actions
    created, so workflow_run is the only trigger; without it a pull request
    whose last check isn't from Build images waits for the 15-minute cron.
    """

    def listed(self):
        block = top_level((WORKFLOWS / "merge-order.yml").read_text(), "on")
        start = next(i for i, line in enumerate(block) if re.fullmatch(r"  workflow_run:\s*", line))
        found, in_list = [], False
        for line in block[start + 1:]:
            if re.match(r"  \S", line):
                break
            if re.fullmatch(r"\s+workflows:\s*", line):
                in_list = True
            elif in_list and (item := re.fullmatch(r"\s+-\s+(.+?)\s*", line)):
                found.append(item.group(1).strip("\"'"))
            elif in_list and line.strip():
                break
        return found

    def test_every_pull_request_workflow_is_listed(self):
        listed = self.listed()
        self.assertIn("Build images", listed)
        runs_on_pull_request = {}
        for path in sorted(WORKFLOWS.glob("*.yml")):
            text = path.read_text()
            if any(re.fullmatch(r"  pull_request:\s*(#.*)?", line) for line in top_level(text, "on")):
                runs_on_pull_request[path.name] = workflow_name(text)
        self.assertIn("build.yml", runs_on_pull_request)
        self.assertIn("arm32-spike.yml", runs_on_pull_request)
        for filename, name in runs_on_pull_request.items():
            with self.subTest(workflow=filename):
                self.assertIn(
                    name, listed,
                    f"add {name!r} to workflow_run.workflows in merge-order.yml")

    def test_listed_workflows_exist_and_not_merge_order_itself(self):
        names = {workflow_name(p.read_text()) for p in WORKFLOWS.glob("*.yml")}
        for name in self.listed():
            with self.subTest(workflow=name):
                self.assertIn(name, names)
                self.assertNotEqual(name, "Merge order")


if __name__ == "__main__":
    unittest.main()
