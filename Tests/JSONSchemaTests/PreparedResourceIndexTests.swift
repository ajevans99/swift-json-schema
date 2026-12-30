import Foundation
import Testing

@testable import JSONSchema

struct PreparedResourceIndexTests {
  private let alias = "https://mirror.example.com/retrieval"
  private let canonical = "https://example.com/canonical"
  private let nested = "https://example.com/child"

  private var remote: JSONValue {
    ["$id": .string(canonical), "type": "string"]
  }

  @Test func canonicalIdResolvesBeforeAnyRetrievalAliasIsEvaluated() throws {
    let validator = try Validator.compile(
      ["$ref": .string(canonical)],
      remoteSchemas: [alias: remote]
    )
    for _ in 0 ..< 2 {
      let result = validator.validate("good")
      #expect(result.isValid)
      #expect(validator.isValid("good"))
      #expect(!validator.validate(1).isValid)
    }
  }

  @Test(arguments: [false, true])
  func referenceOrderDoesNotChangeValidity(aliasFirst: Bool) throws {
    let urls = aliasFirst ? [alias, canonical] : [canonical, alias]
    let references = urls.map { JSONValue.object(["$ref": .string($0)]) }
    let validator = try Validator.compile(
      ["allOf": .array(references)],
      remoteSchemas: [alias: remote]
    )
    // The old lazy identifier registration made the first call fail and the
    // second succeed, even with exactly the same instance.
    let cold = validator.validate("good")
    #expect(cold.isValid)
    let warm = validator.validate("good")
    #expect(warm.isValid)
    #expect(validator.isValid("good"))
    #expect(try cold.renderedOutput(level: .verbose) == warm.renderedOutput(level: .verbose))
  }

  @Test func directNestedIdAndItsAnchorResolveWithoutLoadingTheParent() throws {
    let validator = try Validator.compile(
      ["$ref": .string(nested + "#text")],
      remoteSchemas: [
        alias: [
          "$id": .string(canonical),
          "$defs": [
            "child": [
              "$id": "child",
              "$defs": ["text": ["$anchor": "text", "type": "string"]],
            ]
          ],
        ]
      ]
    )
    #expect(validator.validate("good").isValid)
    #expect(validator.isValid("good"))
    let result = validator.validate(1)
    #expect(!result.isValid)
    let error = try #require(result.errors?.first?.errors?.first)
    #expect(error.keyword == "type")
    #expect(error.absoluteKeywordLocation?.absoluteString == nested + "#/$defs/text/type")
  }

  @Test func recursiveExternalResourceMayBeEnteredThroughItsCanonicalId() throws {
    let validator = try Validator.compile(
      ["$ref": .string(canonical)],
      remoteSchemas: [
        alias: [
          "$id": .string(canonical),
          "type": "object",
          "properties": ["value": ["type": "integer"], "next": ["$ref": "#"]],
        ]
      ]
    )
    let good: JSONValue = ["value": 1, "next": ["value": 2]]
    let bad: JSONValue = ["value": 1, "next": ["value": "wrong"]]
    #expect(validator.validate(good).isValid)
    #expect(validator.isValid(good))
    let result = validator.validate(bad)
    #expect(!result.isValid)
    #expect(result.isEvaluationComplete)
    #expect(!validator.isValid(bad))
  }

  @Test func independentlyScheduledColdValidationsDoNotNeedAliasWarmup() async throws {
    let validator = try Validator.compile(
      ["allOf": [["$ref": .string(canonical)], ["$ref": .string(alias)]]],
      remoteSchemas: [alias: remote]
    )
    await withTaskGroup(of: Bool.self) { group in
      for index in 0 ..< 32 {
        group.addTask {
          let valid = index.isMultiple(of: 2)
          let instance: JSONValue = valid ? "good" : 1
          return validator.validate(instance).isValid == valid
            && validator.isValid(instance) == valid
        }
      }
      for await matched in group { #expect(matched) }
    }
  }

  @Test func conflictingResourceIdsCannotBeSelectedByEvaluationOrder() throws {
    let conflictingAlias = "https://mirror.example.com/other"
    let documents: [String: JSONValue] = [
      alias: remote,
      conflictingAlias: ["$id": .string(canonical), "type": "integer"],
    ]
    for alias in [alias, conflictingAlias] {
      let validator = try Validator.compile(
        [
          "allOf": [
            ["$ref": .string(alias)],
            ["$ref": .string(canonical)],
          ]
        ],
        remoteSchemas: documents
      )
      for _ in 0 ..< 2 {
        let result = validator.validate("good")
        #expect(!result.isValid)
        #expect(!validator.isValid("good"))
        #expect(
          leaves(result.errors ?? [])
            .contains {
              $0.message.contains("Ambiguous schema resource ID")
            }
        )
      }
    }
  }

  @Test func unreachableInvalidDocumentsAndMissingReferencesStayDeferred() throws {
    let validator = try Validator.compile(
      [
        "properties": [
          "missing": ["$ref": "https://example.com/not-supplied"],
          "bad": ["$ref": .string(alias)],
        ]
      ],
      remoteSchemas: [alias: 42]
    )
    #expect(validator.validate([:]).isValid)
    let missing = validator.validate(["missing": "anything"])
    #expect(!missing.isValid)
    #expect(leaves(missing.errors ?? []).contains { $0.message.contains("Unable to resolve") })
    #expect(!validator.validate(["bad": 1]).isValid)
  }

  @Test func identicalDocumentsMayBeSuppliedUnderTwoRetrievalAliases() throws {
    let validator = try Validator.compile(
      ["$ref": .string(canonical)],
      remoteSchemas: [
        alias: remote,
        "https://mirror.example.com/duplicate": remote,
      ]
    )
    #expect(validator.validate("ok").isValid)
    #expect(!validator.isValid(1))
  }

  @Test(arguments: [false, true])
  func identicalNestedSchemasAtDifferentPointersAreNotTheSameResource(external: Bool) throws {
    let embedded: JSONValue = ["$id": .string(canonical), "type": "string"]
    let parent: JSONValue = [
      "$defs": ["a": embedded, "b": embedded]
    ]
    let validator =
      if external {
        try Validator.compile(["$ref": .string(canonical)], remoteSchemas: [alias: parent])
      } else {
        try Validator.compile([
          "$defs": ["a": embedded, "b": embedded], "$ref": .string(canonical),
        ])
      }
    let result = validator.validate("ok")
    #expect(!result.isValid)
    #expect(!validator.isValid("ok"))
    #expect(
      leaves(result.errors ?? []).contains { $0.message.contains("Ambiguous schema resource ID") }
    )
  }

  @Test func matchingSubtreeInDistinctPhysicalDocumentsIsAmbiguous() throws {
    let embedded: JSONValue = ["$id": .string(canonical), "type": "string"]
    let validator = try Validator.compile(
      ["$ref": .string(canonical)],
      remoteSchemas: [
        alias: ["$defs": ["entry": embedded], "description": "first"],
        "https://mirror.example.com/second": [
          "$defs": ["entry": embedded], "description": "second",
        ],
      ]
    )
    let result = validator.validate("ok")
    #expect(!result.isValid)
    #expect(
      leaves(result.errors ?? []).contains { $0.message.contains("Ambiguous schema resource ID") }
    )
  }

  @Test func anIdentifierInsideInstanceDataDoesNotBecomeAResource() throws {
    let validator = try Validator.compile(
      ["$ref": .string(canonical)],
      remoteSchemas: [alias: ["const": ["$id": .string(canonical)]]]
    )
    let result = validator.validate([:])
    #expect(!result.isValid)
    #expect(leaves(result.errors ?? []).contains { $0.message.contains("Unable to resolve") })
  }

  @Test func aCanonicalAliasCannotShadowAnotherPhysicalRetrievalUri() throws {
    let validator = try Validator.compile(
      ["$ref": .string(canonical)],
      remoteSchemas: [
        alias: remote,
        canonical: ["type": "integer"],
      ]
    )
    for instance in ["ok" as JSONValue, 1] {
      let result = validator.validate(instance)
      #expect(!result.isValid)
      #expect(
        leaves(result.errors ?? []).contains { $0.message.contains("Ambiguous schema resource ID") }
      )
    }
  }

  private func leaves(_ errors: [ValidationError]) -> [ValidationError] {
    errors.flatMap { error in
      if let nested = error.errors, !nested.isEmpty { return leaves(nested) }
      return [error]
    }
  }
}
