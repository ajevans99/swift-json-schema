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
    ##"{"$defs":{"a":{"$id":"other","type":"integer"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"$dynamicAnchor":"a","type":"integer"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"pattern":"x"}},"$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a/b":{"type":"integer"}},"$ref":"#/$defs/a~1b"}"##,
    ##"{"$defs":{"a":{"type":"integer"}},"$id":"other","$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":{"type":"integer"}},"$schema":"https://json-schema.org/draft/2020-12/schema","$ref":"#/$defs/a"}"##,
    ##"{"$defs":{"a":false},"not":{"$ref":"#/$defs/missing"}}"##,
  ])
  func unsupportedScopesAndCyclesFallBack(text: String) throws {
    let validator = try Validator.compile(schemaText: text)
    #expect(!validator.hasPreparedDecisionPlan)
    #expect(validator.isValid(4) == validator.validate(4).isValid)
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
