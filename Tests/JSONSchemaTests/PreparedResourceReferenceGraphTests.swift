import Foundation
import Testing

@testable import JSONSchema

struct PreparedResourceReferenceGraphTests {
  private func check(
    root: String,
    remotes: [String: String] = [:],
    inputs: [JSONValue],
    expectedValid: [Bool]
  ) async throws {
    let raw = try JSONValue.parse(root)
    let documents = try remotes.mapValues(JSONValue.parse)
    let validator = try Validator.compile(raw, remoteSchemas: documents)
    let legacy = try Schema(
      rawSchema: raw,
      context: .init(
        dialect: .draft2020_12,
        remoteSchema: documents,
        formatValidators: [],
        preparesDecisionPlan: false,
        collectsResourceIdentities: true
      )
    )
    // Match explicit Validator preparation: the unprepared Schema API does
    // not discover canonical IDs in supplied documents until first retrieval.
    legacy.context.preindexSuppliedDocuments()
    try #require(validator.hasBoundReferenceDiagnostics)
    try #require(validator.hasLockFreeDiagnostics)
    let expected = inputs.map { legacy.validate($0) }
    #expect(expected.map(\.isValid) == expectedValid)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for worker in 0 ..< 8 {
        group.addTask { () throws -> Void in
          for index in inputs.indices {
            let sample = (index + worker) % inputs.count
            let actual = withoutPackageLocks { validator.validate(inputs[sample]) }
            #expect(actual == expected[sample])
            #expect(
              try actual.renderedOutput(level: .verbose)
                == expected[sample].renderedOutput(level: .verbose)
            )
            #expect(
              withoutPackageLocks { validator.isValid(inputs[sample]) } == expected[sample].isValid
            )
          }
        }
      }
      try await group.waitForAll()
    }
  }

  @Test func independentDocumentsWithIdenticalPointersAndCanonicalAliases() async throws {
    try await check(
      root: ##"""
        {"properties":{
          "integer":{"$ref":"https://example.test/retrieve-int#/$defs/value"},
          "string":{"$ref":"https://example.test/canonical-string#/$defs/value"}
        }}
        """##,
      remotes: [
        "https://example.test/retrieve-int":
          ##"{"$id":"https://example.test/canonical-int","$defs":{"value":{"type":"integer","title":"I"}}}"##,
        "https://example.test/retrieve-string":
          ##"{"$id":"https://example.test/canonical-string","$defs":{"value":{"type":"string","title":"S"}}}"##,
      ],
      inputs: [["integer": 2, "string": "s"], ["integer": "bad", "string": 2], ["string": ""]],
      expectedValid: [true, false, true]
    )
  }

  @Test func embeddedResourcesAndDialectScopedReferenceSemantics() async throws {
    try await check(
      root: ##"""
        {
          "$id":"https://example.test/root",
          "$defs":{
            "target":{"$id":"https://example.test/old","$schema":"http://json-schema.org/draft-07/schema#",
              "definitions":{"value":{"type":"integer"}},
              "allOf":[{"$ref":"#/definitions/value","minimum":100}]},
            "new":{"$id":"https://example.test/new","type":"string"}
          },
          "properties":{"integer":{"$ref":"https://example.test/old"},"string":{"$ref":"https://example.test/new"}}
        }
        """##,
      inputs: [["integer": 2, "string": "s"], ["integer": "bad", "string": 2], ["integer": 101]],
      expectedValid: [true, false, true]
    )
  }

  @Test func productiveRecursionAcrossDocuments() async throws {
    try await check(
      root: ##"{"$ref":"https://example.test/a"}"##,
      remotes: [
        "https://example.test/a":
          ##"{"type":"object","properties":{"number":{"type":"integer"},"next":{"$ref":"https://example.test/b"}}}"##,
        "https://example.test/b":
          ##"{"type":"object","properties":{"text":{"type":"string"},"next":{"$ref":"https://example.test/a"}}}"##,
      ],
      inputs: [
        ["number": 1, "next": ["text": "s", "next": ["number": 3]]], ["next": ["text": 2]], [:],
      ],
      expectedValid: [true, false, true]
    )
  }

  @Test func unresolvedAndCrossResourceDynamicRemainFallback() throws {
    let missing = try Validator.compile(schemaText: ##"{"$ref":"https://example.test/missing"}"##)
    #expect(!missing.hasLockFreeDiagnostics)
    let dynamic = try Validator.compile(
      schemaText: ##"{"$ref":"https://example.test/dynamic"}"##,
      remoteSchemas: [
        "https://example.test/dynamic": try JSONValue.parse(
          ##"{"$dynamicAnchor":"x","properties":{"next":{"$dynamicRef":"#x"}}}"##
        )
      ]
    )
    #expect(!dynamic.hasLockFreeDiagnostics)
    #expect(dynamic.isValid(["next": [:]]))
  }
}
