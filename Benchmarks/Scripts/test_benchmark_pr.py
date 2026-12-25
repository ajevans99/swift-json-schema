"""Offline cases for the pull request comment, label acceptance and default branch fix."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

from test_benchmark_thresholds import (
    IDENTIFIERS, REPOSITORY, REPOSITORY_ROOT, WORKFLOW, write_thresholds,
)

TOOL = Path(__file__).resolve().parent / "benchmark_pr.py"
PR_WORKFLOW = REPOSITORY_ROOT / ".github/workflows/benchmark-pr.yml"
MARKER = "<!-- benchmark-allocations -->"
FAKE_GH = """#!/usr/bin/env python3
import json, os, shutil, sys
arguments = sys.argv[1:]
stdin = sys.stdin.read() if "--input" in arguments else ""
with open(os.environ["FAKE_CALLS"], "a") as calls:
    calls.write(json.dumps({"arguments": arguments, "stdin": stdin}) + "\\n")
if arguments[:2] == ["repo", "view"]:
    print(os.environ["FAKE_REPOSITORY"])
elif arguments[:2] == ["run", "list"]:
    print(os.environ.get("FAKE_RUNS", "[]"))
elif arguments[:2] == ["run", "download"]:
    if arguments[2] != os.environ.get("FAKE_RUN_ID"):
        sys.exit("no artifact")
    destination = arguments[arguments.index("--dir") + 1]
    shutil.copytree(os.environ["FAKE_ARTIFACT"], destination, dirs_exist_ok=True)
elif arguments[0] == "api":
    method = arguments[arguments.index("-X") + 1] if "-X" in arguments else "GET"
    path = next(argument for argument in arguments if argument.startswith("repos/"))
    if method == "GET" and "/pulls?" in path and ".[].number" in arguments:
        print(os.environ.get("FAKE_FIX_PULLS", ""))
    elif method == "GET" and "/pulls?" in path:
        print(os.environ.get("FAKE_PULLS", "[]"))
    elif method == "GET" and path.endswith("/comments"):
        print(os.environ.get("FAKE_COMMENT_IDS", ""))
    else:
        print("{}")
else:
    sys.exit(f"unexpected gh call: {arguments}")
"""
GIT_IDENTITY = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
                "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}


class PullRequestToolTestCase(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        bin_directory = self.root / "bin"
        bin_directory.mkdir()
        (bin_directory / "gh").write_text(FAKE_GH)
        (bin_directory / "gh").chmod(0o755)
        self.calls = self.root / "calls"
        self.event = self.root / "event.json"
        self.capture = self.root / "capture"
        self.env = {
            key: value for key, value in os.environ.items()
            if not key.startswith(("GITHUB_", "GIT_"))
        }
        self.env.update({
            "PATH": f"{bin_directory}{os.pathsep}{os.environ['PATH']}",
            "FAKE_CALLS": str(self.calls),
            "FAKE_REPOSITORY": REPOSITORY,
            "GITHUB_REPOSITORY": REPOSITORY,
        })
        self.head = "a" * 40

    def tool(self, *arguments, cwd=REPOSITORY_ROOT):
        return subprocess.run(
            ["python3", str(TOOL), *arguments], cwd=cwd, env=self.env,
            capture_output=True, text=True,
        )

    def gh_calls(self):
        if not self.calls.exists():
            return []
        return [json.loads(line) for line in self.calls.read_text().splitlines()]

    def writes(self):
        return [
            (call["arguments"][call["arguments"].index("-X") + 1],
             next(argument for argument in call["arguments"] if argument.startswith("repos/")),
             json.loads(call["stdin"]) if call["stdin"] else None)
            for call in self.gh_calls()
            if call["arguments"][0] == "api" and "-X" in call["arguments"]
        ]

    def write_report(self, rows, benchmarks=3, directory=None):
        directory = directory or self.capture
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "report.json").write_text(json.dumps({
            "schema": 1, "metric": "mallocCountTotal", "benchmarks": benchmarks,
            "differences": [
                {"status": status, "name": name, "committed": old, "measured": new}
                for status, name, old, new in rows
            ],
        }))

    def workflow_run(self, **changes):
        run = {
            "id": 77, "event": "pull_request", "conclusion": "failure",
            "html_url": f"https://github.com/{REPOSITORY}/actions/runs/77",
            "head_sha": self.head, "head_branch": "feature",
            "head_repository": {"owner": {"login": "example"},
                                "full_name": REPOSITORY},
        }
        run.update(changes)
        self.event.write_text(json.dumps({
            "workflow_run": run, "repository": {"default_branch": "main"},
        }))

    def pulls(self, labels=(), head_repository=REPOSITORY, head_sha=None):
        self.env["FAKE_PULLS"] = json.dumps([{
            "number": 7, "head_sha": head_sha or self.head, "head_ref": "feature",
            "head_repository": head_repository, "labels": list(labels),
        }])


class CommentTests(PullRequestToolTestCase):
    def comment(self):
        return self.tool("comment", "--event", str(self.event), "--capture", str(self.capture))

    def test_differences_create_one_sticky_comment(self):
        self.workflow_run()
        self.pulls()
        self.write_report([
            ("regression", IDENTIFIERS[0], 3782, 3790),
            ("regression", IDENTIFIERS[1], 100, 150),
            ("stale", IDENTIFIERS[2], 5, 4),
        ])
        result = self.comment()
        self.assertEqual(result.returncode, 0, result.stderr)
        [(method, path, payload)] = self.writes()
        self.assertEqual((method, path), ("POST", f"repos/{REPOSITORY}/issues/7/comments"))
        body = payload["body"]
        self.assertTrue(body.startswith(MARKER + "\n"))
        self.assertIn("### ❌ Benchmark allocations: 3 of 3 differ", body)
        self.assertIn(f"| regression | 2 | `{IDENTIFIERS[1]}` +50 (1.500×) |", body)
        self.assertIn(f"| stale | `{IDENTIFIERS[2]}` | 5 | 4 | -1 | 0.800× |", body)
        self.assertIn("add the `accept-benchmarks` label", body)
        self.assertIn("benchmark_thresholds.py adopt --run 77", body)
        [lookup] = [call["arguments"] for call in self.gh_calls()
                    if any("/pulls?" in argument for argument in call["arguments"])]
        self.assertIn(f"repos/{REPOSITORY}/pulls?state=open&per_page=100&head=example:feature",
                      lookup)

    def test_existing_comment_is_updated_and_a_match_never_creates_one(self):
        self.workflow_run(conclusion="success")
        self.pulls()
        self.write_report([])
        self.env["FAKE_COMMENT_IDS"] = "555\n556"
        result = self.comment()
        self.assertEqual(result.returncode, 0, result.stderr)
        [(method, path, payload)] = self.writes()
        self.assertEqual((method, path), ("PATCH", f"repos/{REPOSITORY}/issues/comments/555"))
        self.assertIn("### ✅ Benchmark allocations match", payload["body"])
        self.calls.unlink()
        self.env["FAKE_COMMENT_IDS"] = ""
        result = self.comment()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.writes(), [])

    def test_runs_without_a_report_only_update_an_existing_comment(self):
        self.workflow_run()
        self.pulls()
        result = self.comment()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.writes(), [])
        self.env["FAKE_COMMENT_IDS"] = "555"
        result = self.comment()
        self.assertEqual(result.returncode, 0, result.stderr)
        [(method, _, payload)] = self.writes()
        self.assertEqual(method, "PATCH")
        self.assertIn("were not compared", payload["body"])

    def test_forks_are_told_to_adopt_locally(self):
        self.workflow_run()
        self.pulls(head_repository="someone/swift-json-schema")
        self.write_report([("stale", IDENTIFIERS[2], 5, 4)])
        result = self.comment()
        self.assertEqual(result.returncode, 0, result.stderr)
        [(_, _, payload)] = self.writes()
        self.assertNotIn("accept-benchmarks", payload["body"])
        self.assertIn("adopt them locally", payload["body"])

    def test_superseded_or_cancelled_runs_do_not_comment(self):
        self.write_report([("stale", IDENTIFIERS[2], 5, 4)])
        for run, pull_sha in (({}, "b" * 40), ({"conclusion": "cancelled"}, None),
                              ({"event": "push"}, None)):
            with self.subTest(run=run):
                self.calls.unlink(missing_ok=True)
                self.workflow_run(**run)
                self.pulls(head_sha=pull_sha)
                result = self.comment()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.writes(), [])

    def test_untrusted_reports_are_rejected(self):
        self.workflow_run()
        self.pulls()
        valid = {"status": "stale", "name": IDENTIFIERS[2], "committed": 5, "measured": 4}
        for row in (
            {**valid, "name": "x` | injected"},
            {**valid, "name": "a\nb"},
            {**valid, "status": "regression"},
            {**valid, "status": "missing"},
            {**valid, "committed": True},
            {**valid, "measured": -1},
            {**valid, "extra": 1},
            "row",
        ):
            with self.subTest(row=row):
                self.capture.mkdir(exist_ok=True)
                (self.capture / "report.json").write_text(json.dumps({
                    "schema": 1, "metric": "mallocCountTotal", "benchmarks": 3,
                    "differences": [row],
                }))
                result = self.comment()
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(self.writes(), [])


class ResolveTests(PullRequestToolTestCase):
    def resolve(self):
        result = self.tool("resolve", "--event", str(self.event))
        outputs = dict(line.split("=", 1) for line in result.stdout.splitlines() if "=" in line)
        return result, outputs

    def labeled(self, label="accept-benchmarks", head_repository=REPOSITORY, ref="feature"):
        self.event.write_text(json.dumps({
            "label": {"name": label},
            "pull_request": {"number": 7, "head": {
                "sha": self.head, "ref": ref, "repo": {"full_name": head_repository}}},
        }))

    def test_completed_run_on_a_labeled_pull_request_is_accepted(self):
        self.workflow_run()
        self.pulls(labels=["accept-benchmarks"])
        result, outputs = self.resolve()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(outputs, {"checkout": "true", "number": "7", "head_sha": self.head,
                                   "head_ref": "feature", "run_id": "77"})

    def test_adding_the_label_accepts_the_latest_run(self):
        self.labeled()
        result, outputs = self.resolve()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(outputs["checkout"], "true")
        self.assertEqual(outputs["run_id"], "")

    def test_unlabeled_or_other_labels_do_nothing(self):
        self.workflow_run()
        self.pulls(labels=["auto-format"])
        self.assertEqual(self.resolve()[1], {"checkout": "false"})
        self.labeled(label="auto-format")
        self.assertEqual(self.resolve()[1], {"checkout": "false"})
        self.assertEqual(self.writes(), [])

    def test_forks_get_instructions_and_lose_the_label(self):
        self.labeled(head_repository="someone/swift-json-schema")
        result, outputs = self.resolve()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(outputs, {"checkout": "false"})
        writes = self.writes()
        self.assertEqual([(method, path) for method, path, _ in writes], [
            ("POST", f"repos/{REPOSITORY}/issues/7/comments"),
            ("DELETE", f"repos/{REPOSITORY}/issues/7/labels/accept-benchmarks"),
        ])
        self.assertIn("benchmark_thresholds.py adopt", writes[0][2]["body"])

    def test_any_valid_branch_name_is_accepted(self):
        for ref in ("feature/foo+bar", "fix/ünïcode-ß", "a@{b}#c"):
            with self.subTest(ref=ref):
                self.labeled(ref=ref)
                result, outputs = self.resolve()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((outputs["checkout"], outputs["head_ref"]), ("true", ref))

    def test_branch_names_cannot_inject_outputs(self):
        for ref in ("feature\ncheckout=true", "feature\rx", "feature\x00", ""):
            with self.subTest(ref=ref):
                self.labeled(ref=ref)
                result, outputs = self.resolve()
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertNotIn("checkout", outputs)


class GitTestCase(PullRequestToolTestCase):
    def setUp(self):
        super().setUp()
        self.origin = self.root / "origin.git"
        seed = self.root / "seed"
        (seed / ".github/workflows").mkdir(parents=True)
        shutil.copy(WORKFLOW, seed / ".github/workflows/benchmarks.yml")
        write_thresholds(seed / "Benchmarks/Baselines", {
            IDENTIFIERS[0]: 3782, IDENTIFIERS[1]: 5,
            "OrderedJSONBenchmarks.parse.removed.OrderedJSON": 9,
        })
        git_env = {**self.env, **GIT_IDENTITY}
        subprocess.run(["git", "init", "-q", "--bare", str(self.origin)], check=True)
        for command in (["init", "-q", "-b", "main"], ["add", "."],
                        ["commit", "-q", "-m", "init"],
                        ["remote", "add", "origin", str(self.origin)],
                        ["push", "-q", "origin", "main", "main:feature"]):
            subprocess.run(["git", *command], cwd=seed, env=git_env, check=True)
        self.checkout = self.root / "checkout"
        subprocess.run(["git", "clone", "-q", "-b", "feature", str(self.origin),
                        str(self.checkout)], check=True)
        self.head = self.git("rev-parse", "HEAD")
        self.artifact = self.root / "artifact"
        write_thresholds(self.artifact,
                         {IDENTIFIERS[0]: 3790, IDENTIFIERS[1]: 5, IDENTIFIERS[2]: 0})
        self.manifest = {
            "schema": 1, "metric": "mallocCountTotal", "statistic": "p90",
            "repository": REPOSITORY,
            "workflow_ref": f"{REPOSITORY}/.github/workflows/benchmarks.yml@refs/pull/7/merge",
            "run_id": "77", "head_sha": self.head,
            "swift_version": "Swift version 6.3.3 (swift-6.3.3-RELEASE)",
            "deterministic_hashing": "1", "corpus": "required", "sizes": "pr",
            "complete": True, "discovered": IDENTIFIERS,
        }
        (self.artifact / "manifest.json").write_text(json.dumps(self.manifest))
        self.env.update({
            "FAKE_RUN_ID": "77",
            "FAKE_ARTIFACT": str(self.artifact),
            "FAKE_RUNS": json.dumps([{"databaseId": 77, "status": "completed",
                                      "headSha": self.head,
                                      "createdAt": "2026-01-01T00:00:00Z"}]),
        })

    def git(self, *arguments, cwd=None):
        return subprocess.run(
            ["git", *arguments], cwd=cwd or self.checkout, check=True,
            capture_output=True, text=True,
        ).stdout.strip()

    def remote_head(self, branch):
        return self.git("--git-dir", str(self.origin), "rev-parse", branch, cwd=self.root)


class AcceptTests(GitTestCase):
    def accept(self, *arguments):
        return self.tool("accept", "--number", "7", "--head-sha", self.head,
                         "--head-ref", "feature", *arguments, cwd=self.checkout)

    def test_commits_only_baselines_pushes_and_removes_the_label(self):
        result = self.accept("--run", "77")
        self.assertEqual(result.returncode, 0, result.stderr)
        pushed = self.remote_head("feature")
        self.assertNotEqual(pushed, self.head)
        self.assertEqual(self.git("rev-parse", "HEAD"), pushed)
        changed = self.git("diff", "--name-only", self.head, pushed).splitlines()
        self.assertEqual(sorted(changed), sorted(
            f"Benchmarks/Baselines/{name}.p90.json"
            for name in (IDENTIFIERS[0], IDENTIFIERS[2],
                         "OrderedJSONBenchmarks.parse.removed.OrderedJSON")))
        message = self.git("log", "-1", "--format=%an <%ae>%n%B")
        self.assertIn("github-actions[bot] <41898282+github-actions[bot]@users.noreply."
                      "github.com>", message)
        self.assertIn("Adopt CI allocation thresholds from run 77", message)
        self.assertIn(f"updated {IDENTIFIERS[0]}: 3782 -> 3790", message)
        self.assertIn("Accepted with the accept-benchmarks label.", message)
        self.assertEqual([(method, path) for method, path, _ in self.writes()], [
            ("DELETE", f"repos/{REPOSITORY}/issues/7/labels/accept-benchmarks"),
        ])

    def test_waits_for_a_running_or_unlisted_benchmark_and_keeps_the_label(self):
        for runs in ([{"databaseId": 78, "status": "in_progress", "headSha": self.head,
                       "createdAt": "2026-01-02T00:00:00Z"}], []):
            with self.subTest(runs=runs):
                self.calls.unlink(missing_ok=True)
                self.env["FAKE_RUNS"] = json.dumps(runs)
                result = self.accept()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("accepted when it finishes", result.stdout)
                self.assertEqual(self.remote_head("feature"), self.head)
                self.assertEqual(self.writes(), [])

    def test_a_moved_branch_is_left_for_its_own_run(self):
        result = self.tool("accept", "--number", "7", "--head-sha", "b" * 40,
                           "--head-ref", "feature", cwd=self.checkout)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head("feature"), self.head)
        self.assertEqual(self.gh_calls(), [])

    def test_rejected_captures_are_explained_and_not_pushed(self):
        (self.artifact / "manifest.json").write_text(
            json.dumps({**self.manifest, "head_sha": "0" * 40}))
        result = self.accept("--run", "77")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(self.remote_head("feature"), self.head)
        self.assertEqual(self.git("status", "--porcelain"), "")
        writes = self.writes()
        self.assertEqual([method for method, _, _ in writes], ["POST", "DELETE"])
        self.assertIn("Manifest head_sha", writes[0][2]["body"])

    def test_matching_thresholds_only_remove_the_label(self):
        shutil.rmtree(self.checkout / "Benchmarks/Baselines")
        write_thresholds(self.checkout / "Benchmarks/Baselines",
                         {IDENTIFIERS[0]: 3790, IDENTIFIERS[1]: 5, IDENTIFIERS[2]: 0})
        for command in (["add", "-A"], ["commit", "-q", "-m", "match"],
                        ["push", "-q", "origin", "feature"]):
            subprocess.run(["git", *command], cwd=self.checkout,
                           env={**self.env, **GIT_IDENTITY}, check=True)
        self.head = self.git("rev-parse", "HEAD")
        (self.artifact / "manifest.json").write_text(
            json.dumps({**self.manifest, "head_sha": self.head}))
        result = self.accept("--run", "77")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head("feature"), self.head)
        self.assertEqual([method for method, _, _ in self.writes()], ["DELETE"])


class FixMainTests(GitTestCase):
    def setUp(self):
        super().setUp()
        self.git("checkout", "-q", "--detach", self.head)
        self.manifest.update(event_name="push")
        (self.artifact / "manifest.json").write_text(json.dumps(self.manifest))
        self.write_report([("regression", IDENTIFIERS[0], 3782, 3790)])

    def fix_main(self):
        return self.tool("fix-main", "--event", str(self.event),
                         "--capture", str(self.capture), cwd=self.checkout)

    def test_failed_main_gate_opens_a_pull_request(self):
        self.workflow_run(event="push", head_branch="main")
        result = self.fix_main()
        self.assertEqual(result.returncode, 0, result.stderr)
        branch = self.remote_head("benchmarks/adopt-main")
        self.assertEqual(self.git("rev-parse", f"{branch}^"), self.head)
        [(method, path, payload)] = self.writes()
        self.assertEqual((method, path), ("POST", f"repos/{REPOSITORY}/pulls"))
        self.assertEqual((payload["head"], payload["base"]), ("benchmarks/adopt-main", "main"))
        self.assertEqual(payload["title"], "Adopt main's allocation thresholds from run 77")
        self.assertIn(f"| regression | `{IDENTIFIERS[0]}` | 3782 | 3790 | +8 |",
                      payload["body"])

    def test_an_open_fix_pull_request_is_updated(self):
        self.workflow_run(event="push", head_branch="main")
        self.env["FAKE_FIX_PULLS"] = "12"
        result = self.fix_main()
        self.assertEqual(result.returncode, 0, result.stderr)
        [(method, path, payload)] = self.writes()
        self.assertEqual((method, path), ("PATCH", f"repos/{REPOSITORY}/pulls/12"))
        self.assertEqual(set(payload), {"title", "body"})

    def test_superseded_main_runs_leave_the_fix_pull_request_alone(self):
        seed = self.root / "seed"
        (seed / "newer").write_text("newer")
        for command in (["add", "."], ["commit", "-q", "-m", "newer"],
                        ["push", "-q", "origin", "main"]):
            subprocess.run(["git", *command], cwd=seed, env={**self.env, **GIT_IDENTITY},
                           check=True)
        self.workflow_run(event="push", head_branch="main")
        result = self.fix_main()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("is superseded", result.stdout)
        self.assertEqual(self.git("ls-remote", "--heads", "origin", "benchmarks/adopt-main"), "")
        self.assertEqual(self.writes(), [])

    def test_only_threshold_failures_on_the_default_branch_are_fixed(self):
        cases = [
            ({"event": "push", "head_branch": "main", "conclusion": "success"}, True),
            ({"event": "push", "head_branch": "feature"}, True),
            ({"event": "pull_request", "head_branch": "main"}, True),
            ({"event": "push", "head_branch": "main"}, False),
        ]
        for run, has_report in cases:
            with self.subTest(run=run, has_report=has_report):
                if not has_report:
                    self.write_report([])
                self.workflow_run(**run)
                result = self.fix_main()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.gh_calls(), [])
                self.assertEqual(self.git("ls-remote", "--heads", "origin",
                                          "benchmarks/adopt-main"), "")


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        self.workflow = PR_WORKFLOW.read_text()

    def job(self, name):
        return self.workflow.split(f"\n  {name}:\n", 1)[1].split("\n\n  ", 1)[0]

    def test_tokens_are_minimal_and_the_pat_only_checks_out_or_proposes(self):
        self.assertIn("\npermissions: {}\n", self.workflow)
        self.assertEqual(self.workflow.count("secrets.PAT"), 4)
        self.assertEqual(self.job("comment").count("secrets.PAT"), 0)
        self.assertEqual(self.job("accept").count("token: ${{ secrets.PAT }}"), 1)
        self.assertIn("contents: read", self.job("accept"))
        self.assertNotIn("contents: write", self.workflow)

    def test_only_trusted_scripts_run_and_shell_commands_take_no_expressions(self):
        runs = re.findall(r"      run: \|\n((?:        .*\n)+)", self.workflow)
        self.assertEqual(len(runs), 6)
        for command in runs:
            self.assertNotIn("${{", command)
            for script in re.findall(r"python3 (\S+)", command):
                self.assertRegex(script, r"^(\.\./)?trusted/Benchmarks/Scripts/benchmark_pr\.py$")
        for job in ("comment", "accept", "fix-main"):
            trusted = self.job(job).split("- name: Check out trusted scripts\n", 1)[1]
            trusted = trusted.split("\n    - name:", 1)[0]
            self.assertIn("ref: ${{ github.event.repository.default_branch }}", trusted)
            self.assertIn("persist-credentials: false", trusted)

    def test_label_and_artifact_names_match_the_tools(self):
        self.assertIn("github.event.label.name == 'accept-benchmarks'", self.workflow)
        self.assertEqual(self.workflow.count("--name benchmark-thresholds"), 2)
        self.assertIn("workflows: [Benchmarks]", self.workflow)
        self.assertIn("name: Benchmarks\n", WORKFLOW.read_text())


if __name__ == "__main__":
    unittest.main()
