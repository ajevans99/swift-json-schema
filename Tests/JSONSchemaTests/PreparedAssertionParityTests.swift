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

  @Test(arguments: [
    #"{"type":["integer","unknown"]}"#,
    #"{"enum":[]}"#,
    #"{"minimum":"not a number"}"#,
  ])
  func malformedKeywordShapesKeepCompleteEvaluator(text: String) throws {
    let validator = try Validator.compile(schemaText: text)
    #expect(!validator.hasPreparedDecisionPlan)
    for input: JSONValue in [1, "string", nil] {
      #expect(validator.isValid(input) == validator.validate(input).isValid)
    }
  }
}
