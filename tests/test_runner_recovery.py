"""Exercise the shared classifier and exact Darwin target selection."""

import base64
import datetime as dt
import json
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from runner_capacity import classify
from darwin_target import choose

REPO = "SolidRhino/omp-nix"
SHA = "a" * 40
TAG = "v19.8.14"
NOW = dt.datetime(2026, 12, 25, 0, 0, tzinfo=dt.timezone.utc)
CAPACITY = "The job was not acquired by Runner of type hosted even after multiple attempts"
MANUAL = "The run was canceled by @user."


def job(conclusion, runner=0, steps=None, id=1):
    return {"status": "completed", "conclusion": conclusion, "runner_id": runner,
            "steps": [] if steps is None else steps, "id": id}


class CapacityTest(unittest.TestCase):
    def test_positive_evidence(self):
        jobs = [job("success", 12), job("cancelled", id=2), job("skipped")]
        self.assertEqual(classify(jobs, lambda _: [CAPACITY]), "capacity")
        self.assertEqual(classify(jobs, lambda _: [MANUAL]), "other")
        self.assertEqual(classify(jobs, lambda _: [MANUAL, CAPACITY]), "other")
        self.assertEqual(classify(jobs, lambda _: []), "other")

    def test_real_failures_veto(self):
        for failure in (job("failure", 12), job("cancelled", 12), job("cancelled", steps=[{}]), job("timed_out")):
            self.assertEqual(classify([job("cancelled"), failure], lambda _: [CAPACITY]), "other")

    def test_missing_permission_or_incomplete_is_not_capacity(self):
        def unavailable(_):
            raise subprocess.CalledProcessError(1, "gh")
        self.assertEqual(classify([job("cancelled")], unavailable), "other")
        self.assertEqual(classify([], lambda _: [CAPACITY]), "other")
        self.assertEqual(classify([job("success")], lambda _: []), "success")


class TargetTest(unittest.TestCase):
    def fixture(self, *, status=None, jobs=None, messages=None, attempt=1, age=0, prior_repo=REPO):
        def query(path, paginated=False):
            endpoint = path.removeprefix(f"repos/{REPO}/")
            if endpoint == "releases/latest":
                return {"tag_name": TAG, "draft": False, "prerelease": False}
            if endpoint in (f"commits/{TAG}", f"commits/{SHA}"):
                return {"sha": SHA}
            if endpoint == f"contents/versions.json?ref={SHA}":
                return {"content": base64.b64encode(json.dumps({"ompVersions": {"version": TAG[1:]}}).encode()).decode()}
            if endpoint.startswith("actions/artifacts?"):
                return [{"artifacts": [] if status is None else [{"name": f"darwin-target-{SHA}", "created_at": "2026-12-24T20:00:00Z",
                                                                   "expired": False, "workflow_run": {"id": 10}}]}]
            if endpoint == "actions/runs/10":
                return {"event": "workflow_run", "name": "Darwin check", "head_branch": "main", "head_repository": {"full_name": prior_repo},
                        "status": status, "run_attempt": attempt, "updated_at": (NOW - dt.timedelta(minutes=age)).isoformat()}
            if endpoint.startswith("actions/runs/10/jobs?"):
                return [{"jobs": jobs}]
            if endpoint.startswith("check-runs/1/annotations?"):
                return [[{"message": message} for message in messages]]
            raise AssertionError(f"Unexpected API endpoint: {endpoint}")
        return query

    def test_published_artifact_and_noop_recover_exact_target(self):
        self.assertEqual(choose(REPO, SHA, False, self.fixture(), NOW), SHA)
        self.assertEqual(choose(REPO, "", True, self.fixture(), NOW), SHA)
        self.assertEqual(choose(REPO, "", False, self.fixture(), NOW), "")
        with self.assertRaises(ValueError):
            choose(REPO, "main", True, self.fixture(), NOW)

    def test_running_or_verified_do_not_duplicate(self):
        self.assertEqual(choose(REPO, "", True, self.fixture(status="queued"), NOW), "")
        self.assertEqual(choose(REPO, "", True, self.fixture(status="completed", jobs=[job("success")]), NOW), "")
        # An arbitrary fork marker must not suppress the real verification.
        self.assertEqual(choose(REPO, "", True, self.fixture(status="queued", prior_repo="fork/omp"), NOW), SHA)

    def test_capacity_recovers_after_retry_budget_or_stale_followup(self):
        kwargs = dict(status="completed", jobs=[job("cancelled")], messages=[CAPACITY])
        self.assertEqual(choose(REPO, "", True, self.fixture(**kwargs, attempt=4), NOW), SHA)
        self.assertEqual(choose(REPO, "", True, self.fixture(**kwargs, age=50), NOW), SHA)
        self.assertEqual(choose(REPO, "", True, self.fixture(**kwargs, age=1), NOW), "")

    def test_manual_cancel_and_actual_failure_are_never_recovered(self):
        for jobs, messages in (([job("cancelled")], [MANUAL]), ([job("failure", 5)], [])):
            self.assertEqual(choose(REPO, "", True, self.fixture(status="completed", jobs=jobs, messages=messages, attempt=4), NOW), "")


if __name__ == "__main__":
    unittest.main()
