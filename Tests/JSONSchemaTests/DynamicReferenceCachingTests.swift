import Dispatch
import Foundation
import Testing

@testable import JSONSchema

struct DynamicReferenceCachingTests {
  @Test func staticAnchorTargetIsCachedButDynamicOverridesAreNot() throws {
    let alias = "https://mirror.example.com/common"
    let canonical = "https://example.com/common"
    let context = Context(
      dialect: .draft2020_12,
      remoteSchema: [
        alias: [
          "$id": .string(canonical),
          "$dynamicRef": "#node",
          "$defs": ["fallback": ["$dynamicAnchor": "node", "type": "boolean"]],
        ]
      ]
    )
    func overridingSchema(type: String) throws -> Schema {
      let uri = "https://example.com/\(type)"
      return try Schema(
        rawSchema: [
          "$id": .string(uri),
          "$ref": .string(alias),
          "$defs": ["override": ["$dynamicAnchor": "node", "type": .string(type)]],
        ],
        context: context,
        baseURI: #require(URL(string: uri))
      )
    }
    let numbers = try overridingSchema(type: "integer")
    let strings = try overridingSchema(type: "string")
    let fallback = try Schema(rawSchema: ["$ref": .string(alias)], context: context)
    #expect(numbers.validate(42).isValid)
    #expect(strings.validate("hello").isValid)
    #expect(fallback.validate(true).isValid)

    // Both wrappers reuse the cached remote document and its single dynamic reference.
    // Replacing its base document makes any repeated static anchor resolution fail.
    context.cacheSchema(try Schema(rawSchema: false, context: context), at: canonical)
    for _ in 0 ..< 3 {
      #expect(numbers.validate(42).isValid)
      #expect(!numbers.validate("hello").isValid)
      #expect(strings.validate("hello").isValid)
      #expect(!strings.validate(42).isValid)
      #expect(fallback.validate(true).isValid)
      #expect(!fallback.validate(42).isValid)
    }
  }

  @Test(arguments: [false, true])
  func metaSchemaStaticTargetIsReusedWithoutSharingIndependentContexts(isDynamic: Bool) throws {
    let context = try Dialect.draft2020_12.loadMetaSchema().context
    let reference = Dialect.draft2020_12.rawValue + "#meta"
    let baseURI = try #require(URL(string: "https://example.com/reference"))
    let resolver = ReferenceResolver(
      context: context,
      referenceURI: reference,
      resource: SchemaResource(uri: baseURI)
    )
    let first = try resolver.resolveSchema(isDynamic: isDynamic)
    #expect(first.context !== context)
    for _ in 0 ..< 3 {
      let next = try resolver.resolveSchema(isDynamic: isDynamic)
      #expect(next.context === first.context)
    }

    let independent = ReferenceResolver(
      context: context,
      referenceURI: reference,
      resource: SchemaResource(uri: baseURI)
    )
    let other = try independent.resolveSchema(isDynamic: isDynamic)
    #expect(other.context !== first.context)
  }

  @Test func concurrentColdDynamicReferencesResolveTheirStaticTargetOnce() throws {
    let reference = Dialect.draft2020_12.rawValue + "#meta"
    let resolver = ReferenceResolver(
      context: try Dialect.draft2020_12.loadMetaSchema().context,
      referenceURI: reference,
      resource: SchemaResource(
        uri: try #require(URL(string: "https://example.com/reference"))
      )
    )
    let contexts = LockIsolated<[Context]>([])
    DispatchQueue.concurrentPerform(iterations: 16) { _ in
      do {
        let schema = try resolver.resolveSchema(isDynamic: true)
        contexts.withLock { $0.append(schema.context) }
      } catch {
        Issue.record(error)
      }
    }
    let resolved = contexts.withLock { $0 }
    #expect(resolved.count == 16)
    let first = try #require(resolved.first)
    #expect(resolved.allSatisfy { $0 === first })
  }

  /// The reference leads to an anchor in its own document only if evaluations start there.
  @Test func anchorsOfOtherDocumentsOverrideTheOnesOfTheReferencedDocument() throws {
    let context = Context(dialect: .draft2020_12)
    let tree = try Schema(
      rawSchema: [
        "$dynamicAnchor": "node",
        "type": "object",
        "properties": ["children": ["type": "array", "items": ["$dynamicRef": "#node"]]],
      ],
      context: context,
      baseURI: #require(URL(string: "https://example.com/tree"))
    )
    let strictTree = try Schema(
      rawSchema: ["$dynamicAnchor": "node", "$ref": "tree", "unevaluatedProperties": false],
      context: context,
      baseURI: #require(URL(string: "https://example.com/strict-tree"))
    )
    let extended: JSONValue = ["children": [["children": [], "extra": 1]]]
    for _ in 0 ..< 2 {
      #expect(tree.validate(extended).isValid)
      #expect(!tree.validate(["children": [["children": 1]]]).isValid)
      #expect(!strictTree.validate(extended).isValid)
      #expect(strictTree.validate(["children": [["children": []]]]).isValid)
    }
  }

  /// Where a reference leads can only be shared by evaluations that enter the same resources.
  @Test func evaluationsThatTakeDifferentWaysDoNotShareTargets() throws {
    let schema = try Schema(
      instance: """
        {
          "$id": "https://example.com/main",
          "properties": { "numbers": { "$ref": "numbers" }, "strings": { "$ref": "strings" } },
          "$defs": {
            "list": {
              "$id": "list",
              "items": { "$dynamicRef": "#item" },
              "$defs": { "item": { "$dynamicAnchor": "item" } }
            },
            "numbers": {
              "$id": "numbers",
              "$ref": "list",
              "$defs": { "item": { "$dynamicAnchor": "item", "type": "number" } }
            },
            "strings": {
              "$id": "strings",
              "$ref": "list",
              "$defs": { "item": { "$dynamicAnchor": "item", "type": "string" } }
            }
          }
        }
        """
    )
    for _ in 0 ..< 2 {
      #expect(schema.validate(["numbers": [1]]).isValid)
      #expect(schema.validate(["strings": ["a"]]).isValid)
      #expect(!schema.validate(["numbers": ["a"]]).isValid)
      #expect(!schema.validate(["strings": [1]]).isValid)
      #expect(schema.validate(["numbers": [1], "strings": ["a"]]).isValid)
      #expect(!schema.validate(["strings": ["a"], "numbers": ["a"]]).isValid)
    }
  }

  /// Evaluations only follow these without taking a lock if they are connected. The names are like
  /// the ones of recursive types.
  @Test(arguments: ["node", "Module.Tree", "Module.Outer.Tree-2_a"])
  func referencesToTheRootAreConnected(anchor: String) throws {
    let schema = try Schema(
      instance: """
        {"$dynamicAnchor": "\(anchor)", "items": {"$dynamicRef": "#\(anchor)"}, "type": "array"}
        """
    )
    let items = try #require(schema.schema.subschema(at: [.key("items")]))
    let target = items.connectedTarget(
      of: Keywords.DynamicReference.self,
      from: schema.schema.resource
    )
    #expect(target?.takeUnretainedValue() === schema.schema)
    #expect(!schema.dependsOnDynamicScope)
    #expect(schema.validate([[], [[]]]).isValid)
    #expect(!schema.validate([[], [[1]]]).isValid)
  }

  @Test func loopsOfDynamicReferencesAreNotFailures() throws {
    let schema = try Schema(
      rawSchema: [
        "$dynamicAnchor": "node",
        "anyOf": [["type": "string"], ["not": ["$dynamicRef": "#node"]]],
      ],
      context: Context(dialect: .draft2020_12)
    )
    #expect(!schema.validate(1).isEvaluationComplete)
  }

  @Test func schemasInsideOthersAreCheckedLikeMetaschemasDo() throws {
    let tool = try Schema(
      rawSchema: [
        "properties": [
          "input": ["$ref": .string(Dialect.draft2020_12.rawValue)]
        ]
      ],
      context: Context(dialect: .draft2020_12)
    )
    for _ in 0 ..< 2 {
      #expect(tool.validate(["input": ["properties": ["a": ["type": "string"]]]]).isValid)
      #expect(!tool.validate(["input": ["properties": ["a": ["type": "text"]]]]).isValid)
    }
  }
}
