import Testing

@testable import JSONSchema

struct PreparedAssertionParityTests {
  @Test func indexedEnumerationAndNumericEqualityUseSamePredicate() throws {
    let values = (0 ..< 40).map(JSONValue.integer)
    let validator = try Validator.compile(["enum": .array(values)])
    #expect(validator.hasPreparedDecisionPlan)
    for (text, expected) in [
      ("0", true), ("32.0", true), ("39", true), ("40", false), ("32.1", false),
    ] {
      let input = try JSONValue.parse(text)
      #expect(validator.isValid(input) == expected)
      #expect(validator.validate(input).isValid == expected)
    }
  }

  @Test func typeAndExactBoundsHaveSharedDecisionsAndDiagnostics() throws {
    let validator = try Validator.compile(
      schemaText: """
        {"type":["integer","null"],"minimum":9007199254740993,"maximum":9007199254740994,
         "exclusiveMinimum":9007199254740992,"exclusiveMaximum":9007199254740995}
        """
    )
    #expect(validator.hasPreparedDecisionPlan)
    for (text, expected) in [
      ("null", true), ("9007199254740993.0", true), ("9007199254740994", true),
      ("9007199254740992", false), ("9007199254740995", false), ("9007199254740993.1", false),
      (#""not an integer""#, false),
    ] {
      let input = try JSONValue.parse(text)
      let result = validator.validate(input)
      #expect(validator.isValid(input) == expected)
      #expect(result.isValid == expected)
      #expect((result.errors?.isEmpty ?? true) == expected)
    }
  }

  @Test func countInstructionsReuseExactBoundsAndUnicodeScalarLengths() throws {
    let validator = try Validator.compile(
      schemaText:
        ##"{"properties":{"text":{"minLength":2,"maxLength":2},"items":{"minItems":1,"maxItems":2}},"minProperties":1,"maxProperties":2}"##
    )
    #expect(validator.hasPreparedDecisionPlan)
    for (input, expected) in [
      (["text": "e\u{301}", "items": [1]] as JSONValue, true),
      (["text": "é"] as JSONValue, false),
      (["text": "abc"] as JSONValue, false),
      (["items": []] as JSONValue, false),
      (["items": [1, 2, 3]] as JSONValue, false),
      ([:] as JSONValue, false),
      (["x": 1, "y": 2, "z": 3] as JSONValue, false),
    ] {
      #expect(validator.isValid(input) == expected)
      #expect(validator.validate(input).isValid == expected)
    }
    let huge = try Validator.compile(
      schemaText: ##"{"minLength":99999999999999999999999999999999}"##
    )
    #expect(!huge.hasPreparedDecisionPlan)
    #expect(!huge.isValid("two"))
    #expect(!huge.validate("two").isValid)
  }

  @Test func requiredUsesScalarExactKeysAndTreatsNullAsPresent() throws {
    let validator = try Validator.compile(["required": ["é", "e\u{301}", "absent"]])
    #expect(validator.hasPreparedDecisionPlan)
    let present: JSONValue = .object([
      JSONKey("é"): nil, JSONKey("e\u{301}"): 1, JSONKey("absent"): nil,
    ])
    let missing: JSONValue = .object([JSONKey("é"): nil])
    #expect(validator.isValid(present))
    #expect(validator.validate(present).isValid)
    #expect(!validator.isValid(missing))
    #expect(!validator.validate(missing).isValid)
  }

  @Test(arguments: [
    #"{"type":["integer","unknown"]}"#,
    #"{"enum":[]}"#,
    #"{"minimum":"not a number"}"#,
    #"{"maxItems":-1}"#,
    #"{"maxProperties":"not a number"}"#,
    #"{"required":["present",4]}"#,
  ])
  func malformedKeywordShapesKeepCompleteEvaluator(text: String) throws {
    let validator = try Validator.compile(schemaText: text)
    #expect(!validator.hasPreparedDecisionPlan)
    for input: JSONValue in [1, "string", nil] {
      #expect(validator.isValid(input) == validator.validate(input).isValid)
    }
  }
}
