# Prepared validation before 1.0

The original #247 is closed and retained as a performance experiment, not the
merge candidate. Its timings combine many changes, including a change from keyword
structs to classes, pointer-based ownership, eager preparation, lazy reporting,
and parser and format optimizations. Preserve reproducible gains, not incidental
implementation choices.

## Stacked review boundaries

1. Reproducible flag, details, typed parsing, concurrent and retained-result
   workloads, with peak memory measured outside the process.
2. Immutable preparation of keyword order and linear key encoding; retain
   value-type keyword implementations.
3. Reusable `Validator.compile` API with an isolated per-validator registry.
   `isValid` is the boolean path; `validate` returns complete diagnostics.
   Neither requires an actor hop. Reference documents are explicit inputs,
   missing references remain deferred until reached, and no network I/O is
   implicit. Async preparation accepts an explicit Sendable resolver and
   awaits it outside evaluation; freezing the resource graph is the next step. Do not
   make every synchronous validation async solely to avoid a lock.
4. Conservative, checked value-type decision tree for self-contained keywords.
   Full diagnostics and unsupported schemas still use the existing evaluator.
   Subsequent layers reuse child plans from the existing compiled schema nodes
   rather than recursively parsing a second graph. Legacy Schema construction
   does not opt in to decision preparation. Measure retained memory and
   consolidate instruction/diagnostic execution before expanding coverage.
5. Unify decision and diagnostic execution in one owned immutable graph:
   numeric node IDs for references, value-type instruction enums/structs,
   per-call exclusively owned evaluation state, scope and annotation tracking,
   a diagnostic sink chosen before evaluation. No unmanaged references to
   graph nodes, no shared lazy result replay, no per-schema global retention.
   Use a mutable, non-Sendable builder during preparation; freeze once.
   Keep recursive/dynamic references, vocabulary selection and incomplete
   evaluation semantics covered by the official and differential suites.
6. Independently evaluate lossless OrderedJSON parsing/serialization, regex,
   format/date conversion, and typed builder parsing. Prefer scoped buffer
   ownership and ordinary Swift collections; require a measured win before
   retaining unsafe optimization. Avoid a global typed-definition cache
   until an ownership and eviction contract is demonstrated.

## Acceptance before release

- All applicable Swift CI, UTF-8/scalar and numeric precision suites;
  Draft 7 and Draft 2020-12 official suites and reference/dynamic scope tests.
- Differential detailed/verbose results, annotations and diagnostics against
  the previous engine, including missing references only when reached.
- Strict concurrency checks; sanitizer runs; same-engine value versus
  reference type A/B only if a class representation remains a candidate.
- On the same toolchain, repeated measurements of flag and detailed
  validation, concurrency at 1/6/32 workers, peak and retained memory;
  separately measure schema preparation, typed parse, and real Bracket
  diagnostic/annotation workloads. No blanket acceptance of allocation
  baseline changes. Use a pinned candidate dependency in Bracket and
  Swift MCP Toolkit for downstream compatibility, not a production repin.
- No merge of the stack until its individual PRs have been reviewed;
  any breaking changes should be intentional and documented before 1.0.

## Implementation direction after the representation experiment

The isolated same-engine experiment changes only concrete keyword declarations
from structs to final classes. Results are workload-dependent (see
`Benchmarks/Probe/KeywordRepresentation`); memory is similar and there is no
universal win. Keep structs and treat representation as an implementation
detail of the prepared graph, not an API promise.

The first convergence step shares prepared assertion instructions between
full keyword diagnostics and the decision path. The full path still owns
annotation processing, errors, ordering, and reference traversal. Do not
describe it as a single engine until applicators and references share the
same node graph and outcome transitions.

### Owned graph and evaluator contract

- Preparation owns the supplied documents, dialect/fallback and format hooks.
  No network fetches or discovery during evaluation. Explicit async retrieval
  is just acquisition of named documents before preparation.
- A resource catalog distinguishes **physical document identity** from
  retrieval/canonical aliases. Each resource carries its effective dialect,
  vocabulary, base URI, and root pointer. Resolve registry conflicts during
  preparation instead of depending on the order an instance encounters refs.
- Assign stable, bounded integer node IDs to resource-relative schema
  locations. The compiler and evaluator share instruction payloads rather
  than retaining duplicate keyword/decision trees. Initially use existing
  keyword payloads for diagnostics; replace each duplicated predicate and
  applicator deliberately, with parity tests before moving to the next.
- Static references hold the initial target node ID. A dynamic reference also
  holds its initial target and optional bookending dynamic-anchor identity.
  An unresolved target remains an explicit diagnostic instruction reached
  only when evaluated, not a reason to silently discard it or fetch it.
- Create fresh per-call evaluation state with an active reference stack keyed
  by node identity, instance location and effective dynamic-scope winner.
  This prevents both false cycles on productive recursion and history-dependent
  cycles across retrieval/canonical aliases. Prefer Swift's checked exclusive
  `inout` state; only introduce noncopyable storage if it materially improves
  ownership and performance. Never expose mutable graph state to a caller.
- A single execution operation yields valid, invalid, or incomplete. Boolean
  validation projects this outcome. The diagnostic mode records precise
  errors, annotations and locations in traversal order. Incomplete evaluations
  must stay incomplete through `not`, `anyOf`, `oneOf` and conditionals; a
  missing ordinary reference must retain its established diagnostic semantics.
  Branch short-circuiting is safe only when it cannot hide an operational
  failure, required annotation, or change dynamic scope.
- Do not replay evaluation when a result's diagnostics are read. A returned
  result should not retain the prepared validator or its configuration simply
  to compute errors later. The existing typed builder recorder may remain
  transitional until its branch-selection contract passes equivalent tests.

### Gates for moving more execution to the graph

1. Each instruction has paired decision/full/legacy differential tests
   (including malformed keyword shapes, exact numbers, scalar-exact keys and
   diagnostic locations). Unsupported shapes decline optimization, never give
   a misleading boolean.
2. Reference tests cover resource-level dialect changes, canonical/retrieval
   aliases, cold repeated validation and order independence, productive and
   nonproductive recursion, external documents, and dynamic anchor winners.
   Check absolute keyword locations relative to the resource, not the physical
   container's root.
3. Verify one cold compiled validator shared concurrently against an
   independently compiled serial oracle. Check detailed and rendered outputs,
   annotation order, and deterministic ownership release. Run Apple/Linux
   CI and sanitizers on the combined exact head.
4. Measure cold construction, reused decisions and full diagnostics, retained
   results and peak memory separately. Validate actual downstream editor and
   typed parser boundaries with local dependency overrides; do not repin
   consumers or accept allocation thresholds automatically.

Only after those gates do we recommend merging the relevant individual layers
and publishing a pre-1.0 release. The umbrella remains a CI target, not a merge
candidate.
