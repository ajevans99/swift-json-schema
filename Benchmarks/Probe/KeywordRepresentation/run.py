#!/usr/bin/env python3
"""Reproduce the isolated keyword representation experiment without editing a checkout."""
import argparse
import collections
import io
import json
import math
import pathlib
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tarfile
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
REPOSITORY = HERE.parents[2]
BASE = "b0d70dc822ea1635d7577857d26337a3ca8bc717"
POINTER = "9c526e48c3845fece579d022e9bdade543e8cfcf"
COLLECTIONS_REVISION = "c423e344e9d88520855da70b8e51c38624895e8b"
GRAPH_PATH = "Sources/JSONSchema/Validation/StaticReferenceDecisionPlan.swift"
KEYWORD_PATTERN = re.compile(r"^  package struct (\w+):", re.MULTILINE)
CORPUS = ("poll", "combinator-heavy", "reference-heavy", "openapi-fragment")
STATIC_CASES = ("static-simple", "static-escaped")
ITERATIONS = {
    "construct": 600, "reuse": 2000, "retained": 1000,
    "compiledConstruct": 600, "decision": 10000,
}
# Each fresh Python process sees only its own benchmark child in RUSAGE_CHILDREN.
# On Darwin ru_maxrss is bytes, while on Linux it is KiB.
CHILD_WRAPPER = """
import json, resource, subprocess, sys
p = subprocess.run(sys.argv[1:], capture_output=True, text=True, check=True)
r = resource.getrusage(resource.RUSAGE_CHILDREN)
peak_kib = r.ru_maxrss / 1024 if sys.platform == "darwin" else r.ru_maxrss
print(json.dumps(dict(output=p.stdout.strip(), cpu=r.ru_utime+r.ru_stime, peakKiB=peak_kib)))
"""


def command(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def plan(trials):
    for trial in range(trials):
        for fixtures, modes, variants in (
            (CORPUS, ("construct", "reuse", "retained"), ("structs", "classes")),
            (STATIC_CASES, ("compiledConstruct", "decision"), ("structs", "pointer")),
        ):
            for fixture in fixtures:
                for mode in modes:
                    for variant in variants if trial % 2 == 0 else reversed(variants):
                        yield fixture, mode, variant, trial


def make_package(root, base, pointer, swift, jobs, output):
    # Archive only public library sources and the checked-in corpus. No macros,
    # downstream applications, Git config, or changes to the source checkout.
    package = root / "representation-bench"
    package.mkdir()
    fixtures = "Benchmarks/JSONSchemaBenchmarks/Resources"
    archive = subprocess.check_output(
        ["git", "-C", str(REPOSITORY), "archive", base,
         "Sources/OrderedJSON", "Sources/JSONSchema", fixtures]
    )
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(package, filter="data")
    shutil.move(package / fixtures, package / "Fixtures")
    source = package / "Sources/RepresentationProbe"
    source.mkdir()
    shutil.copyfile(HERE / "main.swift", source / "main.swift")
    shutil.copyfile(HERE / "Package.swift.template", package / "Package.swift")
    # Match the two literal direct-ref fixtures used in the recorded run.
    for name, key, reference in (
        ("static-simple", "entry", "#/$defs/entry"),
        ("static-escaped", "entry/a b", "#/$defs/entry~1a%20b"),
    ):
        schema = {
            "$defs": {key: {"type": "integer", "minimum": 2, "maximum": 10}},
            "properties": {"a": {"$ref": reference}, "b": {"items": {"$ref": reference}}},
        }
        for suffix, value in (
            (".schema.json", schema),
            (".instance.json", {"a": 3, "b": [2, 10]}),
            (".invalid.instance.json", {"a": 3, "b": [2, 11]}),
        ):
            (package / "Fixtures" / (name + suffix)).write_text(json.dumps(value))
    graph = package / GRAPH_PATH
    original_keywords = {}
    # Match only concrete keyword declarations at the same indentation as the
    # Swift source from the original isolated experiment.
    for file in sorted((package / "Sources/JSONSchema/Keywords").glob("*.swift")):
        original = file.read_bytes().decode('utf-8')
        if KEYWORD_PATTERN.search(original):
            original_keywords[file] = original

    def build(variant):
        with (output / (variant + "-build.log")).open("w") as log:
            subprocess.run(
                [swift, "build", "-c", "release", "-j", str(jobs), "--product",
                 "RepresentationProbe"],
                cwd=package, stdout=log, stderr=subprocess.STDOUT, check=True,
            )
        binary_dir = pathlib.Path(command(swift, "build", "-c", "release", "--show-bin-path", cwd=package))
        binary = root / ("probe-" + variant)
        shutil.copy2(binary_dir / "RepresentationProbe", binary)
        return binary

    count = sum(len(KEYWORD_PATTERN.findall(value)) for value in original_keywords.values())
    if count != 67 and base == BASE:
        raise RuntimeError(f"Expected 67 declaration substitutions at {BASE}, got {count}")
    metadata = {
        "base": base, "pointer_source": pointer, "class_substitutions": count,
        "swift": command(swift, "--version"), "platform": platform.platform(),
        "iterations": ITERATIONS, "build": "release", "compiler_jobs": jobs,
        "swift_collections": {"version": "1.7.8", "revision": COLLECTIONS_REVISION},
        "notes": "Pointer variant replaces only " + GRAPH_PATH + ".",
    }
    (output / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
    paths = {"structs": build("structs")}
    lock = json.loads((package / "Package.resolved").read_text())
    collection = next(pin for pin in lock["pins"] if pin["identity"] == "swift-collections")
    if collection["state"]["revision"] != COLLECTIONS_REVISION:
        raise RuntimeError("SwiftCollections resolved to a different source revision")
    for file, original in original_keywords.items():
        file.write_bytes(KEYWORD_PATTERN.sub(r"  package final class \1:", original).encode('utf-8'))
    paths["classes"] = build("classes")
    for file, original in original_keywords.items():
        file.write_bytes(original.encode('utf-8'))
    graph.write_bytes(subprocess.check_output([
        "git", "-C", str(REPOSITORY), "show", f"{pointer}:{GRAPH_PATH}",
    ]))
    paths["pointer"] = build("pointer")
    shutil.copyfile(package / "Package.resolved", output / "Package.resolved")
    return paths, package / "Fixtures"


def measure(paths, fixtures, trials, output):
    rows, signatures = [], {}
    with (output / "results.jsonl").open("x") as file:
        for fixture, mode, variant, trial in plan(trials):
            n = ITERATIONS[mode]
            result = json.loads(command(
                sys.executable, "-c", CHILD_WRAPPER, str(paths[variant]), mode,
                fixture, str(n), str(fixtures),
            ))
            fields = dict(field.split("=", 1) for field in result.pop("output").split())
            if (fields["fixture"], fields["mode"], int(fields["iterations"])) != (fixture, mode, n):
                raise RuntimeError(f"Wrong benchmark output: {fields}")
            signature = tuple(int(fields[k]) for k in ("checksum", "retained", "validAnnotations", "invalidErrors"))
            key = fixture, mode
            if signatures.setdefault(key, signature) != signature:
                raise RuntimeError(f"Mismatched correctness signature for {key} in {variant}: {signature}")
            row = {
                "variant": variant, "fixture": fixture, "mode": mode, "trial": trial,
                "n": n, "wall": int(fields["elapsed_ns"]) / 1e9, **result,
                "signature": list(signature),
            }
            rows.append(row)
            file.write(json.dumps(row) + "\n")
            file.flush()
    return rows


def summarize(rows):
    if not rows:
        raise ValueError("No benchmark rows")
    trials = max(row["trial"] for row in rows) + 1
    observed = set()
    groups = collections.defaultdict(list)
    for row in rows:
        fixture, mode, variant, trial = (
            row["fixture"], row["mode"], row["variant"], row["trial"]
        )
        key = fixture, mode, variant, trial
        if key in observed or row["n"] != ITERATIONS[mode]:
            raise ValueError(f"Duplicate or invalid sample: {key}")
        observed.add(key)
        if not all(math.isfinite(row[k]) and row[k] >= 0 for k in ("cpu", "wall", "peakKiB")):
            raise ValueError(f"Invalid metric: {row}")
        groups[(fixture, mode, variant)].append(row)
    if observed != set(plan(trials)):
        raise ValueError("A complete experiment must contain each planned sample exactly once")
    lines = []
    for (fixture, mode, variant), values in groups.items():
        cpu = round(statistics.median(v["cpu"] * 1e6 / v["n"] for v in values), 3)
        wall = round(statistics.median(v["wall"] * 1e6 / v["n"] for v in values), 3)
        rss = round(statistics.median(v["peakKiB"] / 1024 for v in values), 2)
        lines.append(f"{fixture} {mode} {variant} CPUus {cpu} wallus {wall} peakMiB {rss}")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default=BASE, help="Git revision for both representation variants")
    parser.add_argument("--pointer", default=POINTER, help="Git revision of the alternate pointer source")
    parser.add_argument("--output", type=pathlib.Path, help="New directory for raw results, summary and build logs")
    parser.add_argument("--trials", type=int, default=5)
    parser.add_argument("--swift", default="swift")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--summarize", type=pathlib.Path, help="Validate and summarize an existing JSONL, without building")
    args = parser.parse_args()
    if args.summarize:
        print(summarize([json.loads(line) for line in args.summarize.read_text().splitlines()]))
        return
    if sys.platform not in ("linux", "darwin"):
        parser.error("Linux or macOS resource accounting required")
    if args.output is None or args.trials < 1 or args.jobs < 1:
        parser.error("--output (new directory), positive --trials and --jobs required")
    args.output = args.output.resolve()
    args.output.mkdir(parents=True, exist_ok=False)
    base = command("git", "-C", str(REPOSITORY), "rev-parse", args.base + "^{commit}")
    pointer = command("git", "-C", str(REPOSITORY), "rev-parse", args.pointer + "^{commit}")
    with tempfile.TemporaryDirectory(prefix="schema-representation-") as scratch:
        paths, fixtures = make_package(pathlib.Path(scratch), base, pointer, args.swift, args.jobs, args.output)
        result = summarize(measure(paths, fixtures, args.trials, args.output))
    (args.output / "summary.txt").write_text(result + "\n")
    print(result)


if __name__ == "__main__":
    main()
