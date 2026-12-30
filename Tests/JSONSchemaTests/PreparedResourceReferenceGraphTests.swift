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

  @Test func crossDocumentDynamicBookendsUseOutermostResource() async throws {
    try await check(
      root: ##"""
        {"$id":"https://example.test/strict","$dynamicAnchor":"node",
          "$ref":"https://example.test/tree","unevaluatedProperties":false}
        """##,
      remotes: [
        "https://example.test/tree": ##"""
        {"$id":"https://example.test/tree","$dynamicAnchor":"node",
          "type":"object","properties":{"data":true,"children":{
            "type":"array","items":{"$dynamicRef":"#node"}}}}
        """##
      ],
      inputs: [
        ["data": 1, "children": [["data": 2]]],
        ["data": 1, "children": [["extra": true]]],
        ["extra": true], [:],
      ],
      expectedValid: [true, false, false, true]
    )
  }

  @Test func embeddedDynamicResourceUsesRootAnchorInRecursiveChild() async throws {
    try await check(
      root: ##"""
        {"$id":"https://example.test/root","$dynamicAnchor":"node",
          "$defs":{"generic":{"$id":"https://example.test/generic","$dynamicAnchor":"node",
            "type":"object","properties":{"child":{"$dynamicRef":"#node"}}}},
          "$ref":"https://example.test/generic","required":["tag"]}
        """##,
      inputs: [["tag": 1, "child": ["tag": 2]], ["tag": 1, "child": [:]], [:]],
      expectedValid: [true, false, false]
    )
  }

  @Test func nonprogressingCrossDocumentDynamicReferenceRemainsIncomplete() throws {
    let raw = try JSONValue.parse(##"{"$ref":"https://example.test/a"}"##)
    let documents = [
      "https://example.test/a": try JSONValue.parse(
        ##"{"$id":"https://example.test/a","$dynamicAnchor":"a","$dynamicRef":"https://example.test/b#b"}"##
      ),
      "https://example.test/b": try JSONValue.parse(
        ##"{"$id":"https://example.test/b","$dynamicAnchor":"b","$dynamicRef":"https://example.test/a#a"}"##
      ),
    ]
    let validator = try Validator.compile(raw, remoteSchemas: documents)
    try #require(validator.hasLockFreeDiagnostics)
    let oracle = try Schema(
      rawSchema: raw,
      context: .init(
        dialect: .draft2020_12,
        remoteSchema: documents,
        formatValidators: [],
        preparesDecisionPlan: false,
        collectsResourceIdentities: true
      )
    )
    oracle.context.preindexSuppliedDocuments()
    let result = withoutPackageLocks { validator.validate(1) }
    #expect(!result.isEvaluationComplete)
    #expect(result == oracle.validate(1))
  }

  @Test(arguments: ["urn:example:root", "file:///example/root.json"])
  func nonHTTPResourceIdentifiersResolveWithoutIO(uri: String) async throws {
    try await check(
      root: """
        {"$id":"\(uri)","$defs":{"value":{"type":"integer"}},"$ref":"#/$defs/value"}
        """,
      inputs: [1, "wrong"],
      expectedValid: [true, false]
    )
  }

  @Test func annotationAndUnreachableDefinitionsAreNotLiveReferences() throws {
    let raw = try JSONValue.parse(
      ##"{"type":"integer","x-metadata":{"$ref":"https://example.test/missing"},"$defs":{"unused":{"$ref":"https://example.test/also-missing"}}}"##
    )
    let validator = try Validator.compile(raw)
    let legacy = try Schema(rawSchema: raw, context: .init(dialect: .draft2020_12))
    #expect(validator.hasLockFreeDiagnostics)
    #expect(!validator.hasBoundReferenceDiagnostics)
    for value: JSONValue in [1, "wrong"] {
      let result = withoutPackageLocks { validator.validate(value) }
      #expect(result == legacy.validate(value))
      #expect(
        try result.renderedOutput(level: .verbose)
          == legacy.validate(value).renderedOutput(level: .verbose)
      )
    }
  }

  @Test(arguments: [Dialect.draft7, .draft2020_12])
  func bundledMetaSchemaUsesIndependentFrozenCatalog(dialect: Dialect) async throws {
    let raw: JSONValue = ["$ref": .string(dialect.metaSchemaURI)]
    let validator = try Validator.compile(raw, dialect: dialect)
    try #require(validator.hasLockFreeDiagnostics)
    try #require(validator.hasBoundReferenceDiagnostics)
    let legacy = try Schema(rawSchema: raw, context: .init(dialect: dialect))
    let inputs: [JSONValue] = [
      ["type": "integer"],
      ["type": "unknown"],
      ["properties": ["a": ["type": "integer", "minimum": 1]]],
      ["properties": ["a": ["type": 1]]],
      [dialect == .draft7 ? "definitions" : "$defs": ["a": ["type": "integer"]]],
      [dialect == .draft7 ? "definitions" : "$defs": ["a": ["type": 1]]],
      true,
    ]
    let expected = inputs.map { legacy.validate($0) }
    #expect(expected.map(\.isValid) == [true, false, true, false, true, false, true])
    try await withThrowingTaskGroup(of: Void.self) { group in
      for worker in 0 ..< 4 {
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

  @Test func unresolvedAndRebasingDynamicTargetsRemainFallback() throws {
    let missing = try Validator.compile(schemaText: ##"{"$ref":"https://example.test/missing"}"##)
    #expect(!missing.hasLockFreeDiagnostics)
    let dynamic = try Validator.compile(
      schemaText: ##"{"$ref":"https://example.test/base"}"##,
      remoteSchemas: [
        "https://example.test/base": try JSONValue.parse(
          ##"{"$id":"relative/tree","$dynamicAnchor":"x","properties":{"next":{"$dynamicRef":"#x"}}}"##
        )
      ]
    )
    #expect(!dynamic.hasLockFreeDiagnostics)
    #expect(dynamic.isValid(["next": [:]]))
  }
}
