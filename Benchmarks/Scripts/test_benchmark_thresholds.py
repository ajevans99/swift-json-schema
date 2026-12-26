"""Offline regression cases for the exact, two-sided allocation threshold gate."""

import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[1]
REPOSITORY_ROOT = ROOT.parent
WORKFLOW = REPOSITORY_ROOT / ".github/workflows/benchmarks.yml"
TOOL = ROOT / "Scripts/benchmark_thresholds.py"
REPORT = ROOT / "Scripts/report-benchmarks.sh"
REPOSITORY = "example/swift-json-schema"
LISTING = """Building for production...
Target 'OrderedJSONBenchmarks' available benchmarks:
parse.small.OrderedJSON
serialize.small.OrderedJSON

Target 'JSONSchemaBenchmarks' available benchmarks:
validate.poll.Schema.validate
"""
IDENTIFIERS = [
    "JSONSchemaBenchmarks.validate.poll.Schema.validate",
    "OrderedJSONBenchmarks.parse.small.OrderedJSON",
    "OrderedJSONBenchmarks.serialize.small.OrderedJSON",
]
FAKE_SWIFT = """#!/usr/bin/env bash
printf "%s\\n" "$*" >> "$FAKE_CALLS"
if [[ "$1" == "--version" ]]; then
  echo "Swift version 6.3.3 (swift-6.3.3-RELEASE)"
  echo "Target: x86_64-unknown-linux-gnu"
  exit 0
fi
if [[ -n "${FAKE_LISTING:-}" ]]; then cat "$FAKE_LISTING"; fi
exit "${FAKE_STATUS:-0}"
"""
FAKE_GH = """#!/usr/bin/env python3
import json, os, shutil, sys
arguments = sys.argv[1:]
with open(os.environ["FAKE_CALLS"], "a") as calls:
    calls.write(" ".join(arguments) + "\\n")
if arguments[:2] == ["repo", "view"]:
    print(os.environ["FAKE_REPOSITORY"])
elif arguments[:2] == ["run", "list"]:
    print(os.environ.get("FAKE_RUNS", "[]"))
elif arguments[:2] == ["run", "download"]:
    if arguments[2] != os.environ["FAKE_RUN_ID"]:
        sys.exit("unknown run")
    destination = arguments[arguments.index("--dir") + 1]
    shutil.copytree(os.environ["FAKE_ARTIFACT"], destination, dirs_exist_ok=True)
else:
    sys.exit(f"unexpected gh call: {arguments}")
"""


def threshold(count):
    return f'{{\n  "mallocCountTotal" : {count}\n}}'.encode()


def write_thresholds(directory, counts):
    directory.mkdir(parents=True, exist_ok=True)
    for name, count in counts.items():
        (directory / f"{name}.p90.json").write_bytes(threshold(count))


def workflow_step(name):
    step = WORKFLOW.read_text().split(f"    - name: {name}\n", 1)[1]
    return step.split("\n    - ", 1)[0]


def workflow_command(name):
    return textwrap.dedent(workflow_step(name).split("      run: |\n", 1)[1])


class ToolTestCase(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name, body in (("swift", FAKE_SWIFT), ("gh", FAKE_GH)):
            path = self.bin / name
            path.write_text(body)
            path.chmod(0o755)
        self.calls = self.root / "calls"
        self.listing = self.root / "listing"
        self.listing.write_text(LISTING)
        self.summary = self.root / "summary.md"
        self.env = {
            key: value for key, value in os.environ.items() if not key.startswith("GITHUB_")
        }
        self.env.update({
            "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            "FAKE_CALLS": str(self.calls),
            "FAKE_LISTING": str(self.listing),
            "FAKE_REPOSITORY": REPOSITORY,
            "JSONSCHEMA_BENCHMARK_CORPUS": "optional",
            "GITHUB_STEP_SUMMARY": str(self.summary),
        })

    def tool(self, *arguments, cwd=REPOSITORY_ROOT):
        return subprocess.run(
            ["python3", str(TOOL), *arguments], cwd=cwd, env=self.env,
            capture_output=True, text=True,
        )

    def swift_calls(self):
        return [shlex.split(line) for line in self.calls.read_text().splitlines()]


class DiscoverTests(ToolTestCase):
    def test_writes_sorted_identifiers_without_resolution(self):
        output = self.root / "discovered.txt"
        result = self.tool("discover", "--output", str(output))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(output.read_text().splitlines(), IDENTIFIERS)
        self.assertEqual(
            self.swift_calls(),
            [["package", "--disable-automatic-resolution", "benchmark", "list",
              "--no-progress"]],
        )

    def test_listing_failures_stop_without_output(self):
        output = self.root / "discovered.txt"
        for status in ("1", "2", "17", "127", "137"):
            with self.subTest(status=status):
                self.env["FAKE_STATUS"] = status
                result = self.tool("discover", "--output", str(output))
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("Failed to list benchmark targets.", result.stderr)
                self.assertFalse(output.exists())

    def test_empty_or_unrecognized_listing_stops(self):
        output = self.root / "discovered.txt"
        for listing in ("", "Unexpected output\n", "Target 'Empty' available benchmarks:\n"):
            with self.subTest(listing=listing):
                self.listing.write_text(listing)
                result = self.tool("discover", "--output", str(output))
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("No benchmarks found", result.stderr)
                self.assertFalse(output.exists())

    def test_required_corpus_rejects_partial_listing(self):
        self.env["JSONSCHEMA_BENCHMARK_CORPUS"] = "required"
        output = self.root / "discovered.txt"
        result = self.tool("discover", "--output", str(output))
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("Failed to discover the required JSONSchema corpus", result.stderr)
        self.assertFalse(output.exists())


class CompareTests(ToolTestCase):
    def setUp(self):
        super().setUp()
        self.committed = self.root / "committed"
        self.measured = self.root / "measured"
        self.discovered = self.root / "discovered.txt"
        self.discovered.write_text("\n".join(IDENTIFIERS) + "\n")
        self.counts = dict(zip(IDENTIFIERS, (3782, 5, 0)))
        write_thresholds(self.committed, self.counts)
        write_thresholds(self.measured, self.counts)

    def compare(self):
        return self.tool(
            "compare", "--committed", str(self.committed), "--measured", str(self.measured),
            "--discovered", str(self.discovered),
        )

    def test_exact_match_passes_and_writes_summary(self):
        result = self.compare()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("All 3 benchmarks match", result.stdout)
        self.assertIn("All 3 benchmarks match", self.summary.read_text())

    def test_any_regression_fails_with_exact_counts(self):
        write_thresholds(self.measured, {IDENTIFIERS[0]: 3783})
        result = self.compare()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(
            f"| regression | `{IDENTIFIERS[0]}` | 3782 | 3783 | +1 | 1.000× |", result.stdout,
        )

    def test_any_improvement_fails_as_stale(self):
        write_thresholds(self.measured, {IDENTIFIERS[1]: 4})
        result = self.compare()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f"| stale | `{IDENTIFIERS[1]}` | 5 | 4 | -1 | 0.800× |", result.stdout)

    def test_missing_threshold_still_checks_the_rest(self):
        (self.committed / f"{IDENTIFIERS[2]}.p90.json").unlink()
        write_thresholds(self.measured, {IDENTIFIERS[0]: 4000})
        result = self.compare()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f"| missing | `{IDENTIFIERS[2]}` | — | 0 | — | — |", result.stdout)
        self.assertIn(f"| regression | `{IDENTIFIERS[0]}` | 3782 | 4000 |", result.stdout)
        self.assertLess(result.stdout.index("| regression |"), result.stdout.index("| missing |"))

    def test_orphaned_threshold_fails(self):
        write_thresholds(self.committed, {"OrderedJSONBenchmarks.parse.removed.OrderedJSON": 9})
        result = self.compare()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("| orphaned | `OrderedJSONBenchmarks.parse.removed.OrderedJSON` | 9 | — |",
                      result.stdout)

    def test_adopt_command_names_the_run(self):
        self.env["GITHUB_RUN_ID"] = "4242"
        write_thresholds(self.measured, {IDENTIFIERS[1]: 6})
        result = self.compare()
        self.assertEqual(result.returncode, 1, result.stderr)
        command = "python3 Benchmarks/Scripts/benchmark_thresholds.py adopt --run 4242"
        self.assertIn(command, result.stdout)
        self.assertIn(command, self.summary.read_text())

    def test_report_records_every_difference_for_the_pr_tools(self):
        report = self.root / "report.json"
        (self.committed / f"{IDENTIFIERS[2]}.p90.json").unlink()
        write_thresholds(self.measured, {IDENTIFIERS[0]: 3783})
        result = self.tool(
            "compare", "--committed", str(self.committed), "--measured", str(self.measured),
            "--discovered", str(self.discovered), "--report", str(report),
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(json.loads(report.read_text()), {
            "schema": 1, "metric": "mallocCountTotal", "benchmarks": 3,
            "differences": [
                {"status": "regression", "name": IDENTIFIERS[0], "committed": 3782,
                 "measured": 3783},
                {"status": "missing", "name": IDENTIFIERS[2], "committed": None, "measured": 0},
            ],
        })

    def test_capture_must_match_discovery(self):
        (self.measured / f"{IDENTIFIERS[1]}.p90.json").unlink()
        result = self.compare()
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("not captured=['OrderedJSONBenchmarks.parse.small.OrderedJSON']",
                      result.stderr)
        write_thresholds(self.measured, {IDENTIFIERS[1]: 5, "Extra.parse.x": 1})
        result = self.compare()
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("not discovered=['Extra.parse.x']", result.stderr)

    def test_invalid_thresholds_are_input_errors(self):
        for body in (b"{", b'{"mallocCountTotal": 1, "wallClock": 2}', b'{"wallClock": 2}',
                     b'{"mallocCountTotal": true}', b'{"mallocCountTotal": -1}',
                     b'{"mallocCountTotal": 1.5}', b"[]"):
            for directory in (self.committed, self.measured):
                with self.subTest(body=body, directory=directory.name):
                    path = directory / f"{IDENTIFIERS[0]}.p90.json"
                    path.write_bytes(body)
                    result = self.compare()
                    self.assertEqual(result.returncode, 2, result.stderr)
                    path.write_bytes(threshold(3782))

    def test_empty_discovery_is_an_input_error(self):
        self.discovered.write_text("")
        result = self.compare()
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("discovered benchmark list is empty", result.stderr)


class ManifestTests(ToolTestCase):
    def setUp(self):
        super().setUp()
        self.measured = self.root / "measured"
        write_thresholds(self.measured, dict.fromkeys(IDENTIFIERS, 1))
        self.discovered = self.root / "discovered.txt"
        self.discovered.write_text("\n".join(IDENTIFIERS) + "\n")
        self.event = self.root / "event.json"
        self.env.update({
            "GITHUB_REPOSITORY": REPOSITORY,
            "GITHUB_WORKFLOW_REF": f"{REPOSITORY}/.github/workflows/benchmarks.yml@refs/pull/7/merge",
            "GITHUB_RUN_ID": "99",
            "GITHUB_RUN_ATTEMPT": "2",
            "GITHUB_SHA": "f" * 40,
            "GITHUB_REF": "refs/pull/7/merge",
            "GITHUB_EVENT_PATH": str(self.event),
            "RUNNER_OS": "Linux",
            "RUNNER_ARCH": "X64",
            "SWIFT_DETERMINISTIC_HASHING": "1",
            "JSONSCHEMA_BENCHMARK_CORPUS": "required",
            "JSONSCHEMA_BENCHMARK_SIZES": "pr",
        })

    def manifest(self):
        result = self.tool("manifest", "--measured", str(self.measured),
                           "--discovered", str(self.discovered))
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads((self.measured / "manifest.json").read_text())

    def test_pull_request_records_head_and_tested_commits(self):
        self.env["GITHUB_EVENT_NAME"] = "pull_request"
        self.event.write_text(json.dumps({"pull_request": {
            "head": {"sha": "a" * 40}, "base": {"sha": "b" * 40}}}))
        manifest = self.manifest()
        self.assertEqual(manifest["head_sha"], "a" * 40)
        self.assertEqual(manifest["tested_sha"], "f" * 40)
        self.assertEqual(manifest["base_sha"], "b" * 40)
        self.assertEqual(manifest["run_id"], "99")
        self.assertEqual(manifest["run_attempt"], "2")
        self.assertEqual(manifest["swift_version"], "Swift version 6.3.3 (swift-6.3.3-RELEASE)")
        [pin] = [pin for pin in json.loads((ROOT / "Package.resolved").read_text())["pins"]
                 if pin["identity"] == "package-benchmark"]
        self.assertEqual(manifest["package_benchmark"], pin["state"]["version"])
        self.assertIs(manifest["complete"], True)
        self.assertEqual(manifest["discovered"], IDENTIFIERS)

    def test_push_uses_the_pushed_commit(self):
        self.env["GITHUB_EVENT_NAME"] = "push"
        self.event.write_text(json.dumps({"before": "c" * 40}))
        manifest = self.manifest()
        self.assertEqual(manifest["head_sha"], "f" * 40)
        self.assertIsNone(manifest["base_sha"])

    def test_incomplete_capture_is_recorded_not_hidden(self):
        self.event.write_text("{}")
        (self.measured / f"{IDENTIFIERS[0]}.p90.json").unlink()
        self.assertIs(self.manifest()["complete"], False)


class AdoptTests(ToolTestCase):
    def setUp(self):
        super().setUp()
        self.repo = self.root / "repo"
        (self.repo / ".github/workflows").mkdir(parents=True)
        shutil.copy(WORKFLOW, self.repo / ".github/workflows/benchmarks.yml")
        self.baselines = self.repo / "Benchmarks/Baselines"
        write_thresholds(self.baselines, {
            IDENTIFIERS[0]: 3782, IDENTIFIERS[1]: 5,
            "OrderedJSONBenchmarks.parse.removed.OrderedJSON": 9,
        })
        git_env = {**self.env, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
                   "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}
        for command in (["init", "-q"], ["add", "."], ["commit", "-q", "-m", "init"]):
            subprocess.run(["git", *command], cwd=self.repo, env=git_env, check=True)
        self.head = subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=self.repo, check=True,
            capture_output=True, text=True,
        ).stdout.strip()
        self.artifact = self.root / "artifact"
        self.measured = {IDENTIFIERS[0]: 1000, IDENTIFIERS[1]: 5, IDENTIFIERS[2]: 0}
        write_thresholds(self.artifact, self.measured)
        self.manifest = {
            "schema": 1, "metric": "mallocCountTotal", "statistic": "p90",
            "repository": REPOSITORY,
            "workflow_ref": f"{REPOSITORY}/.github/workflows/benchmarks.yml@refs/pull/7/merge",
            "run_id": "77", "run_attempt": "1", "event_name": "pull_request",
            "head_sha": self.head, "tested_sha": "f" * 40,
            "swift_version": "Swift version 6.3.3 (swift-6.3.3-RELEASE)",
            "deterministic_hashing": "1", "corpus": "required", "sizes": "pr",
            "complete": True, "discovered": IDENTIFIERS,
        }
        self.write_manifest()
        self.env.update({
            "FAKE_RUN_ID": "77",
            "FAKE_ARTIFACT": str(self.artifact),
            "FAKE_RUNS": json.dumps([
                {"databaseId": 70, "status": "completed", "headSha": self.head,
                 "createdAt": "2026-01-01T00:00:00Z"},
                {"databaseId": 77, "status": "completed", "headSha": self.head,
                 "createdAt": "2026-01-02T00:00:00Z"},
            ]),
        })

    def write_manifest(self, **changes):
        (self.artifact / "manifest.json").write_text(json.dumps({**self.manifest, **changes}))

    def adopt(self, *arguments):
        return self.tool("adopt", *arguments, cwd=self.repo)

    def baseline_bytes(self):
        return {path.name: path.read_bytes() for path in sorted(self.baselines.iterdir())}

    def test_adopts_latest_run_for_head_exactly(self):
        result = self.adopt()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.baseline_bytes(),
            {f"{name}.p90.json": (self.artifact / f"{name}.p90.json").read_bytes()
             for name in IDENTIFIERS},
        )
        self.assertIn(f"Adopted run 77 ({self.head}): 1 updated, 1 added, 1 removed, "
                      "1 unchanged.", result.stdout)
        self.assertIn(f"updated {IDENTIFIERS[0]}: 3782 -> 1000", result.stdout)
        self.assertIn("removed OrderedJSONBenchmarks.parse.removed.OrderedJSON: 9 -> —",
                      result.stdout)
        self.assertIn(f"run list --workflow benchmarks.yml --commit {self.head}",
                      self.calls.read_text())

    def test_explicit_run_must_match_the_manifest(self):
        self.env["FAKE_RUN_ID"] = "88"
        before = self.baseline_bytes()
        result = self.adopt("--run", "88")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Manifest run_id is '77'; expected '88'", result.stderr)
        self.assertEqual(self.baseline_bytes(), before)

    def test_rejects_untrusted_or_incomplete_captures(self):
        cases = {
            "head_sha": ("0" * 40, "Manifest head_sha"),
            "repository": ("someone/fork", "Manifest repository"),
            "complete": (False, "Manifest complete"),
            "deterministic_hashing": ("", "Manifest deterministic_hashing"),
            "sizes": ("extended", "Manifest sizes"),
            "metric": ("wallClock", "Manifest metric"),
            "workflow_ref": (f"{REPOSITORY}/.github/workflows/other.yml@refs/heads/x",
                             "is not .github/workflows/benchmarks.yml"),
            "swift_version": ("Swift version 6.2 (swift-6.2-RELEASE)", "pinned Swift 6.3.3"),
            "discovered": (IDENTIFIERS[:2], "do not match its discovered benchmarks"),
        }
        before = self.baseline_bytes()
        for key, (value, message) in cases.items():
            with self.subTest(key=key):
                self.write_manifest(**{key: value})
                result = self.adopt()
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(message, result.stderr)
                self.assertEqual(self.baseline_bytes(), before)

    def test_rejects_artifacts_with_other_metrics(self):
        (self.artifact / f"{IDENTIFIERS[0]}.p90.json").write_text('{"wallClock": 1}')
        before = self.baseline_bytes()
        result = self.adopt()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("must contain only 'mallocCountTotal'", result.stderr)
        self.assertEqual(self.baseline_bytes(), before)

    def test_requires_a_completed_run_for_head(self):
        before = self.baseline_bytes()
        for runs, message in (
            ([], "No benchmarks.yml run found for HEAD"),
            ([{"databaseId": 77, "status": "in_progress", "headSha": self.head,
               "createdAt": "2026-01-03T00:00:00Z"}], "has not completed yet"),
            ([{"databaseId": 77, "status": "completed", "headSha": "0" * 40,
               "createdAt": "2026-01-03T00:00:00Z"}], "No benchmarks.yml run found for HEAD"),
        ):
            with self.subTest(message=message):
                self.env["FAKE_RUNS"] = json.dumps(runs)
                result = self.adopt()
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(message, result.stderr)
                self.assertEqual(self.baseline_bytes(), before)


class WorkflowTests(ToolTestCase):
    def test_job_name_and_environment_are_stable(self):
        workflow = WORKFLOW.read_text()
        job = workflow.split("  benchmarks:\n", 1)[1].split("    steps:\n", 1)[0]
        self.assertIn("    name: Package benchmarks\n", job)
        self.assertIn('      SWIFT_DETERMINISTIC_HASHING: "1"\n', job)
        self.assertIn("      JSONSCHEMA_BENCHMARK_CORPUS: required\n", job)
        self.assertIn("      JSONSCHEMA_BENCHMARK_SIZES: pr\n", job)
        self.assertNotIn("refresh_baselines", workflow)
        self.assertNotIn("continue-on-error", workflow)

    def test_step_order_captures_once_and_uploads_the_comparison(self):
        workflow = WORKFLOW.read_text()
        order = [
            "Test benchmark scripts", "Fetch reference corpus", "Discover benchmarks",
            "Capture allocation counts", "Record capture provenance",
            "Compare allocation thresholds", "Upload captured thresholds",
            "Report OrderedJSON benchmarks", "Report JSONSchema benchmarks",
        ]
        positions = [workflow.index(f"    - name: {name}\n") for name in order]
        self.assertEqual(positions, sorted(positions))
        self.assertEqual(workflow.count("thresholds update"), 1)
        self.assertNotIn("thresholds check", workflow)

    def test_capture_is_malloc_only_into_an_ignored_directory(self):
        self.env["FAKE_LISTING"] = ""
        result = subprocess.run(
            ["bash", "-e", "-o", "pipefail", "-c", workflow_command("Capture allocation counts")],
            cwd=self.root, env=self.env, capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        [call] = self.swift_calls()
        self.assertEqual(call[:4], ["package", "--disable-automatic-resolution",
                                    "--allow-writing-to-package-directory", "benchmark"])
        metrics = [call[i + 1] for i, argument in enumerate(call) if argument == "--metric"]
        self.assertEqual(metrics, ["mallocCountTotal"])
        self.assertEqual(call[call.index("--path") + 1], "CapturedThresholds")
        self.assertIn("working-directory: Benchmarks", workflow_step("Capture allocation counts"))
        self.assertIn("Benchmarks/CapturedThresholds/",
                      (REPOSITORY_ROOT / ".gitignore").read_text().splitlines())

    def test_failed_comparison_still_uploads_and_reports(self):
        upload = workflow_step("Upload captured thresholds")
        self.assertIn("if: ${{ !cancelled() && steps.manifest.outcome == 'success' }}", upload)
        self.assertIn("name: benchmark-thresholds", upload)
        self.assertIn("path: Benchmarks/CapturedThresholds/", upload)
        self.assertIn("overwrite: true", upload)
        compare = workflow_step("Compare allocation thresholds")
        self.assertNotIn("if:", compare)
        self.assertIn("--report Benchmarks/CapturedThresholds/report.json", compare)
        for script in ("test_benchmark_thresholds.py", "test_benchmark_pr.py"):
            self.assertIn(f"python3 Benchmarks/Scripts/{script}\n",
                          workflow_command("Test benchmark scripts"))
        for name in ("Report OrderedJSON benchmarks", "Report JSONSchema benchmarks"):
            self.assertIn("if: ${{ !cancelled() && steps.capture.outcome == 'success' }}",
                          workflow_step(name))

    def test_corpus_is_fetched_and_verified_before_discovery(self):
        command = workflow_command("Fetch reference corpus")
        self.assertIn("python3 Benchmarks/Scripts/fetch_schema_corpus.py\n", command)
        self.assertIn("python3 Benchmarks/Scripts/fetch_schema_corpus.py --offline", command)


class ReportTests(ToolTestCase):
    def test_report_is_one_informational_run_that_propagates_crashes(self):
        self.env["FAKE_LISTING"] = ""
        for status in ("0", "3"):
            with self.subTest(status=status):
                self.calls.unlink(missing_ok=True)
                self.summary.unlink(missing_ok=True)
                self.env["FAKE_STATUS"] = status
                result = subprocess.run(
                    ["bash", str(REPORT), "OrderedJSONBenchmarks"], cwd=self.root,
                    env=self.env, capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, int(status), result.stderr)
                [call] = self.swift_calls()
                self.assertEqual(call[call.index("--target") + 1], "OrderedJSONBenchmarks")
                self.assertNotIn("thresholds", call)
                self.assertIn("--disable-automatic-resolution", call)
                self.assertIn("## OrderedJSONBenchmarks (informational timing)",
                              self.summary.read_text())


if __name__ == "__main__":
    unittest.main()
