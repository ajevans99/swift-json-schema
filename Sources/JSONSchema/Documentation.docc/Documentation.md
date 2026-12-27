# ``JSONSchema``

Validate JSON against Draft 2020-12 and Draft 7 schemas and inspect structured diagnostics.

## Overview

Use `JSONSchema` directly when you already have a schema document. You do not need macros,
result builders, or a Swift model to validate JSON. To generate schemas from Swift instead,
see [`JSONSchemaBuilder`](https://swiftpackageindex.com/ajevans99/swift-json-schema/main/documentation/jsonschemabuilder).

`JSONSchema` re-exports
[`OrderedJSON`](https://swiftpackageindex.com/ajevans99/swift-json-schema/main/documentation/orderedjson),
including its `JSONValue` type and parser that preserves object order and number tokens.

## Load a schema and validate input

```swift
import JSONSchema

let schemaJSON = """
{
  "type": "object",
  "properties": {
    "name": { "type": "string", "minLength": 1 },
    "age": { "type": "integer", "minimum": 0 }
  },
  "required": ["name", "age"]
}
"""

let schema = try Schema(
  rawSchema: JSONValue.parse(schemaJSON),
  context: Context(dialect: .draft2020_12)
)
let payload: JSONValue = ["name": "Ada", "age": -1]
let result = schema.validate(payload)
print(result.isValid) // false

let diagnostics = try result.renderedOutput(level: .basic)
print(try diagnostics.serialized(options: .pretty))
```

``ValidationResult`` contains validity, nested errors, annotations, and keyword/instance
locations. Basic output flattens errors to help locate the failing value; in this example,
the `minimum` error points to `/age`. See <doc:Validation-output-formats> for the available
diagnostic levels.

`Schema(instance:)` is a convenience initializer for JSON strings that uses `JSONValue.parse`
by default, retaining source key order and numeric tokens. The overload accepting an explicit
`JSONDecoder` is deprecated and remains only for compatibility. `Schema` and `JSONValue` also
conform to `Codable`, but Foundation decoding cannot guarantee original number precision.
Decoding `Schema` with `JSONDecoder` initializes a context for the schema's `$schema` dialect
(Draft 2020-12 by default), including local-reference resolution and support for
`validateAgainstMetaSchema()`. Use `Schema(rawSchema:context:)` when you need external
schemas or custom format validators.

## Reuse a schema

A `Schema` is `Sendable` and can be cached and validated concurrently. Each public validation
call has independent conditional results and dynamic-reference scopes, including a reentrant
call from a custom format validator. Nested applicators and references retain the scope of their
own evaluation. Reference definitions and caches are shared, with synchronized updates.
Each reference caches its static target; `$dynamicRef` still selects overrides from the
current evaluation's scope on every call.

Custom format validators are also `Sendable`; synchronize any mutable state they own.

Creating a schema takes longer than validating most instances, so keep it if you need it more than
once. Validation only finds out whether the instance is valid at first. The errors and annotations
of a ``ValidationResult`` are worked out when you first read them, which evaluates the instance once
more, so a result keeps its schema and instance in memory. With custom format validators, everything
is recorded right away instead, because they might not give the same answer twice. The same goes for
validations that are the first to follow a reference to another document. If you know that you need
an output format, ask for it with ``ValidatableSchema/validate(_:at:output:)``, which only evaluates
the instance once.

## Exact numeric validation

Numeric bounds and `multipleOf` compare exact `JSONNumberLiteral` values, without converting
the instance or schema constraint to `Double`:

```swift
let priceSchema = try Schema(
  instance: #"{"type":"number","multipleOf":0.01,"maximum":9.27}"#
)
print(try priceSchema.validate(instance: "9.270").isValid) // true
```

JSON Schema's `integer` type is mathematical: `1.0` and `1e2` are integers regardless of
spelling. Validation is independent of a destination Swift type's precision and range;
a valid JSON number can still fail conversion to `Int`, `Double`, or Foundation `Decimal`.
General `multipleOf` arithmetic has a bounded work budget and reports failures explicitly rather than
falling back to approximate validation.

Count constraints (`minLength` / `maxLength`, `minItems` / `maxItems`, `minProperties` /
`maxProperties`, and `minContains` / `maxContains`) also compare exact literals. Bounds must
be mathematical nonnegative integers; `2.0` is accepted. Huge bounds are not converted to
`Int` or `Double` and silently replaced with permissive defaults:

```swift
let manyItems = try Schema(instance: #"{"type":"array","minItems":1e1000}"#)
print(manyItems.validate([]).isValid) // false
```

See the [numeric migration guide](https://swiftpackageindex.com/ajevans99/swift-json-schema/main/documentation/orderedjson/migrating-to-lossless-numbers)
for enum-case, accessor, and `Codable` changes.

## Regular expression policy

`pattern` and `patternProperties` use Swift Regex syntax with Unicode-scalar matching,
not Swift's default grapheme matching or canonical equivalence. `\d` and `\w` use ASCII
digits and word characters (and `\D` / `\W` their complements). Typed builder property
routing uses the same policy.

This is not a complete ECMA-262 regex implementation. Other syntax and character classes,
including Unicode whitespace handling for `\s`, retain Swift Regex behavior. Use explicit
character classes when cross-engine portability matters. Uncompilable patterns fail
validation; builder pattern parsing reports an invalid-regular-expression issue.

These settings correct earlier behavior: `^.$` no longer matches a two-scalar combining
sequence, canonically equivalent spellings do not automatically match literal patterns,
and `\d` no longer matches non-ASCII digits.

## References and external schemas

Schemas can use `$defs`, `$ref`, `$anchor`, and dynamic references. Register external documents
by URI when constructing the validation context:

```swift
let context = Context(
  dialect: .draft2020_12,
  remoteSchema: [
    "https://example.com/nonempty-string": [
      "type": "string",
      "minLength": 1,
    ]
  ]
)
let referenced = try Schema(
  rawSchema: ["$ref": "https://example.com/nonempty-string"],
  context: context
)
print(referenced.validate(.string("Ada")).isValid) // true
```

The registry supplies the documents; validation does not automatically fetch them over the
network. Load external resources in your application and pass their parsed JSON values here.
An external document's registration URI may differ from its `$id`. Once loaded, the compiled
document is cached under both URIs in the shared context. Keep the original `$id`: it still
determines the base URI for relative references and canonical diagnostic locations.
``JSONPointer`` provides navigation through nested JSON documents.

### Deploy command-line tools

The built-in Draft 2020-12 and Draft 7 meta-schemas are SwiftPM resources, used by
``Dialect/loadMetaSchema()`` and references to the standard meta-schema URIs.
When relocating an executable or copying it into a container image, also copy
`swift-json-schema_JSONSchema.bundle` (or `.resources`, depending on the SwiftPM
build system) from `swift build -c release --show-bin-path` beside the executable.
Copying only the executable, or leaving the resource bundle elsewhere in a copied
`.build` tree, can cause SwiftPM's resource accessor to terminate the process.

## Enable format validation

The default context has no format validators. To enforce supported string formats, provide
``DefaultFormatValidators/all``:

```swift
let emailSchema = try Schema(
  rawSchema: ["type": "string", "format": "email"],
  context: Context(
    dialect: .draft2020_12,
    formatValidators: DefaultFormatValidators.all
  )
)
print(emailSchema.validate(.string("not-an-email")).isValid) // false
```

The registry includes date/time, email, hostname, IP address, UUID, URI, and URI-reference
validators. To register an application-specific format, implement ``FormatValidator`` with
a `formatName` and `validate(_:)` method, then include it in `formatValidators`. Each
registered format name must be unique. A format without a registered validator is not asserted.

## Check a schema itself

Constructing a `Schema` is different from checking it against the dialect's meta-schema:

```swift
let schemaCheck = try schema.validateAgainstMetaSchema()
print(schemaCheck.isValid)
```

``Dialect`` controls keywords and vocabulary behavior. A root schema's `$schema` selects
``Dialect/draft2020_12`` or ``Dialect/draft7``; otherwise the context's dialect applies. Draft 7
schemas get Draft 7 semantics, such as array-form `items` with `additionalItems`, `dependencies`,
and `$ref` overriding its sibling keywords. Every schema in a context shares the root's dialect,
so a `$ref` into a document written for another draft is evaluated with the root's rules, except
references to a bundled meta-schema, which always use that meta-schema's own dialect.

In Draft 2020-12, to use a custom meta-schema's `$vocabulary`, supply that meta-schema as a remote
schema and name it in `$schema`. Constructing a `Schema` throws if the meta-schema requires an
unsupported vocabulary. A schema's own `$vocabulary` doesn't affect how that schema validates
instances, unless it names itself in `$schema`. Draft 7 has no vocabularies.

The repository includes the official JSON Schema Test Suite, and the README's Bowtie badge
links to the published compliance report.

## Topics

### Guides

- <doc:Validation-output-formats>
- <doc:Deterministic-schema-output>

### Core types

- ``Schema``
- ``JSONPointer``
- ``ValidationResult``

### Validation configuration

- ``Context``
- ``Dialect``
- ``FormatValidator``
- ``DefaultFormatValidators``
- ``ValidationOutputLevel``
- ``ValidationOutputConfiguration``

### Deterministic JSON

- ``Schema/jsonValue``
- ``ValidationResult/jsonValue``
- ``ValidationError/jsonValue``
