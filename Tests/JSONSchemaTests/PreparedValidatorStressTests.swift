import Foundation
import JSONSchema
import Testing

/// Exercises the public compiled API without assuming which decision strategy
/// it chooses. These fixtures combine productive recursion, resource boundaries,
/// unsupported decision shapes, incomplete evaluations, and annotation output.
struct PreparedValidatorStressTests {
  private struct AnnotationSnapshot: Sendable, Equatable {
    let keyword: String
    let instanceLocation: JSONPointer
    let schemaLocation: JSONPointer
    let absoluteSchemaLocation: URL?
    let value: JSONValue

    init(_ annotation: any AnyAnnotation) {
      keyword = annotation.keyword
      instanceLocation = annotation.instanceLocation
      schemaLocation = annotation.schemaLocation
      absoluteSchemaLocation = annotation.absoluteSchemaLocation
      value = annotation.jsonValue
    }
  }

  private struct Snapshot: Sendable, Equatable {
    let result: ValidationResult
    // ValidationResult equality intentionally does not compare annotations.
    let annotations: [AnnotationSnapshot]
    let verbose: JSONValue

    init(_ result: ValidationResult) throws {
      self.result = result
      annotations = (result.annotations ?? []).map(AnnotationSnapshot.init)
      verbose = try result.renderedOutput(level: .verbose)
    }
  }

  @Test func concurrentColdExternalAndRecursiveReferencesMatchSerialDiagnostics() async throws {
    let root: JSONValue = [
      "type": "object",
      "properties": [
        "tree": ["$ref": "https://example.test/tree"],
        "loop": ["$ref": "https://example.test/loop-a"],
      ],
    ]
    let documents: [String: JSONValue] = [
      "https://example.test/tree": [
        "$id": "https://example.test/tree",
        "type": "object",
        "required": ["value"],
        "properties": [
          "value": ["$ref": "https://example.test/value"],
          "next": ["$ref": "#"],
        ],
      ],
      "https://example.test/value": [
        "$id": "https://example.test/value",
        "type": "integer",
        "minimum": 0,
        "title": "Node value",
      ],
      "https://example.test/loop-a": ["$ref": "https://example.test/loop-b"],
      "https://example.test/loop-b": ["$ref": "https://example.test/loop-a"],
    ]
    let inputs: [JSONValue] = [
      [:],
      ["tree": ["value": 1, "next": ["value": 2]]],
      ["tree": ["value": 1, "next": ["value": "wrong"]]],
      ["tree": ["value": -1]],
      ["tree": ["next": ["value": 1]]],
      ["loop": 0],
    ]
    let baseline = try Schema(
      rawSchema: root,
      context: .init(dialect: .draft2020_12, remoteSchema: documents)
    )
    let snapshots = try inputs.map { try Snapshot(baseline.validate($0)) }
    #expect(snapshots.map(\.result.isValid) == [true, true, false, false, false, false])
    #expect(snapshots.map(\.result.isEvaluationComplete) == [true, true, true, true, true, false])
    #expect(!snapshots[1].annotations.isEmpty)
    // Use a distinct validator so the serial oracle cannot warm its reference
    // caches. All workers share the same compiled value from their first call.
    let shared = try Validator.compile(root, remoteSchemas: documents)
    try await assertConcurrentParity(shared, inputs: inputs, expected: snapshots)
  }

  @Test func concurrentPreparedDecisionsMatchSerialDiagnostics() async throws {
    let root = try JSONValue.parse(
      ##"""
      {
        "$defs": {
          "rating/score": {"type":"integer","minimum":0,"maximum":5},
          "node": {
            "type":"object",
            "required":["rating"],
            "properties":{"rating":{"$ref":"#/$defs/rating~1score"}}
          }
        },
        "type":"array",
        "items":{"$ref":"#/$defs/node"}
      }
      """##
    )
    let inputs: [JSONValue] = [
      [],
      [["rating": 0], ["rating": 5]],
      [["rating": 6]],
      [["rating": "5"]],
      [[:]],
      1,
    ]
    let baseline = try Schema(rawSchema: root, context: .init(dialect: .draft2020_12))
    let snapshots = try inputs.map { try Snapshot(baseline.validate($0)) }
    #expect(snapshots.map(\.result.isValid) == [true, true, false, false, false, false])
    let shared = try Validator.compile(root)
    try await assertConcurrentParity(shared, inputs: inputs, expected: snapshots)
  }

  @Test func concurrentExternalDynamicScopesDoNotBleedAcrossCalls() async throws {
    let common = "https://example.test/common"
    let root: JSONValue = [
      "properties": [
        "numbers": ["$ref": "https://example.test/numbers"],
        "strings": ["$ref": "https://example.test/strings"],
        "fallback": ["$ref": .string(common)],
      ]
    ]
    let documents: [String: JSONValue] = [
      common: [
        "$id": .string(common),
        "items": ["$dynamicRef": "#item"],
        "$defs": ["fallback": ["$dynamicAnchor": "item", "type": "boolean"]],
      ],
      "https://example.test/numbers": [
        "$id": "https://example.test/numbers",
        "$ref": .string(common),
        "$defs": ["override": ["$dynamicAnchor": "item", "type": "integer"]],
      ],
      "https://example.test/strings": [
        "$id": "https://example.test/strings",
        "$ref": .string(common),
        "$defs": ["override": ["$dynamicAnchor": "item", "type": "string"]],
      ],
    ]
    let inputs: [JSONValue] = [
      ["numbers": [1, 2]],
      ["strings": ["one", "two"]],
      ["fallback": [true, false]],
      ["numbers": ["wrong"]],
      ["strings": [42]],
      ["fallback": [42]],
      ["numbers": [1], "strings": ["two"], "fallback": [false]],
      ["numbers": [1], "strings": [2], "fallback": [false]],
    ]
    let baseline = try Schema(
      rawSchema: root,
      context: .init(dialect: .draft2020_12, remoteSchema: documents)
    )
    let snapshots = try inputs.map { try Snapshot(baseline.validate($0)) }
    #expect(
      snapshots.map(\.result.isValid) == [true, true, true, false, false, false, true, false]
    )
    #expect(snapshots.allSatisfy { $0.result.isEvaluationComplete })
    let shared = try Validator.compile(root, remoteSchemas: documents)
    try await assertConcurrentParity(shared, inputs: inputs, expected: snapshots)
  }

  private func assertConcurrentParity(
    _ shared: Validator,
    inputs: [JSONValue],
    expected: [Snapshot]
  ) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      for worker in 0 ..< 16 {
        group.addTask { () throws -> Void in
          for iteration in 0 ..< 24 {
            let index = (worker + iteration) % inputs.count
            let input = inputs[index]
            let oracle = expected[index]
            #expect(shared.isValid(input) == oracle.result.isValid)
            #expect(try Snapshot(shared.validate(input)) == oracle)
            #expect(try shared.validate(input, output: .flag) == .boolean(oracle.result.isValid))
            #expect(try shared.validate(input, output: .verbose) == oracle.verbose)
          }
        }
      }
      try await group.waitForAll()
    }
  }

  @Test func retainedDiagnosticsDoNotKeepCompiledConfigurationAlive() throws {
    weak var configuration: ReleaseWitness?
    func makeResults() throws -> [ValidationResult] {
      let witness = ReleaseWitness()
      configuration = witness
      let compiled = try Validator.compile(
        ["$ref": "https://example.test/recursive"],
        remoteSchemas: [
          "https://example.test/recursive": [
            "$id": "https://example.test/recursive",
            "type": "object",
            "properties": [
              "value": ["type": "string", "format": "release-witness"],
              "next": ["$ref": "#"],
            ],
          ]
        ],
        formatValidators: [witness]
      )
      let copied = compiled
      #expect(configuration != nil)
      return (0 ..< 64)
        .map { index in
          copied.validate([
            "value": "ok",
            "next": ["value": index.isMultiple(of: 2) ? "ok" : 42],
          ])
        }
    }
    let results = try makeResults()
    // Test a deterministic ownership property, not flaky process RSS thresholds.
    // Actual diagnostic values escape, but the compilation's configuration must not.
    #expect(configuration == nil)
    #expect(results.count == 64)
    #expect(results.filter(\.isValid).count == 32)
    #expect(try results[1].renderedOutput(level: .flag) == false)
  }
}

private final class ReleaseWitness: FormatValidator, Sendable {
  let formatName = "release-witness"
  func validate(_ value: String) -> Bool { !value.isEmpty }
}
