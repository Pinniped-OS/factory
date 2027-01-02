"""Tests for merge_order.py. Run: python3 -m unittest -v"""

import json
import unittest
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


def group_run(run_id, branch="gh-readonly-queue/main/pr-1-aaa", **kw):
    return {"id": run_id, "event": "merge_group", "status": "in_progress",
            "path": ".github/workflows/build.yml", "head_branch": branch, **kw}


class CancelDropped(unittest.TestCase):
    """cancel_dropped() only ever stops builds whose queue branch is gone."""

    REPO = "pinniped-os/factory"
    LIVE = "gh-readonly-queue/main/pr-1-aaa"
    GONE = "gh-readonly-queue/main/pr-2-bbb"

    def run_it(self, runs, lookup=None, cancel=202):
        """Run it against a fake GitHub; return the calls it made, in order."""
        calls = []

        def gh(*args, input=None):
            calls.append("list")
            self.assertEqual(args[0], "api")
            self.assertIn("/actions/workflows/build.yml/runs?event=merge_group", args[1])
            return json.dumps({"workflow_runs": runs})

        def gh_status(*args):
            if args[0] == "--method":
                self.assertEqual(args[1], "POST")
                calls.append(args[2].removeprefix(f"repos/{self.REPO}/actions/runs/"))
                return cancel
            branch = args[0].removeprefix(f"repos/{self.REPO}/git/ref/heads/")
            calls.append(branch)
            if lookup is not None:
                return lookup
            return 200 if branch == self.LIVE else 404

        self.calls = calls
        with mock.patch.object(merge_order, "gh", gh), \
                mock.patch.object(merge_order, "gh_status", gh_status), \
                mock.patch("builtins.print"):
            merge_order.cancel_dropped(self.REPO)
        return calls

    def cancelled(self, *args, **kw):
        return [c for c in self.run_it(*args, **kw) if c.endswith("/cancel")]

    def test_cancels_a_build_whose_branch_is_gone(self):
        self.assertEqual(self.cancelled([group_run(5, self.GONE)]), ["5/cancel"])

    def test_never_cancels_a_build_whose_branch_exists(self):
        for status in ("queued", "in_progress", "waiting", "pending", "requested"):
            with self.subTest(status=status):
                self.assertEqual(self.cancelled([group_run(5, self.LIVE, status=status)]), [])

    def test_picks_the_dropped_ones_out_of_a_mix(self):
        runs = [group_run(1, self.LIVE), group_run(2, self.GONE),
                group_run(3, self.LIVE, status="queued"), group_run(4, self.GONE, status="queued")]
        self.assertEqual(self.cancelled(runs), ["2/cancel", "4/cancel"])

    def test_never_touches_anything_but_a_merge_group_build(self):
        # The list is already filtered; this holds if GitHub ever ignores that.
        for changes in ({"event": "pull_request"}, {"event": "push"}, {"event": "schedule"},
                        {"event": None}, {"head_branch": "main"}, {"head_branch": "claude/fix"},
                        {"head_branch": None}, {"path": ".github/workflows/iso.yml"},
                        {"status": "completed"}):
            with self.subTest(changes=changes):
                run = {**group_run(5, self.GONE), **changes}
                self.assertEqual(self.run_it([run]), ["list"])

    def test_looks_up_branches_only_after_listing_the_runs(self):
        # The other way round, a group made in between would look dropped.
        self.assertEqual(self.run_it([group_run(5, self.GONE)]),
                         ["list", self.GONE, "5/cancel"])

    def test_a_failed_lookup_is_not_a_missing_branch(self):
        for status in (301, 401, 403, 429, 500, 502, 503):
            with self.subTest(status=status), self.assertRaises(RuntimeError):
                self.run_it([group_run(5, self.GONE)], lookup=status)
            self.assertNotIn("5/cancel", self.calls)

    def test_no_answer_is_not_a_missing_branch(self):
        for stdout in ("", "gh: could not connect", '{"message": "Not Found"}'):
            done = mock.Mock(stdout=stdout, stderr="404")
            with self.subTest(stdout=stdout), \
                    mock.patch.object(merge_order.subprocess, "run", return_value=done), \
                    self.assertRaises(RuntimeError):
                merge_order.branch_exists(self.REPO, self.GONE)

    def test_reads_the_status_line(self):
        for line, exists in (("HTTP/2.0 200 OK", True), ("HTTP/1.1 404 Not Found", False)):
            done = mock.Mock(stdout=f"{line}\r\nServer: github.com\r\n\r\n{{}}", stderr="")
            with self.subTest(line=line), \
                    mock.patch.object(merge_order.subprocess, "run", return_value=done):
                self.assertIs(merge_order.branch_exists(self.REPO, self.GONE), exists)

    def test_a_build_that_just_finished_is_fine(self):
        self.assertEqual(self.cancelled([group_run(5, self.GONE)], cancel=409), ["5/cancel"])

    def test_a_refused_cancel_fails_after_trying_the_rest(self):
        with self.assertRaisesRegex(RuntimeError, "HTTP 403"):
            self.run_it([group_run(5, self.GONE), group_run(6, self.GONE)], cancel=403)
        self.assertIn("6/cancel", self.calls)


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


if __name__ == "__main__":
    unittest.main()
