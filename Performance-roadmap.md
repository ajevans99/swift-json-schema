# Prepared validation before 1.0

The original #247 is retained as a performance experiment, not the merge
candidate. Its timings combine many changes, including a change from keyword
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
   implicit. Future async preparation may accept an explicit Sendable
   resolver, await it outside evaluation, and publish a frozen graph. Do not
   make every synchronous validation async solely to avoid a lock.
4. Conservative, checked value-type decision tree for self-contained keywords.
   Full diagnostics and unsupported schemas still use the existing evaluator.
   The next PR reuses child plans from the existing compiled schema nodes
   rather than recursively parsing a second graph. Legacy Schema construction
   does not opt in to decision preparation. Measure retained memory and
   consolidate instruction/diagnostic execution before expanding coverage.
5. Unify decision and diagnostic execution in one owned immutable graph:
   numeric node IDs for references, value-type instruction enums/structs,
   per-call noncopyable evaluation state, scope and annotation tracking,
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
