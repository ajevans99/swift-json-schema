# Benchmarks

Performance benchmarks for `OrderedJSON`'s parser/serializer and `JSONSchema` validation hot paths, using [`ordo-one/package-benchmark`](https://github.com/ordo-one/package-benchmark).

## Running locally

You'll need the `jemalloc` system library (a `package-benchmark` dependency for memory metrics).

**macOS:**

```bash
brew install jemalloc
```

**Ubuntu / Debian:**

```bash
sudo apt-get install libjemalloc-dev
```

Then run:

```bash
cd Benchmarks
swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark
```

Limit runs to one suite with `--target OrderedJSONBenchmarks` or `--target JSONSchemaBenchmarks`. This compiles in release mode and reports wall-clock time, total CPU time, and `malloc` count. Output goes to stdout as percentile tables. The local package dependency is explicitly named so these commands also work in renamed clones and Git worktrees.

The committed corpus works offline. To include both downloaded corpora used
by CI, fetch them before building:

```bash
Benchmarks/Scripts/fetch-reference-corpus.sh
python3 Benchmarks/Scripts/fetch_schema_corpus.py
cd Benchmarks
JSONSCHEMA_BENCHMARK_CORPUS=required \
  swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark
```

The scripts download immutable upstream files and verify their SHA-256 checksums.
Downloaded schemas, licenses, and reference JSON files are ignored by Git.

## What gets benchmarked

### OrderedJSON

For each file in [`OrderedJSONBenchmarks/Resources/`](./OrderedJSONBenchmarks/Resources/):

- **`parse.<file>.OrderedJSON`** — `JSONValue.parse(data)`
- **`parse.<file>.JSONDecoder`** — `JSONDecoder().decode(JSONValue.self, from: data)`, the `Codable` route
- **`parse.<file>.JSONSerialization`** — `JSONSerialization.jsonObject(with:)`, the untyped Foundation route
- **`serialize.<file>.OrderedJSON`** — `value.serializedData()`
- **`serialize.<file>.JSONEncoder.sortedKeys`** — `JSONEncoder` with `.sortedKeys`, deterministic output with sorting rather than insertion-order preservation
- **`roundtrip.<file>.OrderedJSON`** — full `parse → emit → parse` cycle (the workload that motivated `OrderedJSON` in the first place — see [#149](https://github.com/ajevans99/swift-json-schema/issues/149))
- **`roundtrip.<file>.JSONDecoder.JSONEncoder.sortedKeys`** — decode `JSONValue`, encode with sorted keys, then decode `JSONValue` again
- **`roundtrip.<file>.JSONSerialization.sortedKeys`** — parse an untyped Foundation object graph, emit with sorted keys, then parse the emitted bytes again

These are workload comparisons, **not semantically interchangeable APIs**.
OrderedJSON preserves source object-key order (including its last-duplicate-wins
position rule). Foundation's keyed decoding does not promise that order, and
sorting produces a different order while doing additional work.
`JSONDecoder<JSONValue>` includes Codable dispatch and builds the same Swift
value type; `JSONSerialization` instead builds an untyped Foundation graph.
Number representation, duplicate-key handling, escaping, and encoded bytes
can differ. A successful Foundation round trip does not establish OrderedJSON's
ordering or byte-stability contract.

File I/O and the initial parse for serialize-only cases happen outside measurement.
Decoder/encoder construction and encoder configuration remain inside each measured
invocation, matching the existing parse/serialize cases. Round trips include both
parses and serialization; no stage is precomputed.

### Latency and throughput

OrderedJSON cases with inputs below 1 KiB report latency in nanoseconds; larger
ones use microseconds to avoid rounding multi-millisecond results to whole
milliseconds. Inputs of at least 16 KiB also report package-benchmark's built-in
**Throughput (# / s)**: documents/second for parse or serialize, and complete
cycles/second for round trips. There is no batching or byte-count scaling, so
time and allocations remain per operation, including on tiny inputs.

For parse input throughput in MiB/s, multiply documents/second by the exact
input size in bytes and divide by 1,048,576. Get that size with
`wc -c OrderedJSONBenchmarks/Resources/<file>.json`. Do not call this serializer
output throughput: emitted sizes can differ from the source and across APIs.
For a round trip, input-normalized throughput counts the source once, not three
times, and is not a count of all bytes traversed.

### Comparing a candidate locally

Use the same machine, toolchain, locked dependencies, fetched corpus, and release
configuration for both revisions. Measure timing separately from allocations:
instrumentation and machine load can affect timing, especially on tiny inputs.
For example, from `Benchmarks/`:

```bash
export SWIFT_DETERMINISTIC_HASHING=1
swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark \
  baseline update before-time-1 --target OrderedJSONBenchmarks \
  --metric wallClock --metric throughput --no-progress
swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark \
  baseline update before-alloc-1 --target OrderedJSONBenchmarks \
  --metric mallocCountTotal --no-progress
```

Repeat with unique names (`before-time-2`, `before-time-3` and corresponding
allocation runs), then repeat for the candidate using `after-*` names.
Inspect deltas from `Benchmarks/` with:

```bash
swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark \
  baseline compare before-time-1 after-time-1 --target OrderedJSONBenchmarks --no-progress
```

These local named baselines live under `.benchmarkBaselines`, not the committed
Linux thresholds in `Baselines`. Report per-run medians/p90s and their range,
not only the fastest run; inspect the whole corpus for tradeoffs.
Use `--filter '^parse\.(twitter|canada)\.OrderedJSON$'` for an initial focused
investigation, but not as a substitute for the broader comparison.

Profile the release workload (for example with Instruments Time Profiler on
macOS) separately from these measurements. Start with string-heavy Twitter and
numeric Canada. Neither string fast paths nor direct integer parsing are
justified until the profile and repeated candidate measurements support them.

### JSONSchema

The six committed schemas in [`JSONSchemaBenchmarks/Resources/`](./JSONSchemaBenchmarks/Resources/)
each have one valid and one invalid instance: **66 cases** total (6 construction,
12 warmed validation, and 48 validation-plus-output).

Two generated enum probes add **8 cases**, bringing the offline suite to **74**.
`construct.enum-{8,128}.Schema.init` measures index construction cost;
`validate.enum-{8,128}.{first,last,invalid}.Schema.validate` separates an early
hit, a late hit, and a miss. Inputs and enum domains are created outside
measurement. These probes use the same validity/error-output preflight as the
resource corpus, but do not register separate output benchmarks.

- **`construct.<schema>.Schema.init`** — one construction case per schema, not per instance
- **`validate.<schema>[.<validity>].Schema.validate`** — one validation per measured iteration, using a warmed schema
- **`output.<schema>[.<validity>].<level>`** — validation plus Flag, Basic, Detailed, or Verbose rendering; not rendering a cached result

The original valid Poll, OpenAPI fragment, and meta-schema cases retain their
names. New invalid cases use `.invalid`; the three new focused schemas explicitly
use `.valid` and `.invalid`.

| Schema | Valid workload | Invalid workload |
|--------|----------------|------------------|
| `poll` | Application object with nested options, settings, and category alternatives | Numeric bounds, empty option text, and an invalid category payload |
| `openapi-fragment` | Paths, operations, responses, and recursive component schema references | Version pattern, parameter enum, missing response description, and invalid component type |
| `draft2020-12-schema` | Full meta-schema validated against itself | Nested invalid keyword values and duplicate `required` entries |
| `regex-heavy` | 12 properties matched against four `patternProperties` expressions and their value patterns | Four malformed values spread across the patterns |
| `reference-heavy` | Six tree nodes with repeated local `$ref` resolution over three levels | Invalid child identifier and grandchild label |
| `combinator-heavy` | `allOf`, two successful `anyOf` branches, and exactly-one-match choices | Failed `anyOf`, both zero/multiple-match `oneOf`, and `allOf` label failures |

The combinator's `unevaluatedProperties: false` requires annotations from **both**
successful `anyOf` branches. It deliberately guards against treating naive
short-circuiting as a semantics-preserving optimization. The regex keywords
already compile patterns at schema construction time; these cases measure
matching and traversal, not a presumed missing regex cache.

All instance file I/O and parsing, expected-validity checks, and error-output
checks happen before measurement. Every invalid fixture declares expected leaf
errors by keyword and instance JSON Pointer. Preflight checks those errors in
the raw result and verifies their locations and nonempty messages survive Basic,
Detailed, and Verbose output, while Flag must equal the expected validity.
Each instance has its own schema warmed by these checks; no result is reused
inside measured closures. These preconditions run in the selected case's
**unmeasured setup**, before warmup and measurement, so a broken fixture fails
rather than recording misleading numbers. Discovery loads resources and lists
cases but does not validate instances; run the suite, not only `benchmark list`,
to exercise correctness. The runner launches a process per case, so validating
every large instance during every registration would multiply setup cost
unnecessarily.

Resource-schema construction starts from already-parsed JSON. The meta-schema
construction case intentionally retains `Dialect.draft2020_12.loadMetaSchema()`,
including that API's bundled-resource loading and complete remote-schema context;
it is not replaced with a partial standalone fixture. Meta-schema validation
uses that same complete context, including remote `$ref` and `$dynamicRef`.

Run all workload preflights and release measurements without fetching an external
corpus:

```bash
cd Benchmarks
swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark \
  --target JSONSchemaBenchmarks --no-progress
```

This is workload coverage for [#164](https://github.com/ajevans99/swift-json-schema/issues/164),
not evidence of an optimization. The following remain future issue work, **not
merge prerequisites for the benchmark-corpus change**:

- [ ] Profile at least two validation hot paths with Instruments and record findings.
- [ ] Implement a measured, correctness-preserving optimization exceeding 10% on a representative case.
- [ ] Publish repeated, same-environment before/after measurements and correctness results.

### Validation optimization experiments

The first pass experiments only with schema validation; OrderedJSON parsing and
JSON equality/hashing implementations are unchanged.

| Idea | Isolated result | Decision |
|------|-----------------|----------|
| Reuse ordered annotation storage when the destination is empty, rather than inserting every entry again | Valid meta-schema allocations: 26,627 → 26,075; Poll: 3,698 → 3,648; OpenAPI fragment: 4,121 → 4,059. Timing changes were small. | Keep the allocation reduction. Copy-on-write retains independent mutation and traversal order. |
| Replace the temporary `additionalProperties` union with two membership checks | Regex workloads saved 5 allocations; validation medians varied from about -2% to +2% across the corpus. | Revert: no convincing overall timing improvement. |
| Index large enum domains once, retaining the original array for diagnostics and an early-first-value check | 128-value late hit: 12.06 → 7.52 µs; miss: 31.79 → 28.64 µs. Small enums were effectively unchanged. | Keep for repeated validation; domains below 32 values stay linear. |

The enum index has a deliberate tradeoff: in the isolated experiment construction
rose from 12.10 to 44.74 µs (43 → 172 allocations), and a non-first lookup adds one
allocation with the current JSONValue string hash. Roughly eight late-hit
validations amortize construction in this particular 128-string workload.
The cutoff of 32 is a conservative heuristic, not a measured universal crossover.
One-shot schemas, large composite values, and other enum distributions may
behave differently; these results do not imply a universal validation speedup.

Measurements use Swift 6.3.3, Linux x86_64, a four-vCPU runner, the committed
dependency locks, release optimization, jemalloc 5.3.0, and
`SWIFT_DETERMINISTIC_HASHING=1`. Timing and allocations are measured separately.
There are no concurrent test/build jobs during measurements. The suite runs
2 warmups and up to 500 iterations / 1 second per case, without batching.
Only the **74 offline cases** are included; downloaded production schemas are
not part of this experiment.

Final combined-candidate measurements (µs/operation; each triple is runs 1/2/3):

| Case | Before p50 | After p50 | Before p90 | After p90 |
|------|------------|-----------|------------|-----------|
| enum-128, last | 12.06 / 12.22 / 12.34 | 7.53 / 7.55 / 7.55 | 12.18 / 12.30 / 12.42 | 7.59 / 7.63 / 7.63 |
| enum-128, invalid | 31.79 / 31.31 / 31.54 | 28.67 / 28.41 / 28.59 | 32.27 / 32.37 / 32.11 | 29.25 / 29.01 / 29.01 |
| enum-128, first | 7.19 / 7.36 / 7.18 | 7.32 / 7.33 / 7.25 | 7.25 / 7.43 / 7.25 | 7.38 / 7.39 / 7.32 |
| enum-8, last | 7.43 / 7.49 / 7.51 | 7.47 / 7.62 / 7.50 | 7.51 / 7.59 / 7.63 | 7.54 / 7.67 / 7.55 |
| construct enum-128 | 12.10 / 12.08 / 12.18 | 44.03 / 44.03 / 44.09 | 12.22 / 12.18 / 12.29 | 44.64 / 44.77 / 66.56 |
| validate Poll | 1286.14 / 1299.45 / 1292.29 | 1289.21 / 1291.26 / 1289.21 | 1308.67 / 1325.06 / 1317.89 | 1318.91 / 2111.49 / 1319.93 |
| validate meta-schema | 10960.90 / 10911.74 / 10969.09 | 10928.13 / 10985.47 / 10985.47 | 11042.82 / 11051.01 / 11059.20 | 11026.43 / 11083.77 / 11149.31 |

Taking the median of the three p50s gives **38.3% less time** for the large-enum
late hit and **9.3% less** for its miss. The first hit is **1.8% slower**;
construction is **263.8% slower**. Across every non-enum case, median-of-p50
changes are -0.4% to +1.5% for validation, -0.3% to +0.9% for construction,
and -0.4% to +1.5% for validation-plus-output. These small changes are not
evidence of a broad latency improvement. Tail noise is visible, notably Poll's
second-run p90; it is not discarded. The separate combined allocation run
reproduces the isolated annotation savings and enum overhead above.

Correctness checks: all **706 Swift tests / 104 suites**, **25 benchmark-script
tests**, changed-file Swift formatting, and all 74 benchmark preflights passed.
The full Swift run used a temporary stdlib-only Python virtual environment:
the runner's preinstalled `jsonschema` package otherwise triggered an optional
`referencing` import failure in the fixture helper. No package locks, fixtures,
or test expectations were changed to bypass that environment failure.

The baseline is `273fad3` (benchmark probes/tests only), and the retained source
candidate is `85c5953`. Each idea was applied independently to the baseline;
the final candidate combines annotation reuse and enum indexing. To reproduce
from the benchmark package directory at each revision:

```bash
export SWIFT_DETERMINISTIC_HASHING=1
for run in 1 2 3; do
  swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark \
    baseline update before-time-$run --target JSONSchemaBenchmarks \
    --metric wallClock --no-progress
done
swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark \
  baseline update before-alloc --target JSONSchemaBenchmarks \
  --metric mallocCountTotal --no-progress
```

Use `after-*` names for the candidate. For isolated validation probes, add
`--filter 'validate.*'`; use `--filter '.*enum.*'` to include enum construction.
Filters match whole names, so a prefix-only expression can silently select no
cases. Check the resulting case inventory, not just the command's exit status.

The eight new enum cases were intentionally merged without invented CI
thresholds. Under the previous coverage gate, those missing files silently
disabled allocation enforcement for every later run; see
[Unenforced period after #202](#unenforced-period-after-202). Local
measurements must not be copied into the committed Linux thresholds.

### Parser, serializer, and validation speedups

Profiling (`sample`) of the existing suites showed where time actually went, and
each change below targets one measured hotspot without changing behavior.

| Area | Hotspot | Change |
|------|---------|--------|
| Parsing | 88% of Twitter parse time was spent building each string from a `[Unicode.Scalar]` array | Strings made only of well-formed UTF-8 without escapes are copied from the input in one step. Anything else continues in a byte buffer, still using the same decoder, so overlong-sequence leniency, error messages, and byte offsets are unchanged. |
| Parsing | Objects rehashed as they grew; arrays reallocated as elements arrived | Children are collected on shared value/key stacks and each container is built once at its final size. Short arrays use literals. Object members are inserted with a single hash. |
| Serialization | Output was appended to a `String` scalar by scalar | Output is written as UTF-8 bytes, copying runs that need no escaping. Compact and pretty formats are byte-identical. |
| `JSONValue` | String `==`/`hash` went through `unicodeScalars` and a scalar array | Compared and hashed by UTF-8 bytes. UTF-8 is a one-to-one encoding of the scalar sequence, so equality keeps its scalar-exact semantics (`"ä"` is still not `"a\u{308}"`). |
| Validation | 30–50% of time rebuilt absolute-location `URL`s through `URLComponents` | Locations are memoized per schema object, and shared by keywords with the same base URI. |
| Validation | Keyword dispatch did up to ten protocol casts per keyword per validation | Dispatch is classified once per schema object (`KeywordPlan`). |
| Validation | Registry reads copied the whole registry; writes copied every dictionary | Reads borrow the registry and writes mutate it in place, behind one `Sendable` lock primitive (`OSAllocatedUnfairLock`, or `Mutex` off Darwin) that needs no `@unchecked`. Per-schema caches are `Sendable` value types over the same primitive. |
| Validation | `$ref` allocated a `Context` per evaluation; `$dynamicRef` recompiled its target per evaluation | Non-escaping references use the borrowed target; dynamic targets are compiled once per anchor and cached in the registry. |
| Validation | Every ancestor re-hashed every descendant annotation key (URL and pointer), and every result copied all annotations | Keys are hashed once and shared as immutable objects, records live in a copy-on-write array so results share them, and aggregates update with a single lookup. |

Measured on an Apple M5 Max, macOS 27.3, Swift 6.4, release configuration,
jemalloc, and `SWIFT_DETERMINISTIC_HASHING=1`, from this directory, with one
wall-clock-only run per revision (`before-time-1` at `6c976ca`,
`after-time-1` at the final revision):

```bash
export SWIFT_DETERMINISTIC_HASHING=1 JSONSCHEMA_BENCHMARK_CORPUS=required
for target in OrderedJSONBenchmarks JSONSchemaBenchmarks; do
  swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark \
    baseline update after-time-1 --target "$target" --metric wallClock --no-progress
done
```

| Case (p50) | Before | After | Change |
|------------|-------:|------:|-------:|
| parse Twitter | 20.7 ms | 1.51 ms | -92.7% |
| parse CITM | 19.8 ms | 2.60 ms | -86.8% |
| parse Canada | 11.1 ms | 8.21 ms | -26.0% |
| parse users-array | 1.30 ms | 90 µs | -93.1% |
| serialize Canada | 4.05 ms | 1.59 ms | -60.7% |
| serialize CITM | 4.68 ms | 0.77 ms | -83.5% |
| serialize Twitter | 4.90 ms | 0.60 ms | -87.8% |
| round-trip Twitter | 45.7 ms | 3.69 ms | -91.9% |
| validate Poll | 348 µs | 50 µs | -85.6% |
| validate OpenAPI fragment | 404 µs | 56 µs | -86.1% |
| validate draft 2020-12 meta-schema | 6.03 ms | 0.68 ms | -88.7% |
| validate OpenAPI 3.1 (100 operations), valid | 55.0 ms | 9.88 ms | -82.0% |
| validate Overlay 1.0 (100 actions), valid | 3.39 ms | 0.71 ms | -79.1% |
| validate combinator-heavy, valid | 84 µs | 17 µs | -79.8% |
| validate reference-heavy, valid | 247 µs | 39 µs | -84.2% |
| construct Poll | 308 µs | 145 µs | -52.9% |
| construct OpenAPI 3.1 | 3.06 ms | 1.40 ms | -54.1% |

Across all cases the median change is **-72.1%** for JSONSchema (104 cases).
For OrderedJSON, the 24 parse, serialize, and round-trip cases of the new
implementation have a median of **-85.5%**. The target also times 40 unchanged
`JSONDecoder`, `JSONEncoder`, and `JSONSerialization` controls: their median
moved -1.1%, but individual controls ranged from -11% to +31%
(`JSONEncoder` is the noisiest), which is the noise to expect from a single run.
The OrderedJSON-native cases improved by 12% to 93%, with one exception:
serializing the 8-byte `small` document went from 83 ns to 125 ns, because the
output is now built in a heap-allocated byte buffer instead of a small string.
Canada improves least because its time is mostly spent allocating and freeing a
`String` for each of its 111,126 number tokens.

Allocation counts were captured separately (`--metric mallocCountTotal`),
because enabling the allocation metric also inflates the timing of tiny,
allocation-heavy cases. Against the original sources on the same machine:

- JSONSchema (104 cases): median **-73.3%**. Construction is down 17% to 78%,
  validation 58% to 100% (the enum first/last-match cases no longer allocate),
  and output formats 51% to 89%. No case allocates more.
- OrderedJSON-native parse and round-trip: down 25% to 99%, and serialize down
  20% to 44%. Three cases rise by less than the existing tolerance:
  `parse.deep-array` and `roundtrip.deep-array` by one allocation each
  (57 → 58 and 119 → 120) and `serialize.small` from 0 to 2.

The committed Linux thresholds in `Baselines/` are unchanged: they are
allocation ceilings, `Scripts/check-thresholds.sh` accepts deviations that are
all improvements, and local macOS measurements must not be copied into them. The
thresholds are now looser than the code requires; a `workflow_dispatch` run with
`refresh_baselines` produces a same-runner artifact that tightens them.

Correctness checks: all 843 Swift tests pass, also under ThreadSanitizer. Parser and serializer changes
were additionally checked against the previous implementations with temporary
differential fuzzing (not committed): about one million random byte sequences
and structures for the parser, requiring the same values, error messages, and
byte offsets, and 60,000 random values for the serializer across five option
sets plus the real corpora, requiring byte-identical output. New unit tests
cover the string fast path and its error offsets, lenient overlong sequences,
and `JSONValue` string equality and hashing.

### Compiled evaluation, typed parsing, and threads

After the speedups above, profiles showed three kinds of waste: describing errors and
annotations that nobody reads, doing the same work for every validation or value again, and
threads waiting for each other's reference counts and locks. Results, messages, and their order
are unchanged, apart from [three fixes](#trade-offs).

| Area | Hotspot | Change |
|------|---------|--------|
| Validation | Every error, annotation, and location was built during the evaluation | An evaluation only finds out about the outcome and stops once that is settled. If someone reads the errors or annotations, the instance is evaluated once more and everything is recorded. |
| Validation | `$defs` and reference targets were compiled several times | Documents are compiled once. References are parts of the compiled document, and [connected](../ReferenceResolver.md#connected-references) with their target where that can't depend on the evaluation. |
| Validation | Swift's `Regex` took most of the time of schemas with patterns | Patterns that only use common syntax run on a linear-time automaton, or a bit-parallel one if they are short. All others still use `Regex`. |
| Validation | Threads with the same schema were slower together than one of them alone | Evaluations don't retain any part of a schema and share what they find out about references. |
| Output formats | Every error and annotation was made first, although most parts of them don't appear in the output | Outputs are rendered from what the evaluation recorded. Objects with the same members share their names. |
| Formats | Built-in validators split strings and used Foundation | They read the UTF-8 bytes once. |
| Metaschema | Every check of a schema compiled the metaschema | It's compiled the first time and shared. |
| JSON text | Number tokens and repeated keys needed an allocation each | Tokens of up to 32 characters are stored inline, objects with the same keys share them, and text is scanned eight bytes at a time. |
| Typed parsing | Every value compiled the definition of its type and evaluated all of it | Definitions are remembered. Only the schemas that a composition or reference asks for are evaluated. |
| Typed parsing | Unspecialized generic code looked up its types for every value, through a table that all threads share | Components return outputs directly instead of wrapped in a generic enumeration, and know the types that they need from the start. |
| Conversions | Every date and time created a formatter, and every time also a calendar | The usual notation is read directly, unless the platform's formatters are new ones, which take less time but get to slightly different results. Everything else still goes through a formatter. There is one calendar. |
| Key strategies | Snake case and kebab case looked up each character of a key by its offset | They go through a key once, on its UTF-8 if it's ASCII. |

Measured on an Apple M5 Max, macOS 27.3, Swift 6.4, with the commands from the previous section,
one run per revision (`e4689bc` and the last source change of this one). The Foundation-only
controls moved by a median of 0.5%, but individually by -9% to +9%.

| Case (p50) | Before | After | Change |
|------------|-------:|------:|-------:|
| parse Twitter | 1.54 ms | 0.66 ms | -56.9% |
| parse CITM | 2.71 ms | 1.28 ms | -52.9% |
| parse Canada | 8.91 ms | 2.89 ms | -67.6% |
| parse users-array | 93 µs | 53 µs | -43.0% |
| serialize Twitter | 611 µs | 272 µs | -55.5% |
| serialize Canada | 1.46 ms | 0.86 ms | -41.2% |
| validate Poll | 58 µs | 417 ns | -99.3% |
| validate Poll, invalid | 61 µs | 125 ns | -99.8% |
| validate regex-heavy, valid | 33 µs | 542 ns | -98.4% |
| validate reference-heavy, valid | 43 µs | 541 ns | -98.7% |
| validate draft 2020-12 meta-schema | 733 µs | 4.58 µs | -99.4% |
| validate OpenAPI 3.1 (100 operations), valid | 12.1 ms | 87 µs | -99.3% |
| validate OpenAPI 3.1 (100 operations), many errors | 12.0 ms | 1.83 µs | -99.98% |
| validate Overlay 1.0 (100 actions), valid | 1.06 ms | 9.34 µs | -99.1% |
| Poll with Basic output | 119 µs | 7.42 µs | -93.8% |
| Poll with Basic output, invalid | 102 µs | 8.17 µs | -92.0% |
| OpenAPI 3.1 (100 operations) with Verbose output, many errors | 20.8 ms | 695 µs | -96.7% |
| construct Poll | 143 µs | 25 µs | -82.5% |
| construct regex-heavy | 129 µs | 7.17 µs | -94.4% |
| construct OpenAPI 3.1 | 1.29 ms | 22 µs | -98.3% |

Medians across the suite are -99.3% for validation, -95% for validation with output, -84% for
construction, and -41% to -44% for OrderedJSON. None of these cases takes longer. The cases with
`JSONDecoder` and `JSONEncoder` stay the same, because Foundation takes almost all of their time.
Allocations drop from thousands to at most 4 per validation. They rise from 0 to 1 for the four enum
cases with a match, because each result now keeps the schema and the instance, and by 14% for
encoding Canada with `JSONEncoder`, which needs a string for each long number that isn't stored as
one anymore.

#### What the suite doesn't show

All cases use one thread and draft 2020-12, and none of them parse into Swift types, check a schema
against the metaschema, or use a schema only once. A temporary harness (not committed) covered
these. The last column is for six threads, each with its own copies of the values and types:

| Workload | Before | After | Throughput, 6 threads |
|----------|-------:|------:|----------------------:|
| validate Poll, valid | 49 µs | 0.33 µs | 152× |
| validate OpenAPI 3.1 (100 operations), valid | 9.9 ms | 80 µs | 282× |
| Poll with Basic output, valid | 110 µs | 6.8 µs | 7× |
| create the OpenAPI 3.1 schema and validate once | 4.5 ms | 104 µs | |
| check Poll's schema against the metaschema | 3.2 ms | 13 µs | 286× |
| validate Poll in draft 7, valid | 49 µs | 0.34 µs | |
| check Poll's schema in draft 7 against the metaschema | 1.2 ms | 2.9 µs | |
| check an RFC 3339 date-time | 5.0 µs | 16 ns | |
| parse the arguments of a small tool call | 48 µs | 0.23 µs | 182× |
| parse 100 users | 4.5 ms | 38 µs | 112× |
| parse a recursive type, 31 nodes | 883 µs | 20 µs | 46× |
| parse 20 enumerations with payloads | 1.05 ms | 20 µs | 51× |
| parse a type with a UUID, a date-time, and a URL | 235 µs | 0.84 µs | 578× |
| parse a type with a date and a time | 301 µs | 0.48 µs | 673× |
| create the schema of the Poll type and parse a text with it | 702 µs | 26 µs | |

So a change that slows any of these down, or that makes threads share something new, doesn't fail
CI. Measure them on their own. Two things to look for in a profile are `swift_retain` and
`swift_release` on objects that belong to a schema, and `swift_getGenericMetadata`, which costs
about 40 ns and gets slower the more threads call it. Outputs gain the least from more threads,
because they contain strings that belong to the schema.

#### Tried and reverted

| Idea | Result |
|------|--------|
| Create objects without checking their keys for duplicates again | `OrderedCollections` builds the hash table either way. |
| Create the strings of a JSON text in another way | `String(decoding:as:)` already is the fastest. |
| Hash only a part of a definition to find it in the cache | Hashing all of it takes about 1% of the time. |
| Expand a stored tuple of properties through a pointer | Still copies the tuple. Keeping each property in an object doesn't. |
| Find special cases with a cast to a protocol | A cast takes longer than most of what it would save. Comparing types is almost free. |
| Always stop at the first failure | Up to three times as fast for invalid schemas checked against the metaschema. But skipped references could load documents, so [later results could change](../ReferenceResolver.md#evaluations-that-change-the-context). |
| Copy the strings of locations for each output, so that threads don't share them | Twice the throughput of six threads for long outputs, but up to a third slower for short ones. |

Two ideas remain. Writing the outputs of properties straight into their tuple needs an unsafe layout
for less than 10%. Splitting the reference count of a schema by thread would help threads that do
nothing but validate tiny values, which get to about 8 million per second in total now, but it would
make creating every schema slower.

#### Trade-offs

- A result keeps its schema and instance in memory until it's gone, and reading its errors or
  annotations for the first time evaluates the instance again. With custom format validators,
  everything is recorded right away.
- Up to 64 compiled definitions of types and the compiled metaschema stay in memory.
- If a schema refers to other documents or has another `$id` inside, evaluations go on after a
  failure, so an invalid instance takes about as long as a valid one.
- `\w` now also matches a digit or underscore before a character outside of Latin-1, as documented.
  `Regex` doesn't with Unicode scalar semantics.
- Different documents with the same URL don't affect each other anymore if an evaluation gets to both.
  Before, `additionalProperties`, `items`, and `minContains` could go by what `properties`,
  `prefixItems`, and `contains` in the other document had found.
- If several references lead to the same `contains` and it matches other elements each time, its
  annotation lists each index once. Before, it could repeat them.
- Most allocation thresholds change, so the pull request has to
  [adopt a capture](#updating-thresholds) from its own CI run.

Correctness checks: all Swift tests pass on macOS, also under AddressSanitizer and ThreadSanitizer,
and on Linux with Swift 6.1, 6.3, and 6.4. In addition, temporary tools rendered everything that the
library returns with both revisions, for 245,292 validations (the JSON Schema test suite, its
schemas checked against the metaschema, and random schemas and instances), 24,000 JSON texts,
300,346 inputs around the size limits of data structures, 200,000 evaluations with custom format
validators, 700,000 sequences of evaluations that share a context, 2,400,000 sequences about
references to the same schemas in several ways and to anchors that share a name, and 200,000 typed
parses. Apart from the repeated indices of `contains`, the only differences were in 24 of the
700,000 sequences, where different documents have the same URL. There were none in smaller samples on
Linux and 32-bit WebAssembly. Format validators, patterns, equality, dates, and key strategies were
also compared with their previous implementations on random input.

These comparisons were with `b53ceaf`. After draft 7 support was merged, they were repeated with
`e4689bc`, although with 700,000 instead of 3,100,000 sequences. 600,000 other ones were about
draft 7, vocabularies, and contexts with schemas in both drafts, and another 200,000 typed parses
used draft 7. No other differences showed up.

### Real-world JSONSchema corpus

Two **unmodified production schemas**, published by the OpenAPI Initiative, are
downloaded from `OAI/spec.openapis.org` at immutable commit
`c6bdb19b420e5666495fdc8bd473f8ba610a7913`:

| Benchmark source | Published schema | Size | License |
|------------------|------------------|------|---------|
| `openapi-3.1` | [OpenAPI 3.1, iteration 2025-11-23](https://raw.githubusercontent.com/OAI/spec.openapis.org/c6bdb19b420e5666495fdc8bd473f8ba610a7913/oas/3.1/schema/2025-11-23) | 33,452 B | Apache-2.0 |
| `overlay-1.0` | [Overlay 1.0, iteration 2026-04-01](https://raw.githubusercontent.com/OAI/spec.openapis.org/c6bdb19b420e5666495fdc8bd473f8ba610a7913/overlay/1.0/schema/2026-04-01) | 1,869 B | Apache-2.0 |

Both natively declare draft 2020-12. These are published JSON artifacts, not
development YAML, archived schemas, converted dialects, or a Sourcemeta subset.
Every `$ref` and `$dynamicRef` is local to its root; the fetcher checks the entire
schema-valued reference graph and rejects missing documents, pointers, or anchors.
OpenAPI's four dynamic references to local `#meta` are retained. `$schema` and
`jsonSchemaDialect.default` are not external instance-validation dependencies.
The loader supplies canonical `$id` URLs and a deterministic in-memory context;
there is no network lookup during construction or validation.

The small committed [manifest](./JSONSchemaBenchmarks/Resources/real-world-manifest.json)
pins every root and license artifact by immutable URL and SHA-256. It also records
attribution: **OpenAPI Specification, OpenAPI Initiative; Copyright The Linux
Foundation** (from the originating OpenAPI license at commit
`6c6c327036987ad18352478b5eba54be10e4865f`), and **Overlay Specification, OpenAPI
Initiative**. The publication repository's Apache-2.0 text is retained alongside
the originating OpenAPI license. Overlay's upstream license has a template
copyright placeholder; no specific holder or year is invented. The files remain
byte-for-byte unchanged, with license/attribution preserved in the resource bundle.

`fetch_schema_corpus.py` stages all four assets and publishes the directory only
after every checksum, JSON document, dialect, absolute HTTPS root `$id`, and
reference passes validation.
On failure it leaves the previous cache untouched, not a partially new corpus.
Valid cached bytes are reused without network requests; corrupt cached bytes are
explicitly reported and replaced only by a verified download. To verify a cache
without network access:

```bash
python3 Benchmarks/Scripts/fetch_schema_corpus.py --offline
```

Absent downloads are optional for local runs; a partially present bundle is
always an error. `JSONSCHEMA_BENCHMARK_CORPUS=required` makes wholly absent
downloads an error too. Fetch or verify **before building** so SwiftPM bundles
the right resources. CI requires this mode and additionally checks the exact
discovered inventory: package-benchmark can return a successful listing exit
code even when a benchmark process crashes, so exit status alone is insufficient.

#### Generated workloads and runtime bounds

[`RealWorldInstances.swift`](./JSONSchemaBenchmarks/RealWorldInstances.swift)
generates deterministic instances outside measurement. Nothing large is committed
or generated into resource files. The default **PR subset** uses sizes **10 and
100**; `JSONSCHEMA_BENCHMARK_SIZES=extended` also includes **1000**.

| Source | Size means | `invalid-early` | `invalid-late` / `invalid-many` |
|--------|------------|-----------------|--------------------------------|
| OpenAPI | N path entries, each with an operation, parameter, and response; N tag objects | Wrong `/openapi` version pattern, full paths retained | Last / every response `description` is an integer instead of a string |
| Overlay | N distinct, item-validated action objects | Wrong `/overlay` version pattern, full actions retained | Last / every action `target` is an integer instead of a string |

`valid` traverses the entire generated structure. Early/late refer to **error
location**, not a promised fail-fast implementation; large early-invalid instances
are always paired with equally sized valid and late-invalid cases. The many-error
case checks first/last concrete leaf locations and at least N raw and rendered
leaf errors. All variants check expected validity and all four output formats
outside measurement, even when only selected output formats are timed.

OpenAPI's selected official schema explicitly **does not validate embedded Schema
Objects beyond their object/boolean type**; growth is in paths/operations/tags,
not arbitrary Schema Object contents. Overlay's `update` payload is unconstrained;
it stays small while the validated actions array grows. Neither root contains
`minLength`; negatives use actual type/pattern assertions, never invented
constraints. JSON Schema validation does not execute Overlay actions or resolve
instance-data operation links, and is not complete normative-spec conformance.

Each source adds one construction benchmark, four validation variants per size,
Basic output for size-10 valid, Verbose for size-10 late-invalid, and Basic/Verbose
for many-error cases at every size. Names include source, size, and validity,
for example `validate.openapi-3.1.100.invalid-late.Schema.validate`.

This adds **30 cases** in the PR subset (**104 JSONSchema / 168 combined** with
the full OrderedJSON corpus), or **42 cases** extended (**116 / 180 combined**).
All prior 66 JSONSchema and 64 OrderedJSON names are preserved. New cases use
one warmup and at most 20 measured iterations or one second per case, whichever
is reached first; preflight and an individual long operation can exceed that
duration. Original case configurations are unchanged. Extended cases are opt-in,
not required PR threshold inventory.

The complete 108-case extended JSONSchema release smoke run took **138.42 s**
after syncing the concurrency fix in #195, on the development macOS ARM64 /
Apple Swift 6.4 machine with `SWIFT_DETERMINISTIC_HASHING=1`. This is one end-to-end
runtime observation (including build/setup), not an optimization comparison or a
promise about shared CI timing.

```bash
python3 Benchmarks/Scripts/fetch_schema_corpus.py
SWIFT_DETERMINISTIC_HASHING=1 JSONSCHEMA_BENCHMARK_CORPUS=required JSONSCHEMA_BENCHMARK_SIZES=extended \
  swift package --package-path Benchmarks --disable-automatic-resolution \
  --allow-writing-to-package-directory benchmark --target JSONSchemaBenchmarks --no-progress
```

## Corpus

The OrderedJSON suite uses five committed files that cover the workload space without requiring external downloads:

| File | Size | Shape |
|------|------|-------|
| `small.json` | 8 B | Smallest possible object. Measures fixed parser overhead, not throughput. |
| `wide-object.json` | 1.9 KB | 100 string-keyed scalar properties. Stresses object key handling. |
| `deep-array.json` | 0.1 KB | 50 levels of nested arrays. Stresses recursion / depth tracking. |
| `poll-instance.json` | 0.7 KB | A real-world `Poll`-shaped instance. Mixed types, modest nesting. |
| `users-array.json` | 26 KB | 100 user records with metadata. Large-ish wide+nested mix. |

CI also fetches three established, multi-megabyte reference files:

| File | Size | Shape |
|------|------|-------|
| `canada.json` | 2.2 MB | Deeply nested coordinate arrays. |
| `citm_catalog.json` | 1.7 MB | Wide, schema-like catalog data. |
| `twitter.json` | 0.6 MB | String-heavy nested objects. |

They are not vendored because they would inflate every clone. The fetch script
pins both the upstream commit and each file checksum.

The JSONSchema suite retains the Poll, OpenAPI fragment, and complete draft
2020-12 meta-schema, and adds three bounded synthetic schemas for regex,
reference, and combinator workloads. All six include valid and invalid inputs.
The new focused fixtures are authored in this repository and require no downloads.

For lossless-number changes, compare the number-heavy `canada` parse and roundtrip
workloads alongside schema construction and validation. Parsing retains raw number
tokens without normalization; validation exercises the exact numeric operations.
The `JSONDecoder` and `JSONEncoder` rows also use `JSONValue`, so they include its
numeric conversion costs rather than serving as unchanged Foundation-only controls.

## Adding a new case

1. Drop a `.json` file into [`OrderedJSONBenchmarks/Resources/`](./OrderedJSONBenchmarks/Resources/).
2. Add its name to the `committedNames` array in [`OrderedJSONBenchmarks.swift`](./OrderedJSONBenchmarks/OrderedJSONBenchmarks.swift) (under `Corpus.load`).
3. Re-run `swift package --disable-automatic-resolution --allow-writing-to-package-directory benchmark` from the `Benchmarks/` directory.

The corresponding parse/serialize/roundtrip benchmarks are generated automatically.

For JSONSchema, add a schema plus valid/invalid instance resources and register
them in `SchemaCorpus.load()`. Declare expected validity and meaningful leaf-error
locations for invalid instances. Keep schema construction separate from the
instance list, then run the full JSONSchema suite to exercise its preflight checks.

New benchmarks have no committed threshold, so the pull request's
**Package benchmarks** run fails with `missing` entries. Accept that run's
capture as described in [Updating thresholds](#updating-thresholds).

## Baselines and CI

### Enforcement

Committed p90 allocation thresholds live in [`Baselines/`](./Baselines/), one
`<target>.<benchmark>.p90.json` file per benchmark. The **Benchmarks** workflow
runs for every pull request into `main`, every push to `main`, and on manual
dispatch. It runs on `ubuntu-24.04` inside the `swift:6.3.3-noble` container with
the full reference corpus, and its **Package benchmarks** job:

1. discovers every benchmark and verifies the required PR-size corpus inventory.
   Listing failures and empty or unrecognised listings fail the job without
   capturing anything;
2. captures exact `mallocCountTotal` p90 counts once, with
   `thresholds update --metric mallocCountTotal`, into the ignored
   `CapturedThresholds/` directory;
3. writes a provenance `manifest.json` next to the capture;
4. requires every committed threshold to **equal** its measured count
   (`benchmark_thresholds.py compare`), and records the differences in
   `report.json`;
5. uploads the capture, manifest and report as the `benchmark-thresholds`
   artifact, also when the comparison fails; and
6. writes informational wall-clock / CPU / malloc tables for both suites to the
   job summary.

Discovery, capture and the report all disable automatic dependency resolution.

The comparison is exact in both directions. Any of these differences fails the
job, and the job summary lists each one with exact counts, delta and ratio:

| Status | Meaning |
|:-------|:--------|
| regression | The measured count is higher than the committed threshold. |
| missing | A discovered benchmark has no committed threshold. |
| orphaned | A committed threshold has no discovered benchmark. |
| stale | The measured count is lower. The improvement must be committed so the gate tightens. |

A missing threshold never disables the rest of the check: every benchmark that
has a committed file is still compared.

Exact equality relies on allocation counts being deterministic on the pinned
runner. Across 17 hosted captures between 2026-11-04 and 2026-12-23, every
pair of consecutive runs whose changes did not touch benchmarked code (six
pairs) produced byte-identical counts for all 168 benchmarks. The first
capture adopted under this gate also matched a six-week-older capture of the
same library code byte for byte, across a runner image update. Capture and
enforcement both select **only `mallocCountTotal`**, because collecting
clock/CPU metrics also allocates. If a benchmark ever proves
non-deterministic, fix the workload rather than adding tolerance.

CI sets `SWIFT_DETERMINISTIC_HASHING=1` for the whole job.
Random hash seeds change Foundation dictionary traversal and therefore the
comparison/allocation work of `.sortedKeys`, even for identical source bytes.
Fixed hashing makes that workload repeatable; it does not change library
defaults or establish performance across arbitrary hash seeds. Set the same
environment variable when reproducing allocation counts locally.

Wall-clock and CPU values are informational on the shared GitHub-hosted runner.
Calibration runs of the same commit varied far beyond a 10% timing tolerance,
so a static timing gate would be flaky. Use the reported tables to spot trends,
and reproduce suspected timing regressions on a dedicated machine with the
local comparison workflow above. The `regressionThresholds` declared in the
benchmark targets apply only to local `baseline compare` and `baseline check`
commands; CI does not use them.

The PR corpus has 168 benchmarks: 64 OrderedJSON, 74 JSONSchema workload
cases (including the 8 enum cases) and 30 downloaded-schema cases. The
workflow asserts Swift 6.3.3; the container pins the toolchain independently
of hosted-runner image updates. Pull requests that target an intermediate
stack branch don't trigger the workflow; dispatch it on that branch to get a
capture.

### Pull request comment

When a pull request's run differs from the committed thresholds, the
**Benchmark PR tools** workflow ([`benchmark-pr.yml`](../.github/workflows/benchmark-pr.yml))
posts one comment on the pull request. It summarises each kind of difference
with its largest change, lists every difference in a collapsible table, and
shows how to accept them. Later runs update the same comment, so it shows ✅
once the thresholds match. A pull request whose runs always match never gets
a comment.

### Updating thresholds

Thresholds change in the same pull request as the code that changes
allocations. When **Package benchmarks** fails and every difference is
intended, add the **`accept-benchmarks`** label to the pull request. The
**Benchmark PR tools** workflow then:

1. waits for the Benchmarks run on the pull request's latest commit to finish,
   if it hasn't yet;
2. adopts that run's capture with the same checks as `adopt` below, and commits
   only `Benchmarks/Baselines` to the pull request branch as
   `github-actions[bot]`, listing every changed count in the commit message;
3. pushes with the repository's `PAT` secret, so **Package benchmarks** runs
   again on the new commit; and
4. removes the label, so each acceptance is a separate, visible step.

If the branch moved after the run, it waits for the new commit's run instead.
If the capture can't be adopted or the push fails, it explains why in a
comment and removes the label. The label only works for branches in this
repository; for pull requests from forks, adopt locally.

To adopt locally instead:

1. Wait for the run on the pull request's latest commit to finish.
2. With that commit checked out and no newer local commits, run from the
   repository root:

   ```bash
   python3 Benchmarks/Scripts/benchmark_thresholds.py adopt
   ```

3. Commit the `Benchmarks/Baselines` changes and push. The next run must pass.

`adopt` finds the latest Benchmarks run for `HEAD` (or the run passed with
`--run <id>`) and downloads its `benchmark-thresholds` artifact with `gh`. It
refuses the artifact unless the manifest names this repository's
`benchmarks.yml` workflow, `head_sha` equals `HEAD`, and the capture is
complete, allocation-only, deterministic-hashing, PR-size and built with the
pinned Swift version. It then makes `Baselines/` exactly equal to the capture:
changed and new files are copied byte for byte and orphaned files are deleted.

Do not edit counts by hand or copy local (for example macOS) measurements. The
next CI run would fail, because the gate compares both directions against the
runner.

Accepted regressions go through the same flow, so they appear in the pull
request diff. Explain each one in the pull request, as for the correctness
costs recorded below. Improvements must be adopted too; otherwise the old
ceiling stays loose enough to hide a later regression.

Pull-request runs measure GitHub's merge of the PR into `main`, and the
required check doesn't make branches update before merging. If two PRs that
both change allocations merge one after the other, `main` can fail afterwards.
When the gate fails on `main` with allocation differences, **Benchmark PR
tools** force-pushes that run's capture to the `benchmarks/adopt-main` branch
and opens (or updates) a pull request for it. A run whose commit is no longer
the tip of `main` is skipped, because the newer commit's run decides whether a
fix is still needed. Review and merge the pull request like any other threshold
change; if its own run fails because `main` moved again, add
the `accept-benchmarks` label.

The comment and label jobs use the default branch's copy of
[`benchmark_pr.py`](./Scripts/benchmark_pr.py). They read the run's artifact
as data, validate it, and never build or run pull request code. The `PAT`
secret needs permission to push branches and, for the `main` fix, to open pull
requests.

Run the offline gate, adoption, pull request tool, workflow and corpus tests
from the repository root:

```bash
python3 Benchmarks/Scripts/test_benchmark_thresholds.py
python3 Benchmarks/Scripts/test_benchmark_pr.py
python3 Benchmarks/Scripts/test_schema_corpus.py
```

### Threshold history

#### Parser, serialization and validation performance (#238)

[#238](https://github.com/ajevans99/swift-json-schema/pull/238) merged right
after the exact gate, using a passing result from the old one-sided gate, so
`main` failed at `e39e5d4`. The fix adopted
[run 51547702568](https://github.com/ajevans99/swift-json-schema/actions/runs/51547702568)
from that `main` push unmodified: 128 thresholds updated, 40 unchanged. Its 168
counts are byte-identical to #238's last pre-merge capture
([run 51462084623](https://github.com/ajevans99/swift-json-schema/actions/runs/51462084623)).

- 104 JSONSchema thresholds dropped, to a median 0.247× of the previous count.
- 21 OrderedJSON thresholds dropped, to a median 0.556×.
- 3 OrderedJSON thresholds rose and are accepted:
  - `parse.deep-array.OrderedJSON`: 57 → 58.
  - `roundtrip.deep-array.OrderedJSON`: 119 → 120.
  - `serialize.small.OrderedJSON`: 0 → 2.

#### Re-enabled exact gate

The first capture under the current gate, [run 51542379378](https://github.com/ajevans99/swift-json-schema/actions/runs/51542379378)
at `c725d473d67ef5864a84ba1dbf1c18c3d8cbe3a3`, was adopted unmodified with
`benchmark_thresholds.py adopt`. Its library sources are identical to `main`
`6c976ca`. The refresh updated 116 thresholds, added the 8 enum thresholds,
and left 44 unchanged. Of the updates, 25 are the regressions listed below.
The other 91 are improvements that had been left as stale ceilings; for
example, `construct.draft2020-12-schema` dropped from 6,501 to 1,254
allocations. All 168 files are byte-for-byte identical to the capture from
`main` [run 43309033059](https://github.com/ajevans99/swift-json-schema/actions/runs/43309033059)
six weeks earlier, despite a runner image update (`20261111.370.1` to
`20261129.29.1`).

#### Unenforced period after #202

[#202](https://github.com/ajevans99/swift-json-schema/pull/202) (merged
2026-11-04) added the eight enum cases without committed thresholds. The
previous coverage gate treated any missing file as incomplete coverage: it
generated a capture artifact instead of checking, and the job still passed.
Every later run, on `main` and on pull requests, skipped allocation enforcement
until the current gate replaced it.

During that period, 5 of the 10 merges changed allocation counts, with 330
increases and 10 decreases. Compared with the committed thresholds, `main` at
`6c976ca` had 25 JSONSchema regressions beyond the old 10% / 10-allocation
tolerance:

| Cases | Committed | Measured | First beyond tolerance |
|:------|----------:|---------:|:-----------------------|
| `output.draft2020-12-schema.{basic,detailed,verbose}` | 28,029 | 47,960 (1.71×) | [#227](https://github.com/ajevans99/swift-json-schema/pull/227) |
| `validate.draft2020-12-schema`, `output.draft2020-12-schema.flag` | 26,627 | 37,288 (1.40×) | #227 |
| `validate.draft2020-12-schema.invalid`, `output.draft2020-12-schema.invalid.flag` | 7,972 | 9,331 (1.17×) | #227 |
| `output.openapi-fragment.{basic,detailed,verbose}` | 5,568 | 6,365 (1.14×) | [#229](https://github.com/ajevans99/swift-json-schema/pull/229) |
| `construct.regex-heavy` | 657 | 741 (1.13×) | [#228](https://github.com/ajevans99/swift-json-schema/pull/228) |
| `output.draft2020-12-schema.invalid.{basic,detailed}` | 9,299 / 12,403 | 10,081 / 12,547 | #227 |
| `construct.{combinator-heavy,overlay-1.0,reference-heavy,openapi-fragment,poll}` | — | 1.02–1.05× | #227 |
| `construct.openapi-3.1` | 33,399 | 34,166 (1.02×) | [#223](https://github.com/ajevans99/swift-json-schema/pull/223) |
| Poll and openapi-fragment `validate`/`flag` cases (6) | — | 1.01–1.02× | #229 |

These came from correctness changes (remote-schema caching, Draft 2020-12
annotation conformance, reference ownership and keyword scope) and were never
reviewed as allocation changes. The first refresh under the current gate,
recorded above, accepts them as measured; it does not show that each cost is
necessary.

#### Reference caching and precomputed locations

PR #207 trades additional one-time schema construction allocations for lower
repeated validation costs. Eager absolute-location/resource URL construction and
per-reference cache storage increase seven construction cases; validation and
output cases improve. These are production-code changes, not container drift:
in a same-container Swift 6.3.3 ARM64 comparison, base `1514dd2` versus candidate
`81cfae3` measured Poll at 954 versus 3,255 allocations and regex-heavy at 460
versus 657, matching the x86_64 CI counts.

Only the following seven construction thresholds were adopted from
[capture run 36111201120](https://github.com/ajevans99/swift-json-schema/actions/runs/36111201120)
at `81cfae30592e626f078259645ad56093a6c9c534`, on the Ubuntu 24.04 x86_64
runner inside `swift:6.3.3-noble`, with deterministic hashing and malloc-only
measurement:

| Construction case | Previous p90 allocations | Captured p90 allocations |
|-------------------|-------------------------:|-------------------------:|
| combinator-heavy | 389 | 1,004 |
| openapi-3.1 | 8,422 | 33,399 |
| openapi-fragment | 948 | 3,258 |
| overlay-1.0 | 528 | 1,408 |
| poll | 954 | 3,255 |
| reference-heavy | 242 | 647 |
| regex-heavy | 460 | 657 |

The other 153 thresholds, including all validation/output thresholds and the
meta-schema construction threshold, remain unchanged. Relative and absolute
tolerances are unchanged. Construction-heavy consumers should account for this
tradeoff rather than interpreting the warmed-validation gains as universal.

#### Numeric representation changes

The lossless-number migration intentionally changes the numeric work in
`parse.*.JSONDecoder`, `serialize.*.JSONEncoder.sortedKeys`, and
`roundtrip.*.JSONDecoder.JSONEncoder.sortedKeys`. These cases use `JSONValue`,
not an unchanged Foundation-only model. Decimal-first decoding retains values
that the previous Int/Double representation rounded; encoding uses a Double
only if its round-trippable decimal spelling has the same mathematical value,
and otherwise requires an exact Decimal.

For example, the previous Canada path could emit `-65.61361699999998` for
`-65.613616999999977`. Keeping the latter value requires additional conversion
and Decimal-formatting work on Linux. The Foundation/JSONValue cohort is
explicitly rebaselined on the pinned CI runner for this precision change.
Native OrderedJSON, JSONSerialization, and JSONSchema thresholds are retained,
and the existing relative and absolute tolerances are unchanged.

The 24-case Foundation/JSONValue cohort comes from
[capture run 34735656501](https://github.com/ajevans99/swift-json-schema/actions/runs/34735656501)
at `f2f6f6a8a7263cd9fd1dd6a1926769ec77f50153`, on Ubuntu 24.04 x86_64
with Swift 6.3.3, deterministic hashing, and malloc-only measurement. Only these
artifact files were adopted; six were already identical to the previous baseline.
The other 136 baselines were not refreshed.

`Dialect.loadMetaSchema()` caches only immutable bundled JSON documents; it
still constructs an independent Schema and Context per call. Its benchmark
therefore continues to measure schema construction, without repeatedly reading
and parsing the same bundled documents.

#### Complete 160-file fixed-hash capture

These records predate the current gate. CI then enforced one-sided ceilings:
it accepted any improvement and tolerated regressions up to 10% or 10
allocations.

The complete 160-file fixed-hash set was captured in [Ubuntu run 34720180704](https://github.com/ajevans99/swift-json-schema/actions/runs/34720180704)
at checkout `18db13a0bfdfff529d8cdb25b67cee20bb552940` via an explicit
`workflow_dispatch` refresh, not a moving PR merge ref. That branch includes
main `15ab4569bf68b1c3a84a8ffdc008b100f5416ebf`; its production sources,
benchmark definitions, and dependency locks match the capture. The runner was `ubuntu-24.04`
(image `20260907.300.1`) with Swift 6.3.3, `x86_64-unknown-linux-gnu`.
The artifact is copied without adjusting counts. Its exact 64/96 inventory
matches discovery, and all 82 files shared with the preceding layer are
byte-for-byte identical to that layer's independent
[capture 34719883609](https://github.com/ajevans99/swift-json-schema/actions/runs/34719883609).
The other 78 cover the focused and downloaded-schema additions. All files contain only
`mallocCountTotal`, matching enforcement. No macOS or emulated timing results
are used as thresholds. Timing and throughput remain informational, and the
10% relative / 10-allocation absolute tolerances are unchanged.

The earlier random-hash capture was superseded after independent hosted
checks both passed and failed on equivalent production code. For example,
the Poll Foundation round trip varied from 619 to 643 allocations, exceeding
the unchanged 10-allocation limit. The fixed-hash capture reports 599 for
Poll, 597,532 for CITM, and 556,393 for Twitter; these are workload counts,
not parser optimization gains. The complete 160-file capture job finished in
5m59s; capture success must not be mistaken for a separate enforcement result.

This refresh also incorporates newer correctness fixes, not just capture
overhead changes. In particular, [#195](https://github.com/ajevans99/swift-json-schema/pull/195)
isolates concurrent schema evaluations with fresh dynamic-scope frames and
task-local scope state. That has a real allocation cost in meta-schema
validation/output workloads; the correctness fix is retained, not classified
as runner noise or a performance improvement. The refresh spans other source
changes too, so it does not isolate or quantify the cost of #195 alone.
