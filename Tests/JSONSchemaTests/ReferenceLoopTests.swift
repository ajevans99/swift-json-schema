import Foundation
import Testing

@testable import JSONSchema

struct ReferenceLoopTests {
  @Test(arguments: [
    ##"{"$ref":"#"}"##,
    ##"{"$dynamicRef":"#"}"##,
    ##"{"$dynamicAnchor":"node","$dynamicRef":"#node"}"##,
    ##"{"$id":"https://example.com/loop","$ref":"https://example.com/loop"}"##,
    ##"{"$defs":{"a":{"$ref":"#/$defs/b"},"b":{"$ref":"#/$defs/a"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"$ref":"#"}},"$ref":"#/$defs/a"}"##,
    ##"{"allOf":[{"$ref":"#"}]}"##,
    ##"{"anyOf":[true,{"$ref":"#"}]}"##,
    ##"{"oneOf":[true,{"$ref":"#"}]}"##,
    ##"{"not":{"$ref":"#"}}"##,
    ##"{"not":{"not":{"$ref":"#"}}}"##,
    ##"{"if":{"$ref":"#"},"then":false,"else":true}"##,
    ##"{"if":true,"then":{"$ref":"#"}}"##,
    ##"{"dependentSchemas":{"next":{"$ref":"#"}}}"##,
    ##"{"$schema":"http://json-schema.org/draft-07/schema#","dependencies":{"next":{"$ref":"#"}}}"##,
  ])
  func loopsAreReportedAsIncompleteEvaluation(source: String) throws {
    let schema = try Schema(instance: source)
    let instance: JSONValue = ["next": 1]
    let result = schema.validate(instance)
    #expect(!result.isValid)
    #expect(!result.isEvaluationComplete)
    let failures = leaves(try #require(result.evaluationErrors))
    #expect(failures.count == 1)
    #expect(failures.allSatisfy { ["$ref", "$dynamicRef"].contains($0.keyword) })
    #expect(failures.allSatisfy { $0.message.contains("infinite reference loop") })
    #expect(schema.validate(instance) == result)
    #expect(!schema.evaluate(instance).result.isEvaluationComplete)
  }

  @Test func loopReportsTheReferenceThatCloses() throws {
    let schema = try Schema(
      instance: ##"""
        {
          "properties": {"child": {"$ref": "#/$defs/a"}},
          "$defs": {"a": {"$ref": "#/$defs/b"}, "b": {"allOf": [{"$ref": "#/$defs/a"}]}}
        }
        """##
    )
    let result = schema.validate(["child": 1])
    let failures = try #require(result.evaluationErrors)
    let failure = try #require(leaves(failures).first)
    #expect(
      failure.message == "Cannot evaluate '$ref': '#/$defs/a' is an infinite reference loop"
    )
    #expect(failure.instanceLocation == "/child")
    #expect(failure.keywordLocation == "/properties/child/$ref/$ref/allOf/0/$ref")
    #expect(failure.absoluteKeywordLocation?.fragment == "/$defs/b/allOf/0/$ref")
    #expect(try result.renderedOutput(level: .flag) == false)

    // The loop is only reached through `child`.
    #expect(schema.validate(["other": 1]).isValid)
  }

  @Test func remoteSchemasCanLoopThroughEachOther() throws {
    let schema = try Schema(
      rawSchema: ["$ref": "https://example.com/a"],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: [
          "https://example.com/a": ["$ref": "https://example.com/b"],
          "https://example.com/b": ["$ref": "https://example.com/a"],
        ]
      )
    )
    #expect(!schema.validate(1).isEvaluationComplete)
  }

  @Test func denselyConnectedLoopsStopAtTheFirstOne() throws {
    let names = (0 ..< 24).map { "s\($0)" }
    let definitions = names.map { name in
      let references = names.filter { $0 != name }.map { ##"{"$ref":"#/$defs/\##($0)"}"## }
      return #""\#(name)":{"anyOf":[\#(references.joined(separator: ","))]}"#
    }
    let schema = try Schema(
      instance: ##"{"$ref":"#/$defs/s0","$defs":{\##(definitions.joined(separator: ","))}}"##
    )
    #expect(!schema.validate(1).isEvaluationComplete)
  }

  @Test(arguments: [
    (#"{"value":1,"next":{"value":2,"next":{"value":3}}}"#, true),
    (#"{"value":1,"next":{"value":2,"next":{"value":"3"}}}"#, false),
    (#"{"value":1,"next":{"value":1,"next":{"value":1}}}"#, true),
  ])
  func recursionIntoTheInstanceIsNotALoop(source: String, isValid: Bool) throws {
    for reference in [##""$ref":"#""##, ##""$dynamicRef":"#node""##] {
      let schema = try Schema(
        instance: #"""
          {
            "$dynamicAnchor": "node",
            "properties": {"value": {"type": "integer"}, "next": {\#(reference)}}
          }
          """#
      )
      let result = schema.validate(try JSONValue.parse(source))
      #expect(result.isValid == isValid)
      #expect(result.isEvaluationComplete)
    }
  }

  @Test func sameTargetMayApplyTwiceToOneInstance() throws {
    let schema = try Schema(
      instance: ##"""
        {
          "$defs": {
            "text": {"type": "string"},
            "short": {"$ref": "#/$defs/text", "maxLength": 3}
          },
          "allOf": [{"$ref": "#/$defs/text"}, {"$ref": "#/$defs/short"}, {"$ref": "#/$defs/text"}]
        }
        """##
    )
    #expect(schema.validate("abc").isValid)
    let result = schema.validate("abcd")
    #expect(!result.isValid)
    #expect(result.isEvaluationComplete)
  }

  /// Property names are checked at the location of the property they name.
  @Test func propertyNamesMayReferToTheirOwnSchema() throws {
    let schema = try Schema(
      instance: ##"""
        {
          "maxLength": 3,
          "propertyNames": {"$ref": "#"},
          "additionalProperties": {"$ref": "#"}
        }
        """##
    )
    #expect(schema.validate(["a": ["a": "a"]]).isValid)
    let result = schema.validate(["a": ["long": "a"]])
    #expect(!result.isValid)
    #expect(result.isEvaluationComplete)
  }

  /// The first visit to `/base` resolves `#item` to the failing default. By the second visit,
  /// `/override` has supplied its own `#item`, so the recursion ends.
  @Test func newDynamicAnchorCanEndTheRecursion() throws {
    let schema = try Schema(
      rawSchema: ["$ref": "https://example.com/base"],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: [
          "https://example.com/base": [
            "$id": "https://example.com/base",
            "if": ["$dynamicRef": "https://example.com/default#item"],
            "else": ["$ref": "https://example.com/override"],
          ],
          "https://example.com/default": [
            "$id": "https://example.com/default",
            "$defs": ["item": ["$dynamicAnchor": "item", "not": [:]]],
          ],
          "https://example.com/override": [
            "$id": "https://example.com/override",
            "$ref": "https://example.com/base",
            "$defs": ["item": ["$dynamicAnchor": "item"]],
          ],
        ]
      )
    )
    let result = schema.validate(1)
    #expect(result.isValid)
    #expect(result.isEvaluationComplete)
  }

  @Test func concurrentValidationsDoNotShareLoops() async throws {
    let schema = try Schema(
      instance:
        ##"{"properties":{"next":{"$ref":"#"},"loop":{"$ref":"#/$defs/loop"}},"$defs":{"loop":{"$ref":"#/$defs/loop"}}}"##
    )
    await withTaskGroup(of: Bool.self) { group in
      for index in 0 ..< 64 {
        group.addTask {
          let loops = index.isMultiple(of: 2)
          let result = schema.validate(["next": ["next": loops ? ["loop": 1] : [:]]])
          return result.isValid != loops && result.isEvaluationComplete != loops
        }
      }
      for await isExpected in group { #expect(isExpected) }
    }
  }

  private func leaves(_ errors: [ValidationError]) -> [ValidationError] {
    errors.flatMap { error in
      if let children = error.errors, !children.isEmpty {
        return leaves(children)
      }
      return [error]
    }
  }
}
