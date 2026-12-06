"""Tests for build_failures.py. Run: python3 -m unittest discover -s .github/scripts -p test_build_failures.py"""

import json
import os
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

import build_failures
from build_failures import SHARED, actions, key_of, ref_for_job, summarize

ROOT = Path(__file__).resolve().parents[2]
RUN = "https://github.com/Pinniped-OS/factory/actions/runs/42"
KNOWN = {"monk:45", "monk:45-droidc", "hooded:45-sdm845", "monk:45-rpi"}


def job(name, conclusion="success"):
    return {"name": name, "conclusion": conclusion, "html_url": f"{RUN}/job/{abs(hash(name))}"}


def run_jobs(**overrides):
    """A scheduled run's jobs, as build.yml names them, all passing."""
    names = [
        "Read images.toml", "Test signature checking", "Build droidc (x86_64)",
        "Build droidc (aarch64)", "Test the merge order script", "Test the tag scheme",
        "Mirror the Fedora base",
        "monk:45 (x86_64)", "monk:45 (aarch64)",
        "monk:45-droidc (aarch64)", "monk:45-droidc (x86_64)",
        "hooded:45-sdm845 (aarch64)", "monk:45-rpi (aarch64)",
        "Bring-up toolbox / Build and test bringup",
        "CI passed",
        "Publish monk:45", "Publish monk:45-droidc", "Publish hooded:45-sdm845",
        "Publish the image catalog",
    ]
    return [job(n, overrides.get(n, "success")) for n in names]


class JobNames(unittest.TestCase):
    def test_every_build_and_publish_job_maps_to_its_image(self):
        known = build_failures.known_refs(str(ROOT / "images.toml"))
        output = subprocess.run(
            ["python3", str(ROOT / ".github/scripts/matrix.py"), str(ROOT / "images.toml")],
            cwd=ROOT, capture_output=True, text=True, check=True,
        )
        lines = output.stdout.splitlines()
        build = json.loads(lines[0].removeprefix("build="))["include"]
        merge = json.loads(lines[1].removeprefix("merge="))["include"]
        # The job names build.yml gives these matrix entries.
        for e in build:
            self.assertEqual(ref_for_job(f"{e['image']}:{e['tag']} ({e['arch']})", known), f"{e['image']}:{e['tag']}")
        for e in merge:
            self.assertEqual(ref_for_job(f"Publish {e['image']}:{e['tag']}", known), f"{e['image']}:{e['tag']}")

    def test_exact_tags_only(self):
        self.assertEqual(ref_for_job("monk:45-droidc (aarch64)", KNOWN), "monk:45-droidc")
        self.assertEqual(ref_for_job("monk:45 (aarch64)", KNOWN), "monk:45")
        self.assertEqual(ref_for_job("Boot monk:45 (x86_64)", KNOWN), "monk:45")
        self.assertIsNone(ref_for_job("monk:46 (x86_64)", KNOWN))
        self.assertIsNone(ref_for_job("Build droidc (x86_64)", KNOWN))
        self.assertIsNone(ref_for_job("Bring-up toolbox / Build and test bringup", KNOWN))


class Summarize(unittest.TestCase):
    def test_all_green(self):
        failures, recovered = summarize(run_jobs(), KNOWN)
        self.assertEqual(failures, {})
        self.assertEqual(recovered, {"monk:45", "monk:45-droidc", "hooded:45-sdm845", "monk:45-rpi", SHARED})

    def test_one_arch_fails(self):
        jobs = run_jobs(**{
            "hooded:45-sdm845 (aarch64)": "failure", "CI passed": "failure",
            # publish needs every build, so every publish is skipped
            "Publish monk:45": "skipped", "Publish monk:45-droidc": "skipped",
            "Publish hooded:45-sdm845": "skipped", "Publish the image catalog": "skipped",
        })
        failures, recovered = summarize(jobs, KNOWN)
        self.assertEqual(set(failures), {"hooded:45-sdm845"})
        self.assertEqual([j["name"] for j in failures["hooded:45-sdm845"]], ["hooded:45-sdm845 (aarch64)"])
        # Built but not published: not a recovery.
        self.assertNotIn("monk:45", recovered)
        # monk:45-rpi has no publish job and built fine.
        self.assertIn("monk:45-rpi", recovered)
        self.assertNotIn(SHARED, recovered)

    def test_shared_and_timeouts(self):
        jobs = run_jobs(**{"Mirror the Fedora base": "failure", "monk:45 (x86_64)": "timed_out",
                           "monk:45-droidc (x86_64)": "cancelled", "CI passed": "failure"})
        failures, _ = summarize(jobs, KNOWN)
        self.assertEqual(set(failures), {SHARED, "monk:45", "monk:45-droidc"})
        self.assertEqual([j["name"] for j in failures[SHARED]], ["Mirror the Fedora base"])

    def test_aggregate_alone_reports_shared(self):
        failures, _ = summarize(run_jobs(**{"CI passed": "failure"}), KNOWN)
        self.assertEqual(set(failures), {SHARED})


class Actions(unittest.TestCase):
    def issue(self, number, key, title=None):
        body = f"text\n<!-- build-failure: {key} -->" if key else "no marker"
        return {"number": number, "title": title or f"Daily build failing: {key}", "body": body}

    def test_opens_one_issue_per_image(self):
        failures = {"monk:45": [job("monk:45 (x86_64)", "failure")], SHARED: [job("Mirror the Fedora base", "failure")]}
        todo = actions([], failures, set(), RUN)
        self.assertEqual([(k, t) for k, t, _ in todo],
                         [("create", "Daily build failing: monk:45"), ("create", "Daily build failing: shared jobs")])
        body = todo[0][2]
        self.assertIn(RUN, body)
        self.assertIn("monk:45 (x86_64)", body)
        self.assertIn("<!-- build-failure: monk:45 -->", body)
        self.assertEqual(key_of({"title": "x", "body": body}), "monk:45")

    def test_comments_on_the_open_issue_instead_of_a_new_one(self):
        failures = {"monk:45": [job("monk:45 (x86_64)", "failure")]}
        renamed = self.issue(7, "monk:45", title="monk is broken again")
        todo = actions([renamed, self.issue(9, "monk:45")], failures, set(), RUN)
        self.assertEqual([(k, t) for k, t, _ in todo], [("comment", 7)])

    def test_title_fallback_without_marker(self):
        issue = {"number": 3, "title": "Daily build failing: monk:45", "body": None}
        self.assertEqual(key_of(issue), "monk:45")
        self.assertIsNone(key_of({"number": 4, "title": "Something else", "body": ""}))

    def test_closes_issues_of_images_that_pass(self):
        open_issues = [self.issue(1, "monk:45"), self.issue(2, "monk:45-droidc"), self.issue(3, SHARED)]
        failures = {"monk:45-droidc": [job("monk:45-droidc (x86_64)", "failure")]}
        todo = actions(open_issues, failures, {"monk:45", "hooded:45-sdm845"}, RUN)
        self.assertEqual([(k, t) for k, t, _ in todo], [("comment", 2), ("close", 1)])


class Main(unittest.TestCase):
    def test_end_to_end_with_a_fake_api(self):
        calls = []
        jobs = run_jobs(**{"monk:45 (x86_64)": "failure", "CI passed": "failure"})
        open_issues = [{"number": 5, "title": "Daily build failing: hooded:45-sdm845",
                        "body": "<!-- build-failure: hooded:45-sdm845 -->"},
                       {"number": 6, "title": "PR", "body": "", "pull_request": {}}]

        def request(self, method, path, body=None):
            calls.append((method, path, body))
            if path.startswith("actions/runs/42/jobs"):
                return {"jobs": jobs}, None
            if path.startswith("issues?"):
                return open_issues, None
            if method == "POST" and path == "issues":
                return {"number": 11}, None
            return {}, None

        env = {"GH_TOKEN": "t", "GITHUB_REPOSITORY": "Pinniped-OS/factory", "RUN_ID": "42",
               "RUN_URL": RUN, "RUN_CONCLUSION": "failure"}
        with patch.dict(os.environ, env), patch.object(build_failures.GitHub, "request", request), \
                patch.object(build_failures, "known_refs", return_value=KNOWN), \
                patch("builtins.print"):
            build_failures.main()
        made = [(m, p) for m, p, _ in calls]
        self.assertIn(("POST", "issues"), made)
        created = next(b for m, p, b in calls if (m, p) == ("POST", "issues"))
        self.assertEqual(created["title"], "Daily build failing: monk:45")
        self.assertEqual(created["labels"], ["build-failure"])
        # Every hooded:45-sdm845 job passed, so #5 closes.
        self.assertIn(("PATCH", "issues/5"), made)
        self.assertNotIn(("PATCH", "issues/6"), made)

    def test_rejects_a_bad_run_id(self):
        env = {"GH_TOKEN": "t", "GITHUB_REPOSITORY": "o/r", "RUN_ID": "1/../x",
               "RUN_URL": RUN, "RUN_CONCLUSION": "failure"}
        with patch.dict(os.environ, env), self.assertRaises(SystemExit):
            build_failures.main()


if __name__ == "__main__":
    unittest.main()
