"""Classify completed Actions runs without treating manual cancellation as capacity."""

import json
import re
import subprocess
import sys

CAPACITY = re.compile(r"not acquired by runner", re.I)
MANUAL = re.compile(r"cancel(?:l)?ed by|manually cancel", re.I)


def api(path, *, paginated=False):
    command = ["gh", "api", path]
    if paginated:
        command += ["--paginate", "--slurp"]
    return json.loads(subprocess.check_output(command, text=True))


def classify(jobs, annotations):
    """Return capacity only with positive evidence for every unstarted job."""
    if not jobs or any(job.get("status") != "completed" for job in jobs):
        return "other"
    shortfalls = []
    for job in jobs:
        conclusion = job.get("conclusion")
        if conclusion in ("success", "skipped", "neutral"):
            continue
        if (conclusion == "cancelled" and job.get("runner_id") == 0
                and job.get("steps") in (None, [])):
            shortfalls.append(job)
        else:
            return "other"
    if not shortfalls:
        return "success"
    for job in shortfalls:
        # The API's check-run URL is authoritative; use job ID for older responses.
        check_id = str(job.get("check_run_url") or job.get("id", "")).rsplit("/", 1)[-1]
        if not check_id.isdecimal():
            return "other"
        try:
            messages = annotations(check_id)
        except (subprocess.CalledProcessError, ValueError, KeyError, TypeError):
            return "other"
        if any(MANUAL.search(message) for message in messages):
            return "other"
        if not any(CAPACITY.search(message) for message in messages):
            return "other"
    return "capacity"


def classify_run(repo, run_id, query=api):
    pages = query(f"repos/{repo}/actions/runs/{run_id}/jobs?per_page=100", paginated=True)
    jobs = [job for page in pages for job in page["jobs"]]

    def annotations(check_id):
        pages = query(f"repos/{repo}/check-runs/{check_id}/annotations?per_page=100", paginated=True)
        return [entry["message"] for page in pages for entry in page]

    return classify(jobs, annotations)


if __name__ == "__main__":
    try:
        print(classify_run(sys.argv[1], sys.argv[2]))
    except (subprocess.CalledProcessError, ValueError, KeyError, TypeError) as error:
        print(f"Cannot classify workflow run: {error}", file=sys.stderr)
        print("other")
