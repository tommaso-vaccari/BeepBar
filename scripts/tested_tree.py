#!/usr/bin/env python3
"""Did this git tree pass the full gate on `dev`? (#945)

The tests run once, on `dev` (.github/workflows/gate.yml). A green run records the tree it passed as an
artifact named `gate-<tree hash>`; the dev -> main PR and the release on `main` only look for it, and stop
without it. The release files built on the PR are found the same way (`build_run`, used by publish_release.py).
The tree, not the commit: neither the PR's merge commit nor the commit that lands on `main` is
the head of `dev`, but with nothing on `main` that `dev` lacks, all three hold the same files.

Any doubt stops: no artifact, an expired one, a run that is red, cancelled or not finished, of another
workflow or branch, of a fork, or an API error. Forks can upload artifacts of any name into this repository,
so the run behind the artifact is what is trusted, never the name alone. Standard library only.

Usage: tested_tree.py require   (fails unless the tree of HEAD passed)
       tested_tree.py marker    (writes `marker=gate-<tree>` to $GITHUB_OUTPUT, for the gate's own record)
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess

GATE = ".github/workflows/gate.yml"
RECORD_JOB = "Record the tree that passed"
RELEASE_PR = ".github/workflows/release-pr.yml"
EVENTS = {"push", "workflow_dispatch"}
MISSING = ("no green \"Full gate\" run on dev holds these files. Wait for the run of the dev head to finish, or start "
           "it (Actions > Full gate > Run workflow on dev), then re-run this job. If main has commits that dev lacks, "
           "merge main into dev first: the gate must pass on the merged files.")


def github(path: str) -> dict:
    return json.loads(subprocess.run(["gh", "api", path], check=True, stdout=subprocess.PIPE, text=True, timeout=60).stdout)


def trusted_run(api, repository: str, name: str, workflow: str, events: set[str], accept) -> str | None:
    """The id of the newest run of `workflow` on `dev` of this repository that holds the artifact `name` and
    that `accept` takes, or None."""
    for artifact in api(f"repos/{repository}/actions/artifacts?name={name}&per_page=100")["artifacts"]:
        source = artifact["workflow_run"]
        if artifact["name"] != name or artifact["expired"] or source["head_repository_id"] != source["repository_id"]:
            continue
        run = api(f"repos/{repository}/actions/runs/{source['id']}")
        if (run["event"] in events and run["head_branch"] == "dev" and run["path"].split("@")[0] == workflow
                and run["head_repository"]["full_name"].lower() == repository.lower() and accept(run)):
            return str(run["id"])
    return None


def gate_run(api, repository: str, marker: str) -> str | None:
    """The gate run that recorded `marker`. It is green, or still running with its record job passed: that job
    needs every test job, and the gate's last job re-runs the release PR check while the run is open (#956)."""
    def passed(run: dict) -> bool:
        if run["conclusion"] is not None:
            return run["conclusion"] == "success"
        jobs = api(f"repos/{repository}/actions/runs/{run['id']}/jobs?filter=latest&per_page=100")["jobs"]
        return any(job["name"] == RECORD_JOB and job["conclusion"] == "success" for job in jobs)
    return trusted_run(api, repository, marker, GATE, EVENTS, passed)


def build_run(api, repository: str, name: str, in_history) -> str | None:
    """The run of the release PR that built the release files `name` (#956): green, and from a commit that
    `in_history` finds in the commit being checked, so the published "built from" commit is in `main`."""
    return trusted_run(api, repository, name, RELEASE_PR, {"pull_request"},
                       lambda run: run["conclusion"] == "success" and in_history(run["head_sha"]))


def require(api, repository: str, marker: str) -> str:
    try:
        run = gate_run(api, repository, marker)
    except Exception as error:
        raise SystemExit(f"::error::cannot ask GitHub for the gate of this tree ({type(error).__name__}: {error}). "
                         "Re-run this job.")
    if not run:
        raise SystemExit(f"::error::{MISSING}")
    return run


def tree() -> str:
    return subprocess.run(["git", "rev-parse", "HEAD^{tree}"], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("command", choices=["require", "marker"])
    args = parser.parse_args(argv)
    marker = f"gate-{tree()}"
    if args.command == "require":
        run = require(github, os.environ["GITHUB_REPOSITORY"], marker)
        print(f"::notice::these files passed the full gate in run {run}")
    else:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as handle:
            handle.write(f"marker={marker}\n")


if __name__ == "__main__":
    main()
