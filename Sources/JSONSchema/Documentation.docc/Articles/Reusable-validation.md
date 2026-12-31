# Prepare and reuse a validator

Separate schema preparation from evaluation. Share a prepared validator across
tasks, decide whether an instance is valid, and request diagnostics when needed.

## Compile a schema once

```swift
import JSONSchema

let validator = try Validator.compile(
  schemaText: #"{"type":"integer","minimum":9007199254740993}"#
)

let valid = try validator.isValid(instanceText: "9007199254740993")
let invalid = try validator.validate(instanceText: "9007199254740992")
```

The text overloads use the lossless `JSONValue.parse` parser, including
source object-member order and exact JSON number tokens. For already-parsed
values, prefer the unlabeled overloads and avoid parsing on every evaluation.

A Swift string literal passed to `isValid(_:)` or `validate(_:)` represents
a JSON **string value**. The label `instanceText:` deliberately means
**parse a JSON document**, even when that document is a scalar:

```swift
let integers = try Validator.compile(["type": "integer"])

integers.isValid("42")                         // false; a JSON string
try integers.isValid(instanceText: "42")      // true; a JSON number
try integers.isValid(instanceText: #""42""#)  // false; a JSON string
```

The raw compile overload accepts a `JSONValue` representing a schema object or
boolean. The optional `dialect` supplies fallback behavior when the root does not
declare a recognized `$schema`. The default is Draft 2020-12. The root's recognized
declaration still overrides the fallback. Use `baseURI` as the retrieval/base URI
for a document whose references need one; a schema's own applicable identifiers
still affect reference bases according to the dialect.

External documents are explicit `remoteSchemas` entries indexed by their absolute,
fragment-free resource URI. The document can have an applicable `$id` different
from that registration URI. Built-in and custom format assertions are enabled
only when corresponding validators are supplied in `formatValidators`.

## Decide or diagnose

`isValid(_:)` returns a boolean without requiring callers to construct
diagnostics. `validate(_:)` returns a ``ValidationResult``, including errors,
annotations and instance/schema locations. The two entry points share one
public validity contract; internal optimized paths are implementation details.

The complete diagnostic evaluator also has an immutable resource-snapshot
path. Reference-free schemas and certified reference graphs can compute errors,
annotations, and output without acquiring package-owned locks during validation.
This includes local JSON Pointer and named references, productive recursion,
nonprogressing loops, deferred local failures, and dynamic bookends and scope
within an admitted resource. Bounded reference graphs can also bind supplied
external documents and embedded resource identities with standard dialects,
including certified cross-resource dynamic scopes and URN/file resource
identifiers resolved from the supplied documents (not network or filesystem
retrieval). Trusted bundled dialect meta-schemas can also be prepared as
independent resource snapshots. Compilation, ordinary legacy contexts, and
uncertified graphs (including unresolved multi-resource targets and detached
relative identifiers that rebase) can still use synchronized preparation and
reference machinery.
This is a step toward a fully immutable compiled evaluator, not a guarantee
about locks used by the Swift runtime, Foundation, or application-provided format
validators.

Use the result when the distinction between an instance constraint mismatch
and an incomplete evaluation matters:

```swift
let result = validator.validate(["unexpected"])
if !result.isEvaluationComplete {
  // An operational failure prevented evaluation.
  print(result.evaluationErrors ?? [])
} else if !result.isValid {
  print(result.errors ?? [])
}
```

An operational failure, such as a reference loop that never advances to another
instance location, is not a constraint match. Both incomplete evaluation and
constraint mismatch return false from `isValid(_:)`. A successful compilation
does not guarantee that every possible future evaluation will be complete.

To attach diagnostics to a location in a larger document, pass an explicit
``JSONPointer`` to `validate(_:at:)`. Both value and text overloads support
this option and the `output:` convenience for rendering selected result levels.

```swift
let diagnostics = try validator.validate(
  instanceText: "0",
  at: "/payload/identifier",
  output: .basic
)
```

See <doc:Validation-output-formats> for the four standard output levels.

## Load external documents explicitly

For documents already in memory, pass the registry when compiling:

```swift
let validator = try Validator.compile(
  ["$ref": "https://example.test/identifier"],
  remoteSchemas: ["https://example.test/identifier": ["type": "integer"]]
)
```

When the application needs asynchronous document retrieval, provide the selected
resource URLs and the retrieval closure during preparation:

```swift
import Foundation

let url = URL(string: "https://example.test/identifier")!
let documents: [URL: JSONValue] = [url: ["type": "integer"]]
let validator = try await Validator.compile(
  schemaText: #"{"$ref":"https://example.test/identifier"}"#,
  retrieving: [url]
) { url in
  guard let document = documents[url] else { throw URLError(.fileDoesNotExist) }
  return document
}

validator.isValid(42) // synchronous
```

- The application selects the resource URLs and controls its retrieval policy.
  The library does not discover additional retrieval destinations.
- Retrieval normalizes each selected URL to its absolute, fragment-free resource
  URI; requests sharing the same resource key are deduplicated. Supplied
  documents at those keys take precedence.
- Retrieval uses bounded structured concurrency; do not assume the order of
  calls. Failures from the caller's resolver are thrown by compilation.
- Cancellation is cooperative. Preparation waits for structured child tasks to
  finish; the application must implement cancellation-aware I/O and appropriate
  transport deadlines.
- Validation never calls the retrieval closure. References not supplied remain
  subject to the evaluator's deferred-resolution behavior. An unreachable
  reference does not fail compilation. Reached unresolved references are
  reported in evaluation diagnostics according to the existing reference and
  applicator rules.

Both synchronous and asynchronous compilation return the same `Sendable`
``Validator`` value. The documents are owned by the validator, not kept in a
global registry. Custom ``FormatValidator`` hooks must be `Sendable` and maintain
stable, unique names; they remain responsible for their own behavior and
concurrency safety.

## Error boundaries

| Operation | Failure handling |
|---|---|
| Parse schema or instance text | Throws `JSONParseError` for malformed JSON. |
| Compile parsed schema | Throws ``SchemaIssue`` for rejected construction or configuration, including an invalid schema root or duplicate format names. |
| Asynchronous compilation | May also throw retrieval errors and cancellation. Invalid JSON and simple invalid compilation inputs are rejected before retrieval. |
| `isValid(_:)` on a parsed value | Nonthrowing boolean; false for mismatch or incomplete evaluation. |
| `validate(_:)` on a parsed value | Nonthrowing result; inspect `isValid`, `errors`, `isEvaluationComplete`, and `evaluationErrors`. |

Compilation is not a check against the dialect's meta-schema. To explicitly check
the original schema itself, use `validateAgainstMetaSchema()`:

```swift
let validator = try Validator.compile(["type": "integer"])
let schemaCheck = try validator.validateAgainstMetaSchema()
print(schemaCheck.isValid) // true
```

This is the same bundled-dialect check already available on ``Schema``, not a
validation against arbitrary custom meta-schemas.

## Migrate from Schema

The existing ``Schema`` and ``Context`` types and their public entry points
remain available. No migration is required for callers who intentionally use
shared contexts, encode schemas or need the legacy representation. For ordinary
repeated validation, prefer the explicit compile API.

| Previous API | Prepared API |
|---|---|
| `try Schema(instance: text)` | `try Validator.compile(schemaText: text)` |
| `try Schema(rawSchema: raw, context: Context(dialect: .draft7))` | `try Validator.compile(raw, dialect: .draft7)` |
| `Context(dialect: ..., remoteSchema: documents, formatValidators: formats)` | Pass `remoteSchemas: documents` and `formatValidators: formats` when compiling. |
| `schema.validate(value).isValid` | `validator.isValid(value)` |
| `schema.validate(value)` | `validator.validate(value)` |
| `try schema.validate(instance: text)` | `try validator.validate(instanceText: text)` |
| `try schema.validateAgainstMetaSchema()` | `try validator.validateAgainstMetaSchema()` |

The new preparation API rejects duplicate names in the format-validator list by
throwing `SchemaIssue.duplicateFormatName`. Update exhaustive switches over
`SchemaIssue` to handle the new case. The legacy nonthrowing context initializer
still requires unique format names.
