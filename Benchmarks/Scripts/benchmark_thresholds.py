#!/usr/bin/env python3
"""Discover, compare and adopt the CI-measured allocation thresholds.

CI captures exact malloc-only p90 counts for every benchmark and requires them
to equal the committed files in `Benchmarks/Baselines`. Any difference fails:
regressions, improvements that would leave a stale ceiling, missing files for
new benchmarks and orphaned files for removed ones. The run uploads its complete
capture with a provenance manifest, and `adopt` copies that artifact into
`Baselines` for the commit it measured.

Exit codes: 0 for success, 1 for threshold differences or a rejected adoption,
2 for discovery, capture or input errors.
"""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import check_schema_inventory

SCRIPT_DIR = Path(__file__).resolve().parent
BENCHMARK_DIR = SCRIPT_DIR.parent
METRIC = "mallocCountTotal"
SUFFIX = ".p90.json"
MANIFEST = "manifest.json"
ARTIFACT = "benchmark-thresholds"
WORKFLOW_FILE = "benchmarks.yml"
WORKFLOW_PATH = f".github/workflows/{WORKFLOW_FILE}"
BENCHMARK_PREFIXES = ("parse", "serialize", "roundtrip", "construct", "validate", "output")
STATUS_ORDER = ("regression", "missing", "orphaned", "stale")
STATUS_HELP = {
    "regression": "measured more allocations than the committed threshold",
    "missing": "no committed threshold for a discovered benchmark",
    "orphaned": "committed threshold for a benchmark that no longer exists",
    "stale": "measured fewer allocations; commit the lower count to tighten the gate",
}


class InputError(Exception):
    """Invalid discovery, capture or threshold input (exit 2)."""


class AdoptionError(Exception):
    """An artifact that must not be adopted (exit 1)."""


class RunPending(AdoptionError):
    """The Benchmarks run for the commit has not finished yet."""


def parse_listing(text):
    identifiers = []
    target = None
    for line in text.splitlines():
        match = re.fullmatch(r"Target '([^']+)' available benchmarks:", line)
        if match:
            target = match.group(1)
        elif target and line.startswith(tuple(f"{prefix}." for prefix in BENCHMARK_PREFIXES)):
            identifiers.append(f"{target}.{line}")
    if not identifiers:
        raise InputError("No benchmarks found in benchmark list output.")
    if len(identifiers) != len(set(identifiers)):
        raise InputError("Benchmark list output contains duplicate benchmarks.")
    return sorted(identifiers)


def read_discovered(path):
    try:
        identifiers = [line for line in Path(path).read_text().splitlines() if line]
    except OSError as error:
        raise InputError(f"Cannot read discovered benchmarks: {error}") from error
    if not identifiers:
        raise InputError("The discovered benchmark list is empty.")
    if len(identifiers) != len(set(identifiers)):
        raise InputError("The discovered benchmark list contains duplicates.")
    return set(identifiers)


def read_threshold(path):
    try:
        value = json.loads(path.read_bytes())
    except (OSError, ValueError) as error:
        raise InputError(f"Cannot read threshold {path}: {error}") from error
    if not isinstance(value, dict) or set(value) != {METRIC}:
        raise InputError(f"Threshold {path} must contain only {METRIC!r}.")
    count = value[METRIC]
    if isinstance(count, bool) or not isinstance(count, int) or count < 0:
        raise InputError(f"Threshold {path} must hold a non-negative integer count.")
    return count


def read_thresholds(directory):
    directory = Path(directory)
    if not directory.is_dir():
        raise InputError(f"Threshold directory {directory} does not exist.")
    return {
        path.name[: -len(SUFFIX)]: read_threshold(path)
        for path in sorted(directory.glob(f"*{SUFFIX}"))
    }


def differences(committed, measured):
    rows = []
    for name in sorted(set(committed) | set(measured)):
        old, new = committed.get(name), measured.get(name)
        if old is None:
            status = "missing"
        elif new is None:
            status = "orphaned"
        elif new > old:
            status = "regression"
        elif new < old:
            status = "stale"
        else:
            continue
        rows.append((status, name, old, new))
    return sorted(rows, key=lambda row: (STATUS_ORDER.index(row[0]), row[1]))


def format_count(value):
    return "—" if value is None else str(value)


def format_delta(old, new):
    if old is None or new is None:
        return "—"
    return f"{new - old:+d}"


def format_ratio(old, new):
    if old is None or new is None or old == 0:
        return "—"
    return f"{new / old:.3f}×"


def adopt_command():
    run_id = os.environ.get("GITHUB_RUN_ID")
    command = "python3 Benchmarks/Scripts/benchmark_thresholds.py adopt"
    return f"{command} --run {run_id}" if run_id else command


def render_report(committed, measured, rows):
    lines = ["## Allocation thresholds", ""]
    if not rows:
        lines.append(
            f"All {len(measured)} benchmarks match their committed "
            f"`{METRIC}` p90 thresholds exactly."
        )
        return "\n".join(lines) + "\n"
    counts = {status: sum(1 for row in rows if row[0] == status) for status in STATUS_ORDER}
    lines.append(
        f"{len(rows)} of {len(set(committed) | set(measured))} thresholds differ from "
        f"this run's exact `{METRIC}` p90 counts. Thresholds must equal the CI "
        "measurement in both directions."
    )
    lines.append("")
    for status in STATUS_ORDER:
        if counts[status]:
            lines.append(f"- **{status}** ({counts[status]}): {STATUS_HELP[status]}")
    lines += [
        "",
        "If every change is intended, adopt this run's capture from the measured "
        "commit, commit the result, and explain regressions in the pull request:",
        "",
        "```bash",
        adopt_command(),
        "```",
        "",
        "| Status | Benchmark | Committed | Measured | Δ | Ratio |",
        "|:-------|:----------|----------:|---------:|--:|------:|",
    ]
    for status, name, old, new in rows:
        lines.append(
            f"| {status} | `{name}` | {format_count(old)} | {format_count(new)} | "
            f"{format_delta(old, new)} | {format_ratio(old, new)} |"
        )
    return "\n".join(lines) + "\n"


def command_discover(arguments):
    try:
        listing = subprocess.run(
            ["swift", "package", "--disable-automatic-resolution", "benchmark", "list",
             "--no-progress"],
            cwd=BENCHMARK_DIR, check=True, capture_output=True, text=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError) as error:
        output = getattr(error, "stderr", "") or ""
        raise InputError(f"Failed to list benchmark targets.\n{output}".rstrip()) from error
    if os.environ.get("JSONSCHEMA_BENCHMARK_CORPUS", "optional") == "required":
        sizes = os.environ.get("JSONSCHEMA_BENCHMARK_SIZES", "pr")
        if sizes not in ("pr", "extended"):
            raise InputError(f"Unsupported JSONSCHEMA_BENCHMARK_SIZES value {sizes!r}.")
        try:
            count = check_schema_inventory.check(listing, extended=sizes == "extended")
        except ValueError as error:
            raise InputError(
                f"Failed to discover the required JSONSchema corpus: {error}"
            ) from error
        print(f"Verified complete JSONSchema inventory: {count} cases")
    identifiers = parse_listing(listing)
    Path(arguments.output).write_text("\n".join(identifiers) + "\n")
    print(f"Discovered {len(identifiers)} benchmarks.")
    return 0


def command_compare(arguments):
    discovered = read_discovered(arguments.discovered)
    measured = read_thresholds(arguments.measured)
    if set(measured) != discovered:
        raise InputError(
            "The capture does not match discovery: "
            f"not captured={sorted(discovered - set(measured))}, "
            f"not discovered={sorted(set(measured) - discovered)}"
        )
    committed = read_thresholds(arguments.committed)
    rows = differences(committed, measured)
    if arguments.report:
        Path(arguments.report).write_text(json.dumps({
            "schema": 1,
            "metric": METRIC,
            "benchmarks": len(measured),
            "differences": [
                {"status": status, "name": name, "committed": old, "measured": new}
                for status, name, old, new in rows
            ],
        }, indent=2) + "\n")
    report = render_report(committed, measured, rows)
    print(report, end="")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a") as file:
            file.write(report + "\n")
    return 1 if rows else 0


def event_payload():
    path = os.environ.get("GITHUB_EVENT_PATH")
    if not path:
        return {}
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError) as error:
        raise InputError(f"Cannot read the workflow event payload: {error}") from error


def package_benchmark_version():
    resolved = json.loads((BENCHMARK_DIR / "Package.resolved").read_text())
    for pin in resolved.get("pins", []):
        if pin.get("identity") == "package-benchmark":
            return pin.get("state", {}).get("version")
    return None


def swift_version():
    try:
        output = subprocess.run(
            ["swift", "--version"], check=True, capture_output=True, text=True,
        )
    except (OSError, subprocess.CalledProcessError) as error:
        raise InputError("Failed to read the Swift version.") from error
    lines = (output.stdout + output.stderr).strip().splitlines()
    if not lines:
        raise InputError("`swift --version` printed nothing.")
    return lines[0]


def command_manifest(arguments):
    discovered = read_discovered(arguments.discovered)
    measured = read_thresholds(arguments.measured)
    event_name = os.environ.get("GITHUB_EVENT_NAME", "")
    tested_sha = os.environ.get("GITHUB_SHA", "")
    pull_request = event_payload().get("pull_request") or {}
    manifest = {
        "schema": 1,
        "metric": METRIC,
        "statistic": "p90",
        "repository": os.environ.get("GITHUB_REPOSITORY", ""),
        "workflow_ref": os.environ.get("GITHUB_WORKFLOW_REF", ""),
        "run_id": os.environ.get("GITHUB_RUN_ID", ""),
        "run_attempt": os.environ.get("GITHUB_RUN_ATTEMPT", ""),
        "event_name": event_name,
        "ref": os.environ.get("GITHUB_REF", ""),
        "head_sha": (pull_request.get("head") or {}).get("sha") or tested_sha,
        "tested_sha": tested_sha,
        "base_sha": (pull_request.get("base") or {}).get("sha"),
        "runner_os": os.environ.get("RUNNER_OS", ""),
        "runner_arch": os.environ.get("RUNNER_ARCH", ""),
        "swift_version": swift_version(),
        "package_benchmark": package_benchmark_version(),
        "deterministic_hashing": os.environ.get("SWIFT_DETERMINISTIC_HASHING", ""),
        "corpus": os.environ.get("JSONSCHEMA_BENCHMARK_CORPUS", ""),
        "sizes": os.environ.get("JSONSCHEMA_BENCHMARK_SIZES", ""),
        "complete": set(measured) == discovered,
        "discovered": sorted(discovered),
    }
    path = Path(arguments.measured) / MANIFEST
    path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    print(f"Wrote {path} for {manifest['head_sha'] or 'an unknown commit'}.")
    return 0


def run(command, cwd=None):
    try:
        return subprocess.run(
            command, cwd=cwd, check=True, capture_output=True, text=True,
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError) as error:
        output = (getattr(error, "stderr", "") or "").strip()
        raise AdoptionError(f"`{' '.join(command)}` failed. {output}".strip()) from error


def pinned_swift_version(root):
    match = re.search(r"Swift version ([0-9][0-9.]*)", (root / WORKFLOW_PATH).read_text())
    if not match:
        raise AdoptionError(f"Cannot find the pinned Swift version in {WORKFLOW_PATH}.")
    return match.group(1)


def select_run(root, head):
    runs = json.loads(run(
        ["gh", "run", "list", "--workflow", WORKFLOW_FILE, "--commit", head, "--limit", "20",
         "--json", "databaseId,status,headSha,createdAt"],
        cwd=root,
    ))
    runs = [entry for entry in runs if entry.get("headSha") == head]
    if not runs:
        # GitHub can take a moment to list the run for a commit that was just pushed.
        raise RunPending(
            f"No {WORKFLOW_FILE} run found for HEAD {head} yet. Push the commit and wait for "
            "its Benchmarks run, or pass --run."
        )
    latest = max(runs, key=lambda entry: entry.get("createdAt", ""))
    if latest.get("status") != "completed":
        raise RunPending(
            f"Benchmarks run {latest['databaseId']} for HEAD {head} has not completed yet."
        )
    return str(latest["databaseId"])


def verify_manifest(manifest, *, repository, head, run_id, swift):
    expected = {
        "schema": 1,
        "metric": METRIC,
        "statistic": "p90",
        "repository": repository,
        "head_sha": head,
        "run_id": run_id,
        "deterministic_hashing": "1",
        "corpus": "required",
        "sizes": "pr",
        "complete": True,
    }
    for key, value in expected.items():
        if manifest.get(key) != value:
            raise AdoptionError(
                f"Manifest {key} is {manifest.get(key)!r}; expected {value!r}."
            )
    if not str(manifest.get("workflow_ref", "")).startswith(
            f"{repository}/{WORKFLOW_PATH}@"):
        raise AdoptionError(
            f"Manifest workflow_ref {manifest.get('workflow_ref')!r} is not {WORKFLOW_PATH}."
        )
    if f"Swift version {swift}" not in str(manifest.get("swift_version", "")):
        raise AdoptionError(
            f"Manifest swift_version {manifest.get('swift_version')!r} is not the pinned "
            f"Swift {swift}."
        )


def sync(source, baselines, measured):
    committed = read_thresholds(baselines)
    changes = {"updated": [], "added": [], "removed": []}
    for name in sorted(measured):
        target = baselines / f"{name}{SUFFIX}"
        data = (source / f"{name}{SUFFIX}").read_bytes()
        if name not in committed:
            changes["added"].append((name, None, measured[name]))
        elif target.read_bytes() != data:
            changes["updated"].append((name, committed[name], measured[name]))
        else:
            continue
        target.write_bytes(data)
    for name in sorted(set(committed) - set(measured)):
        (baselines / f"{name}{SUFFIX}").unlink()
        changes["removed"].append((name, committed[name], None))
    return changes


def adopt_run(run_id=None):
    """Makes the checkout's `Baselines` equal to a verified CI capture of its `HEAD`.

    Returns the run id, the head commit, the changes and the adopted counts.
    """
    root = Path(run(["git", "rev-parse", "--show-toplevel"])).resolve()
    head = run(["git", "rev-parse", "HEAD"], cwd=root)
    baselines = root / "Benchmarks/Baselines"
    repository = run(
        ["gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner"], cwd=root,
    )
    run_id = run_id or select_run(root, head)
    swift = pinned_swift_version(root)
    with tempfile.TemporaryDirectory() as temporary:
        run(["gh", "run", "download", run_id, "--name", ARTIFACT, "--dir", temporary],
            cwd=root)
        source = Path(temporary)
        try:
            manifest = json.loads((source / MANIFEST).read_text())
        except (OSError, ValueError) as error:
            raise AdoptionError(f"Run {run_id} has no readable {MANIFEST}.") from error
        verify_manifest(manifest, repository=repository, head=head, run_id=run_id, swift=swift)
        try:
            measured = read_thresholds(source)
        except InputError as error:
            raise AdoptionError(str(error)) from error
        if sorted(measured) != manifest.get("discovered"):
            raise AdoptionError(f"Run {run_id}'s files do not match its discovered benchmarks.")
        try:
            changes = sync(source, baselines, measured)
        except InputError as error:
            raise AdoptionError(str(error)) from error
    return run_id, head, changes, measured


def describe_adoption(run_id, head, changes, measured):
    unchanged = len(measured) - len(changes["updated"]) - len(changes["added"])
    lines = [
        f"Adopted run {run_id} ({head}): {len(changes['updated'])} updated, "
        f"{len(changes['added'])} added, {len(changes['removed'])} removed, "
        f"{unchanged} unchanged."
    ]
    for kind in ("updated", "added", "removed"):
        for name, old, new in changes[kind]:
            lines.append(f"  {kind:7} {name}: {format_count(old)} -> {format_count(new)}")
    return "\n".join(lines)


def command_adopt(arguments):
    print(describe_adoption(*adopt_run(arguments.run)))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    discover = commands.add_parser("discover", help="list benchmarks and verify the corpus")
    discover.add_argument("--output", required=True)
    compare = commands.add_parser("compare", help="require committed == measured")
    compare.add_argument("--committed", required=True)
    compare.add_argument("--measured", required=True)
    compare.add_argument("--discovered", required=True)
    compare.add_argument("--report", help="also write the differences as JSON")
    manifest = commands.add_parser("manifest", help="record capture provenance")
    manifest.add_argument("--measured", required=True)
    manifest.add_argument("--discovered", required=True)
    adopt = commands.add_parser("adopt", help="copy a CI capture into Baselines")
    adopt.add_argument("--run", help="Benchmarks run id (default: latest run for HEAD)")
    arguments = parser.parse_args(argv)
    handler = {
        "discover": command_discover,
        "compare": command_compare,
        "manifest": command_manifest,
        "adopt": command_adopt,
    }[arguments.command]
    try:
        return handler(arguments)
    except InputError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    except AdoptionError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
