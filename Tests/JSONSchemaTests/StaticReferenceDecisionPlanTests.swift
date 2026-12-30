import Foundation
import Testing

@testable import JSONSchema

struct StaticReferenceDecisionPlanTests {
  @Test func sharedAcyclicDefinitionsUsePreparedIndices() throws {
    let validator = try Validator.compile(
      schemaText: #"""
        {"$defs":{"base":{"type":"integer","minimum":2},"shared":{"$ref":"#/$defs/base","maximum":8}},
         "properties":{"a":{"$ref":"#/$defs/shared"},"b":{"items":{"$ref":"#/$defs/shared"}}}}
        """#
    )
    #expect(validator.hasPreparedDecisionPlan)
    let cases: [(JSONValue, Bool)] = [
      (["a": 4, "b": [2, 8]], true),
      (["a": 9, "b": [2]], false),
      (["a": 4, "b": [1]], false),
      (["a": 2.5], false),
      ([:], true),
    ]
    for (value, valid) in cases {
      #expect(validator.isValid(value) == valid)
      #expect(validator.validate(value).isValid == valid)
    }
  }

  @Test(arguments: [
    ##"{"$defs":{"a":{"$ref":"#/$defs/a"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"$ref":"#/$defs/b"},"b":{"$ref":"#/$defs/a"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"type":"integer"}},"$ref":"#/$defs/missing"}"##,
    ##"{"$defs":{"a":{"properties":{"b":{"type":"integer"}}}},"$ref":"#/$defs/a/properties/b"}"##,
    ##"{"$defs":{"a":{"$id":"other","type":"integer"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"$dynamicAnchor":"a","type":"integer"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"pattern":"x"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"type":"integer"}},"$id":"other","$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"type":"integer"}},"$schema":"https://json-schema.org/draft/2020-12/schema","$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":false},"not":{"$ref":"#/$defs/missing"}}"##,
  ])
  func unsupportedScopesAndCyclesFallBack(text: String) throws {
    let validator = try Validator.compile(schemaText: text)
    #expect(!validator.hasPreparedDecisionPlan)
    #expect(validator.isValid(4) == validator.validate(4).isValid)
  }

  @Test(arguments: ["", "a/b", "a~b", "0/~1", "0", "01", "a b", "a#b", "a%b", "é", "e\u{301}"])
  func escapedDefinitionNamesUseTheSamePointerIdentity(name: String) throws {
    let pointer = JSONPointer(tokens: ["$defs", name])
    var components = URLComponents()
    components.fragment = pointer.jsonPointerString
    let reference = try #require(components.string)
    let validator = try Validator.compile([
      "$defs": .object([JSONKey(name): ["type": "string"]]),
      "properties": ["x": ["$ref": .string(reference)]],
    ])
    #expect(validator.hasPreparedDecisionPlan)
    #expect(validator.isValid(["x": "ok"]))
    #expect(validator.validate(["x": "ok"]).isValid)
    #expect(!validator.isValid(["x": 42]))
    #expect(!validator.validate(["x": 42]).isValid)
  }

  @Test func canonicallyEquivalentDefinitionNamesRemainDistinct() throws {
    let composed = "é"
    let decomposed = "e\u{301}"
    func reference(_ name: String) throws -> JSONValue {
      var components = URLComponents()
      components.fragment = JSONPointer(tokens: ["$defs", name]).jsonPointerString
      return .string(try #require(components.string))
    }
    let validator = try Validator.compile([
      "$defs": .object([
        JSONKey(composed): ["type": "string"],
        JSONKey(decomposed): ["type": "integer"],
      ]),
      "properties": [
        "s": ["$ref": try reference(composed)],
        "n": ["$ref": try reference(decomposed)],
      ],
    ])
    #expect(validator.hasPreparedDecisionPlan)
    let good: JSONValue = ["s": "ok", "n": 1]
    let bad: JSONValue = ["s": 1, "n": "no"]
    #expect(validator.isValid(good))
    #expect(validator.validate(good).isValid)
    #expect(!validator.isValid(bad))
    #expect(!validator.validate(bad).isValid)
  }

  @Test func directAndEncodedReferencesHaveConsistentURLIdentity() throws {
    let validator = try Validator.compile(
      schemaText: ##"""
        {"$defs":{"a":{"type":"string"},"b":{"type":"integer"}},
         "properties":{"a":{"$ref":"#/$defs/a"},"b":{"$ref":"#/$defs/%62"},
         "alias":{"$ref":"#/$defs/%61"},"last":{"$ref":"#/$defs/b"}}}
        """##
    )
    #expect(validator.hasPreparedDecisionPlan)
    for (value, valid) in [
      (["a": "x", "b": 1, "alias": "y", "last": 2] as JSONValue, true),
      (["a": "x", "b": 1, "alias": 3, "last": 2] as JSONValue, false),
    ] {
      #expect(validator.isValid(value) == valid)
      #expect(validator.validate(value).isValid == valid)
    }
  }

  @Test func preparedGraphIsShareableAcrossTasks() async throws {
    let validator = try Validator.compile(
      schemaText:
        ##"{"$defs":{"entry":{"type":"integer","minimum":0}},"items":{"$ref":"#/$defs/entry"}}"##
    )
    #expect(validator.hasPreparedDecisionPlan)
    await withTaskGroup(of: Bool.self) { group in
      for index in 0 ..< 32 {
        group.addTask {
          let value: JSONValue = [.integer(index), .integer(-index)]
          return validator.isValid(value) == (index == 0)
        }
      }
      for await matched in group { #expect(matched) }
    }
  }
}
