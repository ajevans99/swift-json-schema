import Foundation
import Testing

@testable import JSONSchema

func withoutPackageLocks<T>(_ operation: () throws -> T) rethrows -> T {
  #if DEBUG
    try LockAcquisitionProbe.$observe.withValue(
      {
        Issue.record("Prepared diagnostic evaluation acquired a package lock")
      },
      operation: operation
    )
  #else
    try operation()
  #endif
}

struct PreparedDiagnosticGraphTests {
  private struct AnnotationSnapshot: Equatable {
    let keyword: String
    let schemaLocation: JSONPointer
    let absoluteSchemaLocation: URL?
    let instanceLocation: JSONPointer
    let value: JSONValue

    init(_ annotation: any AnyAnnotation) {
      keyword = annotation.keyword
      schemaLocation = annotation.schemaLocation
      absoluteSchemaLocation = annotation.absoluteSchemaLocation
      instanceLocation = annotation.instanceLocation
      value = annotation.jsonValue
    }
  }

  private func annotations(_ result: ValidationResult) -> [AnnotationSnapshot] {
    (result.annotations ?? []).map(AnnotationSnapshot.init)
  }

  @Test func lockProbeObservesLegacyAcquisition() {
    #if DEBUG
      let observed = LockIsolated(0)
      LockAcquisitionProbe.$observe.withValue(
        {
          // Observation is suppressed while updating the test-only witness.
          LockAcquisitionProbe.$observe.withValue(nil) {
            observed.withLock { $0 += 1 }
          }
        },
        operation: {
          LockIsolated(1).read { value in #expect(value == 1) }
        }
      )
      #expect(observed.read { $0 } == 1)
    #endif
  }

  @Test(arguments: [
    "true", "false",
    #"{"type":"number","minimum":5,"title":"number"}"#,
    #"{"properties":{"key":{"type":"string","pattern":"^a","title":"Name"}},"required":["key"],"unevaluatedProperties":false}"#,
    #"{"contains":{"type":"integer"},"minContains":1,"maxContains":2,"unevaluatedItems":false}"#,
    #"{"allOf":[{"properties":{"a":{"type":"integer"}}},{"properties":{"b":{"type":"string"}}}],"unevaluatedProperties":false}"#,
    #"{"$id":"https://example.test/root","properties":{"child":{"$id":"child","properties":{"name":{"title":"Name","type":"string"}}}},"x-unknown":7}"#,
  ])
  func referenceFreeDetailedOutputHasNoPackageLock(schemaText: String) throws {
    let raw = try JSONValue.parse(schemaText)
    let validator = try Validator.compile(raw)
    let legacy = try Schema(rawSchema: raw, context: .init(dialect: .draft2020_12))
    #expect(validator.hasLockFreeDiagnostics)
    let inputs: [JSONValue] = [
      3, 6, "string", ["key": "abc"], ["key": 1], ["child": ["name": 3]],
      ["child": ["name": "name"]], ["a": 1, "b": "s"], [1, 2], [1, "x"], [:],
    ]
    for input in inputs {
      let expected = legacy.validate(input, at: "/payload")
      let actual = withoutPackageLocks { validator.validate(input, at: "/payload") }
      #expect(actual == expected)
      #expect(annotations(actual) == annotations(expected))
      #expect(
        try actual.renderedOutput(level: .verbose) == expected.renderedOutput(level: .verbose)
      )
      let rendered = try withoutPackageLocks {
        try validator.validate(input, at: "/payload", output: .verbose)
      }
      #expect(try rendered == expected.renderedOutput(level: .verbose))
      #expect(withoutPackageLocks { validator.isValid(input) } == expected.isValid)
    }
  }

  @Test func frozenStaticReferenceGraphUsesResolvedNodeIDs() async throws {
    let raw = try JSONValue.parse(
      ##"""
      {
        "$id":"https://example.test/catalog",
        "$defs":{
          "value":{"type":"integer","minimum":1,"title":"Value"},
          "record":{"properties":{"x":{"$ref":"#/$defs/value"}},"required":["x"]}
        },
        "items":{"$ref":"#/$defs/record"}
      }
      """##
    )
    let validator = try Validator.compile(raw)
    let legacy = try Schema(rawSchema: raw, context: .init(dialect: .draft2020_12))
    let inputs: [JSONValue] = [[], [["x": 1]], [["x": 0]], [["x": "1"]], [[:]]]
    let expected = inputs.map { legacy.validate($0) }
    let output = try expected.map { try $0.renderedOutput(level: .verbose) }
    #expect(validator.hasPreparedDecisionPlan)
    #expect(validator.hasLockFreeDiagnostics)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for worker in 0 ..< 12 {
        group.addTask { () throws -> Void in
          for iteration in 0 ..< 12 {
            let index = (worker + iteration) % inputs.count
            let actual = withoutPackageLocks { validator.validate(inputs[index]) }
            #expect(actual == expected[index])
            #expect(annotations(actual) == annotations(expected[index]))
            let rendered = try withoutPackageLocks {
              try validator.validate(inputs[index], output: .verbose)
            }
            #expect(rendered == output[index])
            #expect(
              withoutPackageLocks { validator.isValid(inputs[index]) } == expected[index].isValid
            )
          }
        }
      }
      try await group.waitForAll()
    }
  }

  private struct NestedFormat: FormatValidator {
    let nested: Validator
    let formatName = "nested"
    func validate(_ value: String) -> Bool { nested.validate(.string(value)).isValid }
  }

  @Test func nestedValidatorTemporarilyUsesItsOwnFrozenCatalog() throws {
    let nested = try Validator.compile(
      schemaText: #"{"$id":"https://example.test/nested","pattern":"^yes$"}"#
    )
    let raw = try JSONValue.parse(
      #"{"$id":"https://example.test/outer","type":"string","format":"nested","title":"Outer"}"#
    )
    let format = NestedFormat(nested: nested)
    let validator = try Validator.compile(raw, formatValidators: [format])
    let legacy = try Schema(
      rawSchema: raw,
      context: .init(dialect: .draft2020_12, formatValidators: [format])
    )
    #expect(validator.hasLockFreeDiagnostics)
    let inputs: [JSONValue] = ["yes", "no", 3]
    for input in inputs {
      let expected = legacy.validate(input)
      let actual = withoutPackageLocks { validator.validate(input) }
      #expect(actual == expected)
      #expect(annotations(actual) == annotations(expected))
    }
  }

  @Test func productiveRecursionAndDeferredFailuresShareTheFrozenGraph() async throws {
    let raw = try JSONValue.parse(
      ##"""
      {
        "$id":"https://example.test/tree",
        "$defs":{"node":{"properties":{
          "value":{"type":"integer","pattern":"abc"},
          "next":{"$ref":"#/$defs/node"},
          "unknown":{"$ref":"#/$defs/missing"}
        }}},
        "$ref":"#/$defs/node"
      }
      """##
    )
    let validator = try Validator.compile(raw)
    let legacy = try Schema(rawSchema: raw, context: .init(dialect: .draft2020_12))
    #expect(!validator.hasPreparedDecisionPlan)
    #expect(validator.hasBoundReferenceDiagnostics)
    let inputs: [JSONValue] = [
      ["value": 1, "next": ["value": 2]], ["value": "wrong"],
      ["next": ["value": "wrong"]], ["unknown": 1], [:],
    ]
    let expected = inputs.map { legacy.validate($0) }
    try await withThrowingTaskGroup(of: Void.self) { group in
      for worker in 0 ..< 12 {
        group.addTask { () throws -> Void in
          for iteration in 0 ..< 12 {
            let index = (worker + iteration) % inputs.count
            let actual = withoutPackageLocks { validator.validate(inputs[index]) }
            #expect(actual == expected[index])
            #expect(annotations(actual) == annotations(expected[index]))
            #expect(
              try actual.renderedOutput(level: .verbose)
                == expected[index].renderedOutput(level: .verbose)
            )
            #expect(
              withoutPackageLocks { validator.isValid(inputs[index]) } == expected[index].isValid
            )
          }
        }
      }
      try await group.waitForAll()
    }
  }

  @Test(arguments: [
    ["é", "e\u{301}", "a/b", "~"],
    ["é", "e\u{301}", "a/b", "~", "title", "minimum"],
  ])
  func compactAndHashedKeywordTablesPreserveExactLocations(names: [String]) throws {
    let base = try #require(URL(string: "https://example.test/root"))
    let document = try #require(URL(string: "https://example.test/document"))
    let resourceRoot = JSONPointer(from: "/$defs/resource")
    let location = JSONPointer(from: "/$defs/resource/properties/child")
    var catalog = ResourceCatalog()
    catalog.registerIdentifier(
      base,
      location: .init(document: document, pointer: resourceRoot, dialect: .draft2020_12)
    )
    let prepared = PreparedLocations(
      request: .init(
        identity: PreparedLocationIdentity(),
        location: location,
        baseURI: base,
        documentURL: document,
        dynamicAnchorInfo: nil,
        keywordNames: names
      ),
      catalog: catalog
    )
    try withoutPackageLocks {
      #expect(prepared.selfLocation == catalog.absoluteLocation(for: location, relativeTo: base))
      for name in names {
        let expected = catalog.absoluteLocation(
          for: location.appending(.key(name)),
          relativeTo: base
        )
        let found = try #require(prepared.keyword(named: name))
        #expect(found == expected)
        #expect(
          found?.fragment(percentEncoded: false)?.unicodeScalars.map(\.value)
            == expected?.fragment(percentEncoded: false)?.unicodeScalars.map(\.value)
        )
      }
      #expect(prepared.keyword(named: "missing") == nil)
    }
  }

  @Test func scalarDistinctUnknownKeywordLocationsRemainDistinct() throws {
    let validator = try Validator.compile(schemaText: #"{"é":1,"e\u0301":2}"#)
    let result = withoutPackageLocks { validator.validate(0) }
    let scalarFragments = (result.annotations ?? [])
      .compactMap {
        $0.absoluteSchemaLocation?.fragment(percentEncoded: false)
          .map {
            $0.unicodeScalars.map(\.value)
          }
      }
    #expect(Set(scalarFragments) == Set([[47, 233], [47, 101, 769]]))
  }

  @Test(arguments: [
    ##"{"$defs":{"value":{"type":"integer"}},"items":{"$ref":"#/$defs/value"}}"##,
    ##"{"$defs":{"node":{"properties":{"next":{"$ref":"#/$defs/node"}}}},"$ref":"#/$defs/node"}"##,
  ])
  func retainedResultsDoNotKeepThePreparedResourceGraphAlive(source: String) throws {
    #if DEBUG
      weak var identity: PreparedResourceIdentity?
      func makeResults() throws -> [ValidationResult] {
        let validator = try Validator.compile(schemaText: source)
        #expect(validator.hasBoundReferenceDiagnostics)
        identity = validator.preparedRootIdentityForTests
        #expect(identity != nil)
        let inputs: [JSONValue] = [[1], ["next": [:]]]
        return withoutPackageLocks {
          (0 ..< 32).map { validator.validate(inputs[$0 % inputs.count]) }
        }
      }

      let results = try makeResults()
      #expect(results.count == 32)
      #expect(identity == nil)
    #endif
  }

  @Test(arguments: [
    ##"{"$id":"https://example.test/tree","$dynamicAnchor":"node","properties":{"value":{"type":"integer"},"next":{"$dynamicRef":"#node"}}}"##,
    ##"{"$defs":{"value":{"$anchor":"value","type":"integer"}},"$dynamicRef":"#value"}"##,
    ##"{"$defs":{"value":{"$anchor":"value","type":"integer"}},"$ref":"#value"}"##,
    ##"{"$defs":{"item":{"$dynamicAnchor":"value","type":"integer"}},"$dynamicRef":"#value"}"##,
    ##"{"$dynamicAnchor":"node","$dynamicRef":"#node"}"##,
  ])
  func localNamedAndDynamicBookendsMatchLegacyWithoutLocks(source: String) async throws {
    let validator = try Validator.compile(schemaText: source)
    let legacy = try Schema(instance: source)
    #expect(validator.hasBoundReferenceDiagnostics)
    let inputs: [JSONValue] = [
      1, "wrong", [:], ["value": 1, "next": ["value": 2]],
      ["next": ["value": "wrong"]], ["value": "wrong"],
    ]
    let expected = inputs.map { legacy.validate($0) }
    try await withThrowingTaskGroup(of: Void.self) { group in
      for worker in 0 ..< 8 {
        group.addTask { () throws -> Void in
          for iteration in 0 ..< 8 {
            let index = (worker + iteration) % inputs.count
            let actual = withoutPackageLocks { validator.validate(inputs[index]) }
            #expect(actual == expected[index])
            #expect(annotations(actual) == annotations(expected[index]))
            #expect(
              try actual.renderedOutput(level: .verbose)
                == expected[index].renderedOutput(level: .verbose)
            )
            #expect(
              withoutPackageLocks { validator.isValid(inputs[index]) } == expected[index].isValid
            )
          }
        }
      }
      try await group.waitForAll()
    }
  }

  @Test func rebasingRelativeRootDynamicIdentifierIsNotAdmitted() throws {
    let raw = try JSONValue.parse(
      ##"{"$id":"relative/tree","$dynamicAnchor":"node","properties":{"next":{"$dynamicRef":"#node"}}}"##
    )
    let baseURI = URL(string: "https://example.test/root")!
    let validator = try Validator.compile(raw, baseURI: baseURI)
    let legacy = try Schema(
      rawSchema: raw,
      context: .init(dialect: .draft2020_12),
      baseURI: baseURI
    )
    #expect(!validator.hasLockFreeDiagnostics)
    #expect(validator.validate(["next": [:]]) == legacy.validate(["next": [:]]))
  }

  @Test func boundReferenceFailuresAndLoopsPreserveOperationalSemantics() throws {
    let loop = try Validator.compile(schemaText: ##"{"$ref":"#"}"##)
    let unresolved = try Validator.compile(schemaText: ##"{"$ref":"#/$defs/unknown"}"##)
    let dynamic = try Validator.compile(
      schemaText: ##"{"$dynamicAnchor":"node","properties":{"next":{"$dynamicRef":"#node"}}}"##
    )
    #expect(loop.hasLockFreeDiagnostics)
    #expect(unresolved.hasLockFreeDiagnostics)
    #expect(dynamic.hasLockFreeDiagnostics)
    #expect(!withoutPackageLocks { loop.validate(1) }.isEvaluationComplete)
    let unresolvedResult = withoutPackageLocks { unresolved.validate(1) }
    #expect(!unresolvedResult.isValid)
    #expect(unresolvedResult.errors?.first?.keyword == "$ref")
    // Preserve the existing deferred-reference error contract.
    let legacy = try Schema(instance: ##"{"$ref":"#/$defs/unknown"}"##)
    #expect(unresolvedResult == legacy.validate(1))
    #expect(withoutPackageLocks { dynamic.validate(["next": [:]]) }.isValid)
    let embedded = try Validator.compile(
      schemaText:
        ##"{"$id":"https://example.test/root","$dynamicAnchor":"node","properties":{"next":{"$id":"child","$dynamicRef":"#node"}}}"##
    )
    #expect(!embedded.hasLockFreeDiagnostics)
  }
}
