import Foundation
import JSONSchema
import Testing

/// Resolving a reference can load documents and add anchors to the context, which may change where
/// other references lead from then on. A result has to describe the evaluation that it is from,
/// even though its errors are only worked out later.
struct ChangingContextTests {
  /// A document with a schema inside that references only find once the document has been loaded.
  private let common: JSONValue = [
    "$id": "https://example.com/common",
    "$defs": ["address": ["$id": "https://example.com/address", "type": "object"]],
  ]
  private let list: JSONValue = [
    "$id": "https://example.com/list",
    "items": ["$dynamicRef": "#item"],
    "$defs": ["item": ["$dynamicAnchor": "item", "type": "string"]],
  ]

  private func expectErrors(_ result: ValidationResult, _ keywords: [String]) {
    #expect(!result.isValid)
    var found: [String] = []
    func collect(_ errors: [ValidationError]) {
      for error in errors {
        found.append(error.keyword)
        collect(error.errors ?? [])
      }
    }
    collect(result.errors ?? [])
    #expect(found == keywords)
    #expect(result.isEvaluationComplete)
  }

  @Test func referencesThatFailBeforeAnotherOneLoadsTheirDocument() throws {
    let schema = try Schema(
      rawSchema: [
        "oneOf": [
          [
            "properties": [
              "billing": ["$ref": "https://example.com/address"],
              "shipping": ["$ref": "https://example.com/common"],
            ]
          ]
        ]
      ],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: ["https://example.com/common": common]
      )
    )
    let first = schema.validate(["billing": [:], "shipping": [:]])
    let second = schema.validate(["billing": [:], "shipping": [:]])
    let third = schema.validate(["billing": 1, "shipping": [:]])
    expectErrors(first, ["oneOf", "properties", "$ref"])
    #expect(second.isValid)
    #expect(second.errors == nil)
    expectErrors(third, ["oneOf", "properties", "$ref", "type"])
  }

  @Test func documentsThatAreAddedToTheContextLater() throws {
    let context = Context(dialect: .draft2020_12)
    let schema = try Schema(
      rawSchema: ["additionalProperties": ["$ref": "https://example.com/address"]],
      context: context,
      baseURI: #require(URL(string: "https://example.com/order"))
    )
    let before = schema.validate(["billing": [:]])
    _ = try Schema(
      rawSchema: common,
      context: context,
      baseURI: #require(URL(string: "https://example.com/common"))
    )
    let after = schema.validate(["billing": [:]])
    expectErrors(before, ["additionalProperties", "$ref"])
    #expect(after.isValid)
    #expect(after.errors == nil)
  }

  /// `parts` isn't a keyword, so the anchor inside it is only known once a reference leads there.
  @Test func anchorsThatAreFoundLater() throws {
    let schema = try Schema(
      rawSchema: [
        "$id": "https://example.com/root",
        "properties": [
          "list": ["$ref": "https://example.com/list"], "part": ["$ref": "#/parts/item"],
        ],
        "parts": ["item": ["$dynamicAnchor": "item", "type": "integer"]],
      ],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: ["https://example.com/list": list]
      )
    )
    let numbersBefore = schema.validate(["list": [1]])
    let stringsBefore = schema.validate(["list": ["a"]])
    #expect(schema.validate(["part": 1]).isValid)
    let numbersAfter = schema.validate(["list": [1]])
    let stringsAfter = schema.validate(["list": ["a"]])

    expectErrors(numbersBefore, ["properties", "$ref", "items", "$dynamicRef", "type"])
    #expect(stringsBefore.isValid)
    #expect(stringsBefore.errors == nil)
    #expect(numbersAfter.isValid)
    #expect(numbersAfter.errors == nil)
    expectErrors(stringsAfter, ["properties", "$ref", "items", "$dynamicRef", "type"])
  }

  /// Schemas that an evaluation is in already don't gain the anchors that it finds.
  @Test func anchorsThatAreFoundInTheSameSchema() throws {
    let schema = try Schema(
      rawSchema: [
        "$id": "https://example.com/root",
        "$ref": "#/parts/item",
        "$dynamicRef": "https://example.com/list#item",
        "parts": ["item": ["$dynamicAnchor": "item", "type": "integer"]],
      ],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: ["https://example.com/list": list]
      )
    )
    let before = schema.validate(1)
    let after = schema.validate(1)
    expectErrors(before, ["$dynamicRef", "type"])
    #expect(after.isValid)
    #expect(after.errors == nil)
  }

  /// The first branch is enough, but the anchor in the other one changes what comes after it.
  @Test func anchorsInUnnecessaryBranches() throws {
    let schema = try Schema(
      rawSchema: [
        "$id": "https://example.com/root",
        "allOf": [
          ["anyOf": [true, ["$ref": "#/parts/item"]]], ["$ref": "https://example.com/list"],
        ],
        "parts": ["item": ["$dynamicAnchor": "item", "type": "integer"]],
      ],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: ["https://example.com/list": list]
      )
    )
    #expect(schema.validate([1]).isValid)
    expectErrors(
      schema.validate(["a"]),
      ["allOf", "$ref", "items", "$dynamicRef", "type"]
    )
  }

  /// The schemas have no identifier, so they share the anchors of the default one.
  @Test func anchorsOfAnotherSchema() throws {
    let context = Context(
      dialect: .draft2020_12,
      remoteSchema: ["https://example.com/list": list]
    )
    let schema = try Schema(rawSchema: ["$ref": "https://example.com/list"], context: context)
    let before = schema.validate([1])
    _ = try Schema(rawSchema: ["$dynamicAnchor": "item"], context: context)
    let after = schema.validate([1])
    expectErrors(before, ["$ref", "items", "$dynamicRef", "type"])
    // The anchor now leads to the root of the first schema, which allows anything but lists.
    #expect(after.isValid)
    #expect(after.errors == nil)
  }

  /// The type is wrong already, but errors also have to say what the reference meant back then.
  @Test func errorsThatAreReadAfterADocumentWasAdded() throws {
    let context = Context(dialect: .draft2020_12)
    let schema = try Schema(
      rawSchema: ["$ref": "https://example.com/address", "type": "string"],
      context: context,
      baseURI: #require(URL(string: "https://example.com/order"))
    )
    let result = schema.validate(1)
    _ = try Schema(
      rawSchema: common,
      context: context,
      baseURI: #require(URL(string: "https://example.com/common"))
    )
    expectErrors(result, ["$ref", "type"])
    expectErrors(schema.validate(1), ["$ref", "type", "type"])
  }

  /// `parts` isn't a keyword, so the anchor inside it is only known once a reference leads there.
  @Test func anchorsThatAreFoundByInvalidInstances() throws {
    let schema = try Schema(
      rawSchema: [
        "required": ["id"],
        "properties": ["name": ["$ref": "#name"], "alias": ["$ref": "#/parts/name"]],
        "parts": ["name": ["$anchor": "name", "type": "string"]],
      ],
      context: Context(dialect: .draft2020_12)
    )
    #expect(!schema.validate(["id": 1, "name": "a"]).isValid)
    #expect(!schema.validate(["alias": "a"]).isValid)
    #expect(schema.validate(["id": 1, "name": "a"]).isValid)
    expectErrors(schema.validate(["name": 1]), ["properties", "$ref", "type", "required"])
  }

  /// The first anchor is already known, but a reference has to lead to the second one with its name
  /// before that is a dynamic one. Both schemas have the same default URL.
  @Test(arguments: [true, false])
  func anchorsWithTheSameName(isInAnotherSchema: Bool) throws {
    let context = Context(dialect: .draft2020_12)
    let anchor: JSONValue = ["first": ["$anchor": "name", "type": "integer"]]
    let schema = try Schema(
      rawSchema: [
        "properties": [
          "a": ["type": "string"],
          "b": ["$ref": "#/parts/b"],
          "c": ["$dynamicRef": "#name"],
        ],
        "$defs": isInAnotherSchema ? ["first": ["type": "integer"]] : anchor,
        "parts": ["b": ["$dynamicAnchor": "name", "type": "boolean"]],
      ],
      context: context
    )
    if isInAnotherSchema { _ = try Schema(rawSchema: ["$defs": anchor], context: context) }
    #expect(!schema.validate(["a": 1]).isValid)
    #expect(!schema.validate(["a": 1, "b": true]).isValid)
    expectErrors(schema.validate(["c": 1]), ["properties", "$dynamicRef", "type"])
  }

  /// The outcome is clear before the references, so that only the errors need them. Following the
  /// first one must not make the anchor known that came later.
  @Test func errorsThatNeedAReferenceForTheFirstTime() throws {
    let context = Context(dialect: .draft2020_12)
    let schema = try Schema(
      rawSchema: [
        "properties": [
          "a": ["type": "string"],
          "b": ["$ref": "#/parts/b"],
          "c": ["$dynamicRef": "#name"],
        ],
        "$defs": ["name": ["$anchor": "name", "type": "integer"]],
        "parts": ["b": ["type": "boolean"]],
      ],
      context: context
    )
    #expect(!schema.validate(["a": 1]).isValid)
    let result = schema.validate(["a": 1, "b": 1, "c": "c"])
    _ = try Schema(rawSchema: ["$dynamicAnchor": "name"], context: context)
    expectErrors(result, ["properties", "type", "$ref", "type", "$dynamicRef", "type"])
    // By now, the reference leads to the root.
    expectErrors(schema.validate(["b": 1, "c": "c"]), ["properties", "$ref", "type"])
  }

  @Test func concurrentEvaluationsDescribeTheirOwnOutcome() async throws {
    for _ in 0 ..< 20 {
      let schema = try Schema(
        rawSchema: [
          "properties": [
            "billing": ["$ref": "https://example.com/address"],
            "shipping": ["$ref": "https://example.com/common"],
          ]
        ],
        context: Context(
          dialect: .draft2020_12,
          remoteSchema: ["https://example.com/common": common]
        )
      )
      await withTaskGroup(of: ValidationResult.self) { group in
        for _ in 0 ..< 8 {
          group.addTask { schema.validate(["billing": [:], "shipping": [:]]) }
        }
        for await result in group { #expect(result.isValid == (result.errors == nil)) }
      }
    }
  }
}
