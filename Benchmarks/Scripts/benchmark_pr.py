#!/usr/bin/env python3
"""Pull request tools for the allocation gate, run from the default branch.

`comment` keeps one comment per pull request in sync with its latest Benchmarks
run. `resolve` and `accept` commit a run's capture to the pull request branch
when a maintainer adds the `accept-benchmarks` label. `fix-main` proposes the
capture as a pull request when the gate fails on the default branch.

These commands only read data from Benchmarks artifacts, which they validate;
they never build or run pull request code.

Exit codes: 0 for success or nothing to do, 1 for a rejected adoption or a
failed GitHub or git operation, 2 for invalid input.
"""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import urllib.parse

import benchmark_thresholds as thresholds

LABEL = "accept-benchmarks"
MARKER = "<!-- benchmark-allocations -->"
BOT_LOGIN = "github-actions[bot]"
BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"
FIX_BRANCH = "benchmarks/adopt-main"
ADOPT = "python3 Benchmarks/Scripts/benchmark_thresholds.py adopt"
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,199}")
SHA = re.compile(r"[0-9a-f]{40}(?:[0-9a-f]{24})?")
# Any branch name Git accepts, but no control characters that could split step outputs.
BRANCH = re.compile(r"[^\x00-\x1f\x7f]+")
MAX_ROWS = 10_000
PULL_JQ = (
    "[.[] | {number, head_sha: .head.sha, head_ref: .head.ref, "
    "head_repository: .head.repo.full_name, labels: [.labels[].name]}]"
)


class InputError(Exception):
    """An invalid event, report or argument (exit 2)."""


def gh(*arguments, payload=None, check=True):
    result = subprocess.run(
        ["gh", *arguments], input=None if payload is None else json.dumps(payload),
        capture_output=True, text=True,
    )
    if check and result.returncode != 0:
        raise thresholds.AdoptionError(
            f"`gh {' '.join(arguments[:3])}` failed: {result.stderr.strip()}"
        )
    return result.stdout


def git(*arguments, stdin=None):
    try:
        return subprocess.run(
            ["git", *arguments], input=stdin, check=True, capture_output=True, text=True,
        ).stdout.rstrip("\n")
    except subprocess.CalledProcessError as error:
        raise thresholds.AdoptionError(
            f"`git {' '.join(arguments[:2])}` failed: {error.stderr.strip()}"
        ) from error


def write_summary(text):
    print(text)
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as file:
            file.write(text + "\n")


def repository():
    value = os.environ.get("GITHUB_REPOSITORY", "")
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", value):
        raise InputError("GITHUB_REPOSITORY is not set.")
    return value


def read_event(path):
    try:
        event = json.loads(Path(path).read_text())
    except (OSError, ValueError) as error:
        raise InputError(f"Cannot read the event payload: {error}") from error
    if not isinstance(event, dict):
        raise InputError("The event payload is not an object.")
    return event


def is_count(value):
    return isinstance(value, int) and not isinstance(value, bool) and 0 <= value < 10**15


def load_report(directory):
    """Returns `(benchmarks, rows)` from a capture's `report.json`, or `None` if absent.

    Pull request runs produce the report, so every field is checked before use.
    """
    path = Path(directory) / "report.json"
    if not path.is_file():
        return None
    try:
        report = json.loads(path.read_text())
    except (OSError, ValueError) as error:
        raise InputError(f"Cannot read {path.name}: {error}") from error
    if (not isinstance(report, dict) or report.get("schema") != 1
            or report.get("metric") != thresholds.METRIC):
        raise InputError("Unsupported allocation report format.")
    benchmarks, entries = report.get("benchmarks"), report.get("differences")
    if not is_count(benchmarks) or not isinstance(entries, list) or len(entries) > MAX_ROWS:
        raise InputError("Malformed allocation report.")
    rows = []
    for entry in entries:
        if (not isinstance(entry, dict)
                or set(entry) != {"status", "name", "committed", "measured"}):
            raise InputError("Malformed allocation report row.")
        status, name = entry["status"], entry["name"]
        old, new = entry["committed"], entry["measured"]
        if (status not in thresholds.STATUS_ORDER or not isinstance(name, str)
                or not NAME.fullmatch(name)):
            raise InputError("Malformed allocation report row.")
        consistent = {
            "missing": old is None and is_count(new),
            "orphaned": is_count(old) and new is None,
            "regression": is_count(old) and is_count(new) and new > old,
            "stale": is_count(old) and is_count(new) and new < old,
        }[status]
        if not consistent:
            raise InputError(f"Inconsistent allocation report row for {name}.")
        rows.append((status, name, old, new))
    return benchmarks, rows


def change_size(row):
    _, _, old, new = row
    if old is None or new is None:
        return -1.0
    if old == 0:
        return float("inf")
    return abs(new - old) / old


def summary_table(rows):
    lines = ["| Change | Benchmarks | Largest |", "|:-------|-----------:|:--------|"]
    for status in thresholds.STATUS_ORDER:
        group = [row for row in rows if row[0] == status]
        if not group:
            continue
        _, name, old, new = max(group, key=change_size)
        largest = (
            f"`{name}` {thresholds.format_delta(old, new)} ({thresholds.format_ratio(old, new)})"
            if old is not None and new is not None else "—"
        )
        lines.append(f"| {status} | {len(group)} | {largest} |")
    return lines


def difference_table(rows):
    lines = [
        "| Status | Benchmark | Committed | Measured | Δ | Ratio |",
        "|:-------|:----------|----------:|---------:|--:|------:|",
    ]
    for status, name, old, new in rows:
        lines.append(
            f"| {status} | `{name}` | {thresholds.format_count(old)} | "
            f"{thresholds.format_count(new)} | {thresholds.format_delta(old, new)} | "
            f"{thresholds.format_ratio(old, new)} |"
        )
    return lines


def differences_section(benchmarks, rows):
    total = benchmarks + sum(1 for row in rows if row[0] == "orphaned")
    return [
        *summary_table(rows),
        "",
        f"<details><summary>All {len(rows)} of {total} differences</summary>",
        "",
        *difference_table(rows),
        "",
        "</details>",
    ]


def render_comment(report, *, run_id, run_url, head_sha, same_repository):
    run = f"Run [{run_id}]({run_url}) for {head_sha[:7]}"
    if report is None:
        return "\n".join([
            MARKER,
            "### ⚠️ Benchmark allocations were not compared",
            "",
            f"{run} failed before it compared allocation counts. See the run's logs.",
        ]) + "\n"
    benchmarks, rows = report
    if not rows:
        return "\n".join([
            MARKER,
            "### ✅ Benchmark allocations match",
            "",
            f"{run} measured exactly the committed `{thresholds.METRIC}` p90 thresholds "
            f"for all {benchmarks} benchmarks.",
        ]) + "\n"
    accept = (
        f"add the `{LABEL}` label. A bot commits this run's counts to "
        "`Benchmarks/Baselines`, and the check runs again. Or adopt them locally:"
        if same_repository else
        "adopt them locally with the pull request's head commit checked out, then push:"
    )
    total = benchmarks + sum(1 for row in rows if row[0] == "orphaned")
    return "\n".join([
        MARKER,
        f"### ❌ Benchmark allocations: {len(rows)} of {total} differ",
        "",
        f"{run} measured exact `{thresholds.METRIC}` p90 counts that differ from "
        "`Benchmarks/Baselines`. Committed thresholds must equal the measurement in both "
        "directions.",
        "",
        *differences_section(benchmarks, rows),
        "",
        f"**If every change is intended**, {accept}",
        "",
        "```bash",
        f"{ADOPT} --run {run_id}",
        "```",
        "",
        "Explain any increase in the pull request description. Wall-clock and CPU tables "
        "are informational and are in the run's job summary.",
    ]) + "\n"


def find_pull_request(repo, workflow_run):
    """The open pull request whose head is the run's commit, or `None`."""
    head_sha = workflow_run.get("head_sha")
    branch = workflow_run.get("head_branch")
    owner = ((workflow_run.get("head_repository") or {}).get("owner") or {}).get("login")
    if (not isinstance(head_sha, str) or not SHA.fullmatch(head_sha)
            or not isinstance(branch, str) or not isinstance(owner, str)):
        raise InputError("The workflow_run event has no head commit, branch or owner.")
    head = urllib.parse.quote(f"{owner}:{branch}", safe=":")
    output = gh("api", f"repos/{repo}/pulls?state=open&per_page=100&head={head}",
                "--jq", PULL_JQ)
    for pull in json.loads(output or "[]"):
        if pull.get("head_sha") == head_sha:
            return pull
    return None


def post_comment(repo, number, body):
    gh("api", "-X", "POST", f"repos/{repo}/issues/{number}/comments", "--input", "-",
       payload={"body": body})


def remove_label(repo, number):
    gh("api", "-X", "DELETE", f"repos/{repo}/issues/{number}/labels/{LABEL}", check=False)


def upsert_comment(repo, number, body, *, create):
    selector = (
        f'.[] | select(.user.login == "{BOT_LOGIN}" and '
        f'(.body | startswith("{MARKER}"))) | .id'
    )
    ids = gh("api", "--paginate", f"repos/{repo}/issues/{number}/comments",
             "--jq", selector).split()
    if ids:
        gh("api", "-X", "PATCH", f"repos/{repo}/issues/comments/{ids[0]}", "--input", "-",
           payload={"body": body})
        print(f"Updated the allocation comment on #{number}.")
    elif create:
        post_comment(repo, number, body)
        print(f"Commented on #{number}.")
    else:
        print(f"No allocation differences to report on #{number}.")


def command_comment(arguments):
    event = read_event(arguments.event)
    workflow_run = event.get("workflow_run") or {}
    if workflow_run.get("event") != "pull_request" or workflow_run.get("conclusion") in (
            None, "cancelled", "skipped"):
        print("Not a finished pull request run; nothing to report.")
        return 0
    repo = repository()
    pull = find_pull_request(repo, workflow_run)
    if pull is None:
        print("The run's commit is no longer the head of an open pull request.")
        return 0
    report = load_report(arguments.capture)
    body = render_comment(
        report,
        run_id=workflow_run.get("id"),
        run_url=workflow_run.get("html_url"),
        head_sha=workflow_run["head_sha"],
        same_repository=pull.get("head_repository") == repo,
    )
    upsert_comment(repo, pull["number"], body, create=report is not None and bool(report[1]))
    return 0


def command_resolve(arguments):
    """Prints `key=value` step outputs; `checkout=true` when a capture should be accepted."""
    event = read_event(arguments.event)
    repo = repository()
    if "workflow_run" in event:
        workflow_run = event["workflow_run"]
        if workflow_run.get("event") != "pull_request" or workflow_run.get("conclusion") in (
                None, "cancelled", "skipped"):
            print("checkout=false")
            return 0
        pull = find_pull_request(repo, workflow_run)
        if pull is None or LABEL not in pull.get("labels", []):
            print("checkout=false")
            return 0
        run_id = str(workflow_run.get("id", ""))
    elif "pull_request" in event:
        if (event.get("label") or {}).get("name") != LABEL:
            print("checkout=false")
            return 0
        payload = event["pull_request"]
        head = payload.get("head") or {}
        pull = {
            "number": payload.get("number"),
            "head_sha": head.get("sha"),
            "head_ref": head.get("ref"),
            "head_repository": (head.get("repo") or {}).get("full_name"),
        }
        run_id = ""
    else:
        raise InputError("Expected a workflow_run or pull_request_target event.")
    number, head_sha, head_ref = pull.get("number"), pull.get("head_sha"), pull.get("head_ref")
    if (not is_count(number) or not isinstance(head_sha, str) or not SHA.fullmatch(head_sha)
            or not isinstance(head_ref, str) or not BRANCH.fullmatch(head_ref)
            or not re.fullmatch(r"[0-9]*", run_id)):
        raise InputError("The pull request has an unexpected number, head commit or branch.")
    if pull.get("head_repository") != repo:
        post_comment(repo, number, (
            f"The `{LABEL}` label can only commit to branches in {repo}. Check out this pull "
            f"request's head commit, run `{ADOPT}`, then commit and push the result."
        ))
        remove_label(repo, number)
        print("checkout=false")
        return 0
    print("checkout=true")
    print(f"number={number}")
    print(f"head_sha={head_sha}")
    print(f"head_ref={head_ref}")
    print(f"run_id={run_id}")
    return 0


def commit_message(title, description, footer):
    return f"{title}\n\n{description}\n\n{footer}\n"


def baseline_changes_only():
    status = git("status", "--porcelain", "--untracked-files=all")
    stray = [line for line in status.splitlines()
             if not line[3:].startswith("Benchmarks/Baselines/")]
    if stray:
        raise thresholds.AdoptionError(f"Adoption changed files outside Baselines: {stray}")
    return bool(status)


def commit(message):
    git("add", "-A", "Benchmarks/Baselines")
    git("-c", f"user.name={BOT_LOGIN}", "-c", f"user.email={BOT_EMAIL}",
        "commit", "-q", "-F", "-", stdin=message)


def command_accept(arguments):
    repo = repository()
    number = arguments.number
    head = git("rev-parse", "HEAD")
    if head != arguments.head_sha:
        write_summary(f"The branch moved to {head}. Its own run is accepted when it finishes.")
        return 0
    try:
        adoption = thresholds.adopt_run(arguments.run)
        changed = baseline_changes_only()
    except thresholds.RunPending as error:
        write_summary(f"{error} The label stays, and the capture is accepted when it finishes.")
        return 0
    except thresholds.AdoptionError as error:
        post_comment(repo, number, f"Couldn't accept the benchmark thresholds: {error}")
        remove_label(repo, number)
        raise
    description = thresholds.describe_adoption(*adoption)
    if not changed:
        remove_label(repo, number)
        write_summary(f"`Benchmarks/Baselines` already matches run {adoption[0]}.")
        return 0
    commit(commit_message(
        f"Adopt CI allocation thresholds from run {adoption[0]}",
        description,
        f"Accepted with the {LABEL} label.",
    ))
    try:
        git("push", "origin", f"HEAD:refs/heads/{arguments.head_ref}")
    except thresholds.AdoptionError as error:
        post_comment(repo, number, f"Couldn't push the accepted benchmark thresholds: {error}")
        remove_label(repo, number)
        raise
    remove_label(repo, number)
    write_summary(f"Pushed {git('rev-parse', 'HEAD')} to `{arguments.head_ref}`.\n\n"
                  f"```\n{description}\n```")
    return 0


def command_fix_main(arguments):
    event = read_event(arguments.event)
    workflow_run = event.get("workflow_run") or {}
    default_branch = (event.get("repository") or {}).get("default_branch")
    if (workflow_run.get("event") != "push" or not default_branch
            or workflow_run.get("head_branch") != default_branch
            or workflow_run.get("conclusion") != "failure"):
        print("Not a failed push to the default branch; nothing to fix.")
        return 0
    report = load_report(arguments.capture)
    if report is None or not report[1]:
        print("The run failed without allocation differences; nothing to adopt.")
        return 0
    repo = repository()
    head_sha, run_id, run_url = (
        workflow_run.get("head_sha"), str(workflow_run.get("id", "")), workflow_run.get("html_url")
    )
    if git("rev-parse", "HEAD") != head_sha:
        raise InputError(f"Check out {head_sha} before proposing its thresholds.")
    git("checkout", "-q", "-B", FIX_BRANCH)
    adoption = thresholds.adopt_run(run_id)
    if not baseline_changes_only():
        print(f"`Benchmarks/Baselines` already matches run {run_id}.")
        return 0
    description = thresholds.describe_adoption(*adoption)
    commit(commit_message(
        f"Adopt {default_branch}'s allocation thresholds from run {run_id}",
        description,
        f"Proposed automatically after the gate failed on {default_branch}.",
    ))
    tip = git("ls-remote", "origin", f"refs/heads/{default_branch}").split("\t", 1)[0]
    if tip != head_sha:
        # A newer push has its own run, which decides whether a fix is still needed.
        write_summary(f"`{default_branch}` moved from {head_sha} to {tip or 'nothing'}; "
                      f"run {run_id} is superseded.")
        return 0
    git("push", "--force", "origin", f"HEAD:refs/heads/{FIX_BRANCH}")
    benchmarks, rows = report
    title = f"Adopt {default_branch}'s allocation thresholds from run {run_id}"
    body = "\n".join([
        f"The **Package benchmarks** gate failed on `{default_branch}` at {head_sha[:7]} in "
        f"run [{run_id}]({run_url}). This usually means pull requests that changed allocations "
        "merged one after another, each measured without the other.",
        "",
        "This pull request adopts that run's capture unmodified. Review the changes, explain "
        f"or fix any increases, and merge it to make `{default_branch}` pass again. If its own "
        f"run fails because `{default_branch}` moved on, add the `{LABEL}` label.",
        "",
        *differences_section(benchmarks, rows),
    ]) + "\n"
    owner = repo.split("/")[0]
    existing = gh("api", f"repos/{repo}/pulls?state=open&head={owner}:{FIX_BRANCH}",
                  "--jq", ".[].number").split()
    if existing:
        gh("api", "-X", "PATCH", f"repos/{repo}/pulls/{existing[0]}", "--input", "-",
           payload={"title": title, "body": body})
        write_summary(f"Updated #{existing[0]} with run {run_id}.")
    else:
        gh("api", "-X", "POST", f"repos/{repo}/pulls", "--input", "-", payload={
            "title": title, "head": FIX_BRANCH, "base": default_branch, "body": body,
        })
        write_summary(f"Opened a pull request from `{FIX_BRANCH}` for run {run_id}.")
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    comment = commands.add_parser("comment", help="sync the pull request comment")
    comment.add_argument("--event", required=True)
    comment.add_argument("--capture", required=True)
    resolve = commands.add_parser("resolve", help="decide whether to accept a capture")
    resolve.add_argument("--event", required=True)
    accept = commands.add_parser("accept", help="commit a capture to the pull request")
    accept.add_argument("--number", required=True, type=int)
    accept.add_argument("--head-sha", required=True)
    accept.add_argument("--head-ref", required=True)
    accept.add_argument("--run", help="Benchmarks run id (default: latest run for HEAD)")
    fix_main = commands.add_parser("fix-main", help="propose the default branch's capture")
    fix_main.add_argument("--event", required=True)
    fix_main.add_argument("--capture", required=True)
    arguments = parser.parse_args(argv)
    handler = {
        "comment": command_comment,
        "resolve": command_resolve,
        "accept": command_accept,
        "fix-main": command_fix_main,
    }[arguments.command]
    try:
        return handler(arguments)
    except (InputError, thresholds.InputError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    except thresholds.AdoptionError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
