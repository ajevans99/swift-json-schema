# Isolated keyword representation experiment

This opt-in probe separates a **keyword representation change** from all the
other optimizations in the performance stack. It does not change product
sources or the package benchmark thresholds. The Swift executable intentionally
uses only the JSONSchema and OrderedJSON library targets and an already checked-in
benchmark corpus; builders, macros and unrelated packages are excluded.

## Reproduce

Use a quiet Linux or macOS host, Python 3.12+ and Swift 6.3.3. The two recorded
Git commits must exist in the local clone; fetch the relevant branches if
necessary. SwiftPM may fetch the exact SwiftCollections 1.7.8 dependency.
From the repository root:

```sh
python3 Benchmarks/Probe/KeywordRepresentation/run.py --output /tmp/schema-keywords-new-run
```

The output path must not exist. The script archives the required source and
fixture files into a temporary package, builds three release executables
sequentially, and runs alternating-order trials after all builds finish. The
current checkout is never modified. Use `--jobs 1` to limit compiler pressure
or `--trials 1` for an explicitly preliminary smoke. The default five trials
produce 160 rows. To investigate a later source revision, pass locally
available `--base` and `--pointer` Git revisions. The pointer variant replaces
only the static reference decision plan source; it is not a comparison of two
complete independent commits. Record the output metadata and Package.resolved.

To reproduce the shipped summary without any build or dependency access:

```sh
python3 Benchmarks/Probe/KeywordRepresentation/run.py \
  --summarize Benchmarks/Probe/KeywordRepresentation/results-2026-12-30.jsonl
```

The recorded run used Swift 6.3.3 (x86_64-unknown-linux-gnu) with release
optimization and SwiftCollections 1.7.8 revision
`c423e344e9d88520855da70b8e51c38624895e8b`. The original
[160 raw samples](results-2026-12-30.jsonl) and [summary](summary-2026-12-30.txt)
are retained unmodified. The reproduction script adds correctness signatures
to new raw rows, and normalizes macOS RSS units; the original run already
verified those signatures during execution.

### Variants and controls

- **structs**: exact source at `b0d70dc822ea1635d7577857d26337a3ca8bc717`
  (stack 15, after import formatting).
- **classes**: same source, solely changing the 67 concrete keyword declarations
  matching `^  package struct (\w+):` into `package final class $1:` in
  `Sources/JSONSchema/Keywords/*.swift`. No other source or dependency change.
  This variant is never published or used for product work.
- **pointer**: same structs source, replacing just
  `Sources/JSONSchema/Validation/StaticReferenceDecisionPlan.swift` with the
  initial pointer implementation at `9c526e48c3845fece579d022e9bdade543e8cfcf`.
  This is the **initial** stage-16 experiment, not a claim about any later
  optimized revision.

Every process checks its valid and invalid fixture through both full evaluation
and compiled decision before timing. The four corpus cases alternate good/bad
instances. We measure 600 cold Schema initializations, 2,000 reused full
validations or 1,000 calls retaining the entire result array. For the two
synthetic static-ref fixtures, both variants execute 600 compiled
initializations and 10,000 decision calls. The runner additionally compares
validation checksums, retained count, initial valid annotation count and invalid
error count across variants. The iteration signatures are sanity checks, not a
substitute for official conformance or the independent detailed parity tests.
The 1,000 retained results are kept alive through the timed region.

Wall time measures just the loop; CPU time and peak process RSS come from a
fresh parent process's child resource usage, including startup and setup.
Numbers are medians across five independent processes per mode/variant.
Peak RSS is whole-process high-water memory, not individual retained bytes
and not a leak measurement. This Linux host was shared and individual
samples noisy. Native macOS measurements and separate allocation profiling
remain necessary. The probe does not exercise native app UI or a production
service, and sets no timing thresholds in CI.

## Recorded outcome

Reused full-validation CPU microseconds per operation (less is better):

| Fixture | Struct | Class | Change in CPU time |
|---|---:|---:|---:|
| Poll | 179.549 | 158.900 | −11.5% |
| Combinator-heavy | 96.445 | 68.212 | −29.3% |
| Reference-heavy | 145.326 | 160.228 | +10.2% |
| OpenAPI fragment | 204.541 | 194.476 | −4.9% |

Retaining 1,000 structured results had comparable process peak RSS:

| Fixture | Struct MiB | Class MiB |
|---|---:|---:|
| Poll | 29.22 | 29.23 |
| Combinator-heavy | 24.81 | 24.77 |
| Reference-heavy | 25.12 | 25.30 |
| OpenAPI fragment | 32.12 | 32.23 |

Classes had mixed CPU gains and almost identical peak memory on this
corpus. There is no evidence of a general order-of-magnitude benefit from
representation alone; retain value types, and assess compilation and
evaluation changes separately.

The initial exact-pointer revision improved decision CPU time on the escaped
fixture from 19.127 to 4.017 µs/op (peak RSS 19.42 to 19.33 MiB), while cold
compiled preparation rose from 197.455 to 260.398 µs/op. The simple fixture
had nearly flat decision cost (2.734 to 2.558 µs/op) and a cold cost increase
(178.282 to 202.882 µs/op). These are explicitly measurements of the initial
stage-16 source, not the later optimized graph; repeat the same fixtures when
changing compilation.

## Verification gate before an API stabilization

Run the official conformance groups and focused parity/stress fixtures on
Linux and Apple platforms. Test serial versus concurrent evaluation of the
same cold validator, comparing decision, errors, annotations, completion,
and rendered outputs. Ownership-release tests should check deterministic
lifetime boundaries, not fragile memory ceilings. Exercise at least one
editor-style schema/instance edit consumer and one server-style typed tool
schema consumer using unchanged fixture data, both existing dependency and
candidate pins in disposable local worktrees. Profile schema parsing,
construction and reused validation separately; compare detailed outputs
before performance. No new representation or graph change is justified solely
by wins on the simplest decision fixture.
