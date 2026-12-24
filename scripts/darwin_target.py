"""Choose an exact published commit for a non-blocking Darwin check."""

import base64
import datetime as dt
import json
from pathlib import Path
import re
import subprocess
import sys

from runner_capacity import api, classify_run

SHA = re.compile(r"[0-9a-f]{40}")
TAG = re.compile(r"v?[0-9]+\.[0-9]+\.[0-9]+")


def checked_sha(repo, candidate, query):
    if not isinstance(candidate, str) or not SHA.fullmatch(candidate):
        raise ValueError("Invalid published commit SHA")
    if query(f"repos/{repo}/commits/{candidate}")["sha"] != candidate:
        raise ValueError("Published commit does not resolve to itself")
    return candidate


def latest_release_sha(repo, query):
    release = query(f"repos/{repo}/releases/latest")
    tag = release["tag_name"]
    if release.get("draft") is not False or release.get("prerelease") is not False or not TAG.fullmatch(tag):
        raise ValueError("Latest wrapper release is not a published stable tag")
    candidate = checked_sha(repo, query(f"repos/{repo}/commits/{tag}")["sha"], query)
    source = query(f"repos/{repo}/contents/versions.json?ref={candidate}")
    manifest = json.loads(base64.b64decode(source["content"]))
    if manifest["ompVersions"]["version"] != tag.removeprefix("v"):
        raise ValueError("Latest wrapper release tag does not match its version manifest")
    return candidate


def may_check_again(repo, candidate, query, now):
    """A durable marker records the previous run even when no runner started.

    Recheck only previously unverified capacity failures (never manual cancels
    or code failures). A completed series can get a fresh chance on a later
    release poll, including when its separate retry workflow was unavailable.
    """
    name = f"darwin-target-{candidate}"
    pages = query(f"repos/{repo}/actions/artifacts?name={name}&per_page=100", paginated=True)
    artifacts = [a for p in pages for a in p["artifacts"] if a.get("name") == name and not a.get("expired")]
    for artifact in sorted(artifacts, key=lambda a: a["created_at"], reverse=True):
        prior_id = artifact.get("workflow_run", {}).get("id")
        if not isinstance(prior_id, int):
            continue
        run = query(f"repos/{repo}/actions/runs/{prior_id}")
        # A marker from an arbitrary PR or another workflow is not evidence.
        if (run.get("name") != "Darwin check" or run.get("head_branch") != "main"
                or run.get("event") != "workflow_run" or run.get("head_repository", {}).get("full_name") != repo):
            continue
        if run.get("status") != "completed":
            return False
        outcome = classify_run(repo, prior_id, query)
        if outcome != "capacity":
            return False
        # Normally ci-followup immediately gives the cancelled legs up to four
        # attempts. A later poll can recover even if that retry action failed.
        updated = dt.datetime.fromisoformat(run["updated_at"].replace("Z", "+00:00"))
        return run.get("run_attempt", 0) >= 4 or now - updated >= dt.timedelta(minutes=45)
    return True


def choose(repo, published, allow_recovery, query=api, now=None):
    if published:
        candidate = checked_sha(repo, published, query)
    elif allow_recovery:
        candidate = latest_release_sha(repo, query)
    else:
        return ""
    if may_check_again(repo, candidate, query, now or dt.datetime.now(dt.timezone.utc)):
        return candidate
    return ""


if __name__ == "__main__":
    try:
        artifact = Path("published-sha/sha")
        published = artifact.read_text().strip() if artifact.exists() else ""
        print(choose(sys.argv[1], published, sys.argv[2] == "success"))
    except (subprocess.CalledProcessError, ValueError, KeyError, TypeError, OSError) as error:
        raise SystemExit(f"Cannot select a published Darwin target: {error}") from error
