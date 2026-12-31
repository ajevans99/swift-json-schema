import Foundation
import JSONSchema

// Run from the repository root:
//
// swift run --package-path Benchmarks/ValidatorDiagnosticsProbe -c release ValidatorDiagnosticsProbe \
//   Benchmarks/JSONSchemaBenchmarks/Resources 500
//
// Interleave runs of the two revisions on the same idle host. The canonical
// package-benchmark allocation suite remains independent of this probe.
guard CommandLine.arguments.count == 3,
  let count = Int(CommandLine.arguments[2]), count > 0
else {
  fatalError("Usage: ValidatorDiagnosticsProbe <fixture-directory> <iterations>")
}
let fixtureDir = URL(fileURLWithPath: CommandLine.arguments[1])
let workloads = ["poll", "regex-heavy", "combinator-heavy", "reference-heavy"]
let clock = ContinuousClock()

func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
func milliseconds(_ duration: Duration) -> Double {
  Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}
func parse(_ filename: String) throws -> JSONValue {
  try JSONValue.parse(
    String(contentsOf: fixtureDir.appendingPathComponent(filename), encoding: .utf8)
  )
}
func test(
  name: String,
  schema: JSONValue,
  valid: JSONValue,
  invalid: JSONValue,
  remoteSchemas: [String: JSONValue] = [:]
) throws {
  let v = try Validator.compile(schema, remoteSchemas: remoteSchemas)
  let inputs = [valid, invalid]
  precondition(v.isValid(valid) && !v.isValid(invalid))
  var proof = 0
  for value in inputs { proof += v.validate(value).annotations?.count ?? 0 }
  var full: [Double] = [], decision: [Double] = [], compile: [Double] = []
  for _ in 0 ..< 5 {
    let measured = clock.measure {
      for i in 0 ..< count {
        let result = v.validate(inputs[i % 2])
        proof +=
          (result.isValid ? 1 : 0) + (result.annotations?.count ?? 0) + (result.errors?.count ?? 0)
      }
    }
    full.append(milliseconds(measured))
    let flags = clock.measure {
      for i in 0 ..< count { proof += v.isValid(inputs[i % 2]) ? 1 : 0 }
    }
    decision.append(milliseconds(flags))
    let compilation = try clock.measure {
      for _ in 0 ..< max(10, count / 10) {
        let compiled = try Validator.compile(schema, remoteSchemas: remoteSchemas)
        proof += compiled.isValid(valid) ? 1 : 0
      }
    }
    compile.append(milliseconds(compilation))
  }
  print("\(name),\(median(full)),\(median(decision)),\(median(compile)),\(proof)")
}
print("workload,diagnostic_ms,flag_ms,compile_and_one_flag_ms,proof_checksum")
for name in workloads {
  try test(
    name: name,
    schema: parse(name + ".schema.json"),
    valid: parse(name + ".instance.json"),
    invalid: parse(name + ".invalid.instance.json")
  )
}
let schema = try JSONValue.parse(
  ##"{"$defs":{"value":{"type":"integer","minimum":1,"title":"Value"},"record":{"properties":{"x":{"$ref":"#/$defs/value"}},"required":["x"]}},"items":{"$ref":"#/$defs/record"}}"##
)
let valid = JSONValue.array(Array(repeating: ["x": 1], count: 12))
let invalid = JSONValue.array(Array(repeating: ["x": 0], count: 12))
try test(name: "static-reference-12", schema: schema, valid: valid, invalid: invalid)

let dynamicSchema = try JSONValue.parse(
  ##"{"$id":"https://benchmarks.example/dynamic-tree","$dynamicAnchor":"node","type":"object","required":["value"],"properties":{"value":{"type":"integer"},"next":{"$dynamicRef":"#node"}}}"##
)
func chain(invalid: Bool) -> JSONValue {
  var node: JSONValue = ["value": invalid ? "wrong" : 0]
  for i in 1 ..< 12 {
    node = ["value": .integer(i), "next": node]
  }
  return node
}
try test(
  name: "local-dynamic-12",
  schema: dynamicSchema,
  valid: chain(invalid: false),
  invalid: chain(invalid: true)
)

let external = try JSONValue.parse(
  ##"{"items":{"$ref":"https://benchmarks.example/record#/$defs/value"}}"##
)
let record = try JSONValue.parse(
  ##"{"$id":"https://benchmarks.example/record","$defs":{"value":{"properties":{"x":{"type":"integer","minimum":1,"title":"Value"}},"required":["x"]}}}"##
)
try test(
  name: "external-reference-12",
  schema: external,
  valid: valid,
  invalid: invalid,
  remoteSchemas: ["https://benchmarks.example/record": record]
)

let embedded = try JSONValue.parse(
  ##"{"$id":"https://benchmarks.example/embedded","$defs":{"old":{"$id":"https://benchmarks.example/old","$schema":"http://json-schema.org/draft-07/schema#","properties":{"x":{"type":"integer","minimum":1,"title":"Value"}},"required":["x"]}},"items":{"$ref":"https://benchmarks.example/old"}}"##
)
try test(name: "embedded-resource-12", schema: embedded, valid: valid, invalid: invalid)

let strictDynamic = try JSONValue.parse(
  ##"{"$id":"https://benchmarks.example/strict","$dynamicAnchor":"node","$ref":"https://benchmarks.example/dynamic-tree","unevaluatedProperties":false}"##
)
try test(
  name: "external-dynamic-12",
  schema: strictDynamic,
  valid: chain(invalid: false),
  invalid: chain(invalid: true),
  remoteSchemas: ["https://benchmarks.example/dynamic-tree": dynamicSchema]
)

let validSchema: JSONValue = ["properties": ["x": ["type": "integer"]]]
let invalidSchema: JSONValue = ["properties": ["x": ["type": 1]]]
let draft7Meta = try JSONValue.parse(
  ##"{"$ref":"http://json-schema.org/draft-07/schema"}"##
)
let draft2020Meta = try JSONValue.parse(
  ##"{"$ref":"https://json-schema.org/draft/2020-12/schema"}"##
)
try test(
  name: "bundled-meta-draft7",
  schema: draft7Meta,
  valid: validSchema,
  invalid: invalidSchema
)
try test(
  name: "bundled-meta-2020",
  schema: draft2020Meta,
  valid: validSchema,
  invalid: invalidSchema
)
