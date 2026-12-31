# Prepared validator diagnostic probe

This optional release executable compares complete diagnostics, boolean
decisions, and preparation plus the first flag evaluation without changing the
canonical package-benchmark allocation suite.

From the repository root:

```sh
SWIFT_DETERMINISTIC_HASHING=1 swift run \
  --package-path Benchmarks/ValidatorDiagnosticsProbe \
  -c release ValidatorDiagnosticsProbe \
  Benchmarks/JSONSchemaBenchmarks/Resources 500
```

Run the identical probe from detached checkouts of each revision, using the
same Swift toolchain, dependencies and fixture contents. For older revisions
that do not include the probe, copy only this probe directory into the checkout.
Build both binaries before measuring; alternate the execution order and use
an otherwise idle host. Separate CPU-pinned trials can reduce scheduling noise.

Each CSV row reports the median of five internal repeats for each operation:

- `diagnostic_ms`: complete validation of alternating valid/invalid instances.
- `flag_ms`: `isValid` for the same alternating inputs.
- `compile_and_one_flag_ms`: compile and perform one valid flag evaluation,
  repeated `max(10, iterations / 10)` times.
- `proof_checksum`: a deterministic aggregate of validity, annotations, and
  error counts to verify that the timed work ran. It is not a substitute for
  complete diagnostic and conformance tests.

All timing columns are aggregate milliseconds for one repeat, not time per
instance. Peak process RSS can be recorded independently, and warmed retained
heap should be measured separately from throughput.
