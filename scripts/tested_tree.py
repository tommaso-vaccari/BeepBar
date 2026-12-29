#!/usr/bin/env python3
"""Did this git tree pass the full gate on `dev`? (#945)

The tests run once, on `dev` (.github/workflows/gate.yml). A green run records the tree it passed as an
artifact named `gate-<tree hash>`; the dev -> main PR and the release on `main` only look for it, and stop
without it. The tree, not the commit: neither the PR's merge commit nor the commit that lands on `main` is
the head of `dev`, but with nothing on `main` that `dev` lacks, all three hold the same files.

Any doubt stops: no artifact, an expired one, a run that is red, cancelled or not finished, of another
workflow or branch, of a fork, or an API error. Forks can upload artifacts of any name into this repository,
so the run behind the artifact is what is trusted, never the name alone. Standard library only.

The same rule lets the gate skip a job that a pull request into `dev` already passed on these very files
(#959). The PR job that passed records an artifact `proof-<job>-<toolchain>-<tree>`; the toolchain is in the
name because the same files built by another one are not the same test. Here doubt means run: an error of any
kind answers "not proven" and never fails the job. A skipped PR job recorded nothing, so it proves nothing.

Usage: tested_tree.py require   (fails unless the tree of HEAD passed)
       tested_tree.py marker    (writes `marker=gate-<tree>` to $GITHUB_OUTPUT, for the gate's own record)
       tested_tree.py proof-name <job> <toolchain>   (writes `name=` for a PR job's record)
       tested_tree.py proven <job> <toolchain>       (writes `proven=true|false`)
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess

GATE = ".github/workflows/gate.yml"
EVENTS = {"push", "workflow_dispatch"}
# The PR jobs whose success stands in for the same job of the gate: each runs the same tests with the same
# script on a PR into `dev`. Jobs a PR does not run (arm64, the Release app) are not here and always run.
PROOFS = {
    "mac-tests": (".github/workflows/ci.yml", "Test (dev)"),
    "windows-core-x64": (".github/workflows/windows-core.yml", "Windows Core x64"),
    "windows-app-x64": (".github/workflows/windows-app.yml", "Windows App x64"),
}
MISSING = ("no green \"Full gate\" run on dev holds these files. Wait for the run of the dev head to finish, or start "
           "it (Actions > Full gate > Run workflow on dev), then re-run this job. If main has commits that dev lacks, "
           "merge main into dev first: the gate must pass on the merged files.")


def github(path: str) -> dict:
    return json.loads(subprocess.run(["gh", "api", path], check=True, stdout=subprocess.PIPE, text=True, timeout=60).stdout)


def gate_run(api, repository: str, marker: str) -> str | None:
    """The id of the green gate run on `dev` of this repository that recorded `marker`, or None."""
    for artifact in api(f"repos/{repository}/actions/artifacts?name={marker}&per_page=100")["artifacts"]:
        source = artifact["workflow_run"]
        if artifact["name"] != marker or artifact["expired"] or source["head_repository_id"] != source["repository_id"]:
            continue
        run = api(f"repos/{repository}/actions/runs/{source['id']}")
        if (run["conclusion"] == "success" and run["event"] in EVENTS and run["head_branch"] == "dev"
                and run["path"].split("@")[0] == GATE and run["head_repository"]["full_name"].lower() == repository.lower()):
            return str(run["id"])
    return None


def proof_name(job: str, toolchain: str, tree_hash: str) -> str:
    return f"proof-{job}-{toolchain}-{tree_hash}"


def proof_run(api, repository: str, job: str, toolchain: str, tree_hash: str) -> str | None:
    """The id of the pull request run of this repository whose `job` passed on these files, or None.

    The job's own conclusion, not the run's: another job of the run failing says nothing about this one."""
    try:
        workflow, name = PROOFS[job]
        marker = proof_name(job, toolchain, tree_hash)
        for artifact in api(f"repos/{repository}/actions/artifacts?name={marker}&per_page=100")["artifacts"]:
            source = artifact["workflow_run"]
            if artifact["name"] != marker or artifact["expired"] or source["head_repository_id"] != source["repository_id"]:
                continue
            run = api(f"repos/{repository}/actions/runs/{source['id']}")
            if (run["event"] != "pull_request" or run["path"].split("@")[0] != workflow
                    or run["head_repository"]["full_name"].lower() != repository.lower()):
                continue
            jobs = api(f"repos/{repository}/actions/runs/{source['id']}/jobs?filter=latest&per_page=100")["jobs"]
            if any(found["name"] == name and found["conclusion"] == "success" for found in jobs):
                return str(run["id"])
    except Exception as error:
        print(f"::warning::cannot look for a proof of {job} ({type(error).__name__}: {error}): running it")
    return None


def output(line: str) -> None:
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as handle:
        handle.write(f"{line}\n")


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
    parser.add_argument("command", choices=["require", "marker", "proof-name", "proven"])
    parser.add_argument("job", nargs="?", choices=sorted(PROOFS))
    parser.add_argument("toolchain", nargs="?")
    args = parser.parse_args(argv)
    if args.command in ("proof-name", "proven") and not args.toolchain:
        parser.error(f"{args.command} needs a job and a toolchain")
    marker = f"gate-{tree()}"
    if args.command == "require":
        run = require(github, os.environ["GITHUB_REPOSITORY"], marker)
        print(f"::notice::these files passed the full gate in run {run}")
    elif args.command == "marker":
        output(f"marker={marker}")
    elif args.command == "proof-name":
        output(f"name={proof_name(args.job, args.toolchain, tree())}")
    else:
        repository = os.environ["GITHUB_REPOSITORY"]
        run = proof_run(github, repository, args.job, args.toolchain, tree())
        if run:
            print(f"::notice::{args.job} already passed on these files: "
                  f"{os.environ['GITHUB_SERVER_URL']}/{repository}/actions/runs/{run}")
        output(f"proven={'true' if run else 'false'}")


if __name__ == "__main__":
    main()
