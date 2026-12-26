import Foundation
import Testing

@testable import JSONSchema

struct EvaluationIsolationTests {
  @Test func dynamicScopeKeepsContextsApart() throws {
    func schema(_ name: String, in context: Context) throws -> ObjectSchema {
      let schema = try Schema(
        rawSchema: ["$id": .string("https://example.com/\(name)"), "$dynamicAnchor": "item"],
        context: context
      )
      return try #require(schema.schema as? ObjectSchema)
    }
    let context = Context(dialect: .draft2020_12)
    let other = Context(dialect: .draft2020_12)
    let outer = try schema("outer", in: context)
    let inner = try schema("inner", in: context)
    let foreign = try schema("foreign", in: other)

    var scope = DynamicScope()
    _ = scope.enter(foreign)
    #expect(scope.anchor(named: "item", in: context) == nil)
    let mark = scope.enter(outer)
    let count = scope.count
    _ = scope.enter(inner)
    #expect(scope.anchor(named: "item", in: context)?.anchor.baseURI == outer.uri)
    #expect(scope.anchor(named: "item", in: other)?.anchor.baseURI == foreign.uri)
    #expect(!scope.hasNewAnchors(in: context, since: count))
    #expect(scope.hasNewAnchors(in: context, since: 1))

    scope.leave(to: mark)
    #expect(scope.anchor(named: "item", in: context) == nil)
    #expect(scope.anchor(named: "item", in: other)?.anchor.baseURI == foreign.uri)
  }

  @Test(arguments: [true, false])
  func reentrantValidationStartsFreshAndRestoresOuterScope(validInstance: Bool) throws {
    let validator = ReentrantFormatValidator()
    let schema = try Schema(
      instance: """
        {
          "$id": "https://example.com/reentrant/main",
          "properties": {
            "numbers": { "$ref": "numberList" },
            "strings": { "$ref": "stringList" }
          },
          "$defs": {
            "genericList": {
              "$id": "genericList",
              "allOf": [
                { "properties": { "gate": { "format": "reentrant" } } },
                { "properties": { "list": { "items": { "$dynamicRef": "#item" } } } }
              ],
              "$defs": { "item": { "$dynamicAnchor": "item" } }
            },
            "numberList": {
              "$id": "numberList",
              "$defs": { "item": { "$dynamicAnchor": "item", "type": "number" } },
              "$ref": "genericList"
            },
            "stringList": {
              "$id": "stringList",
              "$defs": { "item": { "$dynamicAnchor": "item", "type": "string" } },
              "$ref": "genericList"
            }
          }
        }
        """,
      formatValidators: [validator]
    )
    let outer: JSONValue = ["numbers": ["gate": "reenter", "list": [1]]]
    let inner: JSONValue = ["strings": ["list": [validInstance ? "value" : 2]]]
    let baseline = schema.evaluate(outer)
    let innerBaseline = schema.validate(inner)
    #expect(baseline.result.isValid)
    #expect(innerBaseline.isValid == validInstance)

    validator.operation.withLock { operation in
      operation = {
        #expect(schema.validate(inner) == innerBaseline)
        #expect(schema.evaluate(inner).result == innerBaseline)
        return true
      }
    }
    defer { validator.operation.withLock { $0 = nil } }

    #expect(schema.validate(outer) == baseline.result)
    let evaluation = schema.evaluate(outer)
    #expect(evaluation.result == baseline.result)
    // Reentrant public calls are not descendants of the outer projection.
    #expect(evaluationNodes(evaluation) == evaluationNodes(baseline))
  }

  @Test func recursiveConditionalDoesNotOverwriteItsParent() throws {
    let schema = try Schema(
      instance: """
        {
          "if": { "type": "object" },
          "then": { "properties": { "child": { "$ref": "#" } } },
          "else": { "type": "string" }
        }
        """
    )
    #expect(schema.validate(["child": "leaf"]).isValid)
    let invalid = schema.validate(["child": 1])
    #expect(!invalid.isValid)
    #expect(invalid.errors?.map(\.keyword) == ["then"])
  }

  @Test(arguments: [true, false])
  func remoteContainsMetadataIsLocalToItsSchema(zeroFirst: Bool) throws {
    let schema = try Schema(
      rawSchema: [
        "properties": [
          "optional": ["$ref": "https://example.com/optional"],
          "required": ["$ref": "https://example.com/required"],
        ]
      ],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: [
          "https://example.com/optional": ["contains": false, "minContains": 0],
          "https://example.com/required": ["contains": false],
        ]
      )
    )
    let optional: JSONValue = ["optional": [1]]
    let required: JSONValue = ["required": [1]]
    if zeroFirst {
      #expect(schema.validate(optional).isValid)
    } else {
      #expect(!schema.validate(required).isValid)
    }
    #expect(schema.validate(optional).isValid)
    let invalid = schema.validate(required)
    #expect(!invalid.isValid)
    let referenceError = try #require(invalid.errors?.first?.errors?.first)
    #expect(referenceError.keyword == "$ref")
    #expect(
      referenceError.errors?.first?.keywordLocation.description
        == "#/properties/required/$ref/contains"
    )
  }

  @Test func vocabulariesOnlyLimitSchemasInsideTheirOwn() throws {
    let metaSchemas: [String: JSONValue] = [
      "https://example.com/core-only": [
        "$vocabulary": ["https://json-schema.org/draft/2020-12/vocab/core": true]
      ]
    ]
    let shared = Context(dialect: .draft2020_12, remoteSchema: metaSchemas)
    func accepts(_ instance: JSONValue, schema: String, context: Context) throws -> Bool {
      try Schema(rawSchema: JSONValue.parse(schema), context: context).validate(instance).isValid
    }
    let limited = ##"""
      {
        "$schema": "https://example.com/core-only",
        "type": "string",
        "$defs": {"string": {"type": "string"}}
      }
      """##
    #expect(try accepts(1, schema: limited, context: shared))
    #expect(try !accepts(1, schema: #"{"type": "string"}"#, context: shared))

    // References apply the keywords of their target even if it is inside a limited schema.
    for (reference, isValid) in [
      ("#/$defs/limited", true), ("#/$defs/limited/$defs/string", false),
    ] {
      let schema = """
        {"$ref": "\(reference)", "$defs": {"limited": \(limited)}}
        """
      let context = Context(dialect: .draft2020_12, remoteSchema: metaSchemas)
      #expect(try accepts(1, schema: schema, context: context) == isValid)
    }
  }

  private func evaluationNodes(_ evaluation: SchemaEvaluation) -> [ValidationResult] {
    [evaluation.result] + evaluation.children.flatMap(evaluationNodes)
  }
}

private final class ReentrantFormatValidator: FormatValidator {
  let formatName = "reentrant"
  let operation = LockIsolated<(@Sendable () -> Bool)?>(nil)

  func validate(_ value: String) -> Bool {
    let callback = operation.withLock { $0 }
    return callback?() ?? true
  }
}
