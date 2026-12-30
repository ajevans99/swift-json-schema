import Testing

@testable import JSONSchema

struct DecisionPlanTests {
  @Test func preparedChildrenAreReusedAndUnsupportedSchemasFallBack() throws {
    let supported = try Validator.compile(
      schemaText: #"{"properties":{"items":{"items":{"type":"integer"}}}}"#
    )
    let unsupported = try Validator.compile(
      schemaText: #"{"properties":{"items":{"items":{"$ref":"https://example.test/missing"}}}}"#
    )
    let malformed = try Validator.compile(schemaText: #"{"items":123}"#)
    #expect(supported.hasPreparedDecisionPlan)
    #expect(!unsupported.hasPreparedDecisionPlan)
    #expect(!malformed.hasPreparedDecisionPlan)
    #expect(supported.isValid(["items": [1, 2]]))
    #expect(!supported.isValid(["items": [1, "no"]]))
  }

  @Test(arguments: [
    #"{"type":"integer","minimum":-2,"exclusiveMaximum":3}"#,
    #"{"type":["number","null"],"enum":[1,2.0,null]}"#,
    #"{"type":"string","minLength":2,"maxLength":3}"#,
    #"{"items":{"type":"integer"},"minItems":1,"maxItems":3}"#,
    #"{"required":["é"],"properties":{"é":{"const":1}},"additionalProperties":false}"#,
    #"{"properties":{"list":{"items":{"type":"string","minLength":2}}},"minProperties":1}"#,
    #"{"oneOf":[{"type":"integer"},{"minimum":1}]}"#,
    #"{"allOf":[{"type":"integer"},{"not":{"const":0}}]}"#,
    #"{"anyOf":[{"type":"integer"},{"type":"string"}]}"#,
    #"{"not":{"multipleOf":0}}"#,
    #"{"properties":{"missing":{"$ref":"https://example.test/missing"}}}"#,
    #"{"$schema":"http://json-schema.org/draft-07/schema#","items":[{"type":"string"}]}"#,
    #"{"minLength":1.5}"#,
    #"{"minLength":999999999999999999999999999999999999999}"#,
  ])
  func decisionMatchesCompleteEvaluation(text: String) throws {
    let validator = try Validator.compile(schemaText: text)
    let values: [JSONValue] = [
      nil, true, false, -3, -2, 0, 1, 2, 3, 2.5, "", "a", "é", "e\u{301}", "👩🏽‍💻",
      [], [1, 2, 3], ["bad"], ["ok", "yes"], [:], ["é": 1], ["e\u{301}": 1],
      ["é": 2], ["é": 1, "other": 3], ["list": ["ok", "x"]], ["missing": 1],
    ]
    for value in values {
      #expect(validator.isValid(value) == validator.validate(value).isValid)
    }
  }
}
