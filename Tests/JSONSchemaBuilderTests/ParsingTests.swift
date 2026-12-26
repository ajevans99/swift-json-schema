import JSONSchema
import JSONSchemaBuilder
import Testing

struct ParsingTests {
  @Schemable enum TestEmotion: String { case happy, sad, angry }
  @Schemable struct TestPerson {
    let emotions: [TestEmotion: Int]
    let analysisNotes: String
  }
  @Test func patternProperties() throws {
    @JSONSchemaBuilder var sample:
      some JSONSchemaComponent<((), PatternPropertiesParseResult<String?>)>
    {
      JSONObject()
        .patternProperties {
          JSONProperty(key: "^x-") { JSONString() }
        }
    }

    let input: JSONValue = [
      "x-custom": "abc",
      "x-extra": "def",
      "other": 123,
    ]

    let result = sample.parse(input)

    let match1 = try #require(result.value?.1.matches["x-custom"])
    #expect(match1.value == "abc")
    let match2 = try #require(result.value?.1.matches["x-extra"])
    #expect(match2.value == "def")
  }

  @Test func additionalPropertiesValidation() throws {
    @JSONSchemaBuilder var sample:
      some JSONSchemaComponent<((), AdditionalPropertiesParseResult<Bool>)>
    {
      JSONObject()
        .additionalProperties { JSONBoolean() }
    }

    let input: JSONValue = [
      "extra1": true,
      "extra2": false,
      "extra3": true,
    ]

    let result = sample.parse(input)

    #expect(result.value?.1.matches.count == 3)
  }

  @Test func propertyNamesCapture() throws {
    enum Emotion: String, CaseIterable { case happy, sad, angry }

    @JSONSchemaBuilder var sample: some JSONSchemaComponent<((), CapturedPropertyNames<Emotion>)> {
      JSONObject()
        .propertyNames {
          JSONString()
            .enumValues { Emotion.allCases.map(\.rawValue) }
            .compactMap { @Sendable value in Emotion.init(rawValue: value) }
        }
    }

    let input: JSONValue = [
      "happy": true,
      "sad": false,
    ]

    let result = sample.parse(input)

    switch result {
    case .valid((_, let names)):
      #expect(Set(names.seen) == Set([.happy, .sad]))
      #expect(Set(names.raw) == Set(["happy", "sad"]))
    default:
      #expect(Bool(false), "Expected valid parse result with propertyNames capture")
    }
  }

  @Test func patternAndAdditionalProperties() throws {
    @JSONSchemaBuilder var sample:
      some JSONSchemaComponent<
        (((), PatternPropertiesParseResult<String?>), AdditionalPropertiesParseResult<Bool>)
      >
    {
      JSONObject()
        .patternProperties {
          JSONProperty(key: "^x-") { JSONString() }
        }
        .additionalProperties { JSONBoolean() }
    }

    let input: JSONValue = [
      "x-custom": "abc",
      "x-extra": "def",
      "other": true,
    ]

    let result = sample.parse(input)

    switch result {
    case .valid(((_, let patternResult), let additionalResult)):
      #expect(patternResult.matches.count == 2)
      #expect(additionalResult.matches.count == 1)
    default:
      #expect(
        Bool(false),
        "Expected valid parse result with both patternProperties and additionalProperties"
      )
    }
  }

  @Test func additionalPropertiesFalseValidation() throws {
    @JSONSchemaBuilder var sample: some JSONSchemaComponent<Void> {
      JSONObject()
        .additionalProperties(false)
    }

    let input: JSONValue = ["extra": true]

    let result = sample.parse(input)
    #expect(result.value != nil)

    #expect(throws: ParseAndValidateIssue.self) {
      _ = try sample.parseAndValidate(instance: "{\"extra\": true}")
    }
  }

  @Test func dictionaryWithEnumKeysParsing() throws {
    let input: JSONValue = [
      "emotions": ["happy": 1, "sad": 2],
      "analysisNotes": "hi",
    ]

    let result = TestPerson.schema.parse(input)
    let person = try #require(result.value)
    #expect(person.emotions[.happy] == 1)
    #expect(person.emotions[.sad] == 2)
    #expect(person.analysisNotes == "hi")
  }
}

struct JSONPrimitiveParsingTests {
  @Test func jsonNullParsesOnlyNull() {
    let schema = JSONNull()
    #expect(schema.parse(.null).value != nil)
    let invalid = schema.parse(.string("nope"))
    #expect(
      invalid.errors == [.typeMismatch(expected: .null, actual: .string("nope"))]
    )
  }

  @Test func jsonBooleanParsesTrueFalse() {
    let schema = JSONBoolean()
    #expect(schema.parse(.boolean(true)) == .valid(true))
    #expect(
      schema.parse(.integer(1))
        == .invalid([.typeMismatch(expected: .boolean, actual: .integer(1))])
    )
  }

  @Test func jsonIntegerParsesOnlyIntegers() {
    let schema = JSONInteger()
    #expect(schema.parse(.integer(42)) == .valid(42))
    #expect(
      schema.parse(.string("42"))
        == .invalid([.typeMismatch(expected: .integer, actual: .string("42"))])
    )
  }

  @Test func jsonNumberAcceptsIntegersAndDoubles() {
    let schema = JSONNumber()
    #expect(schema.parse(.integer(2)) == .valid(2))
    #expect(schema.parse(.number(3.14)) == .valid(3.14))
    #expect(
      schema.parse(.boolean(false))
        == .invalid([.typeMismatch(expected: .number, actual: .boolean(false))])
    )
  }

  @Test func jsonStringParsesOnlyStrings() {
    let schema = JSONString()
    #expect(schema.parse(.string("ok")) == .valid("ok"))
    #expect(
      schema.parse(.null)
        == .invalid([.typeMismatch(expected: .string, actual: .null)])
    )
  }
}

/// Definitions are only compiled once, however often components with the same one are built.
struct RepeatedParsingTests {
  private func maximum(_ literal: String) throws -> JSONNumber {
    try JSONNumber().maximum(JSONNumberLiteral(literal))
  }

  @Test func equalDefinitionsKeepTheirSpelling() throws {
    for literal in ["1", "1.0", "1", "10e-1"] {
      let component = try maximum(literal)
      let error = try #require(throws: ParseAndValidateIssue.self) {
        try component.parseAndValidate(2)
      }
      guard case .validationFailed(let result) = error else {
        Issue.record("\(error)")
        continue
      }
      #expect(result.errors?.map(\.message) == ["2 exceeds maximum value of \(literal)"])
    }
  }

  @Test func equalDefinitionsKeepTheirOrder() throws {
    func messages(_ limits: KeyValuePairs<String, any JSONSchemaComponent>) throws -> [String]? {
      let error = try #require(throws: ParseAndValidateIssue.self) {
        try JSONObject().dependentSchemas(limits).parseAndValidate(["a": 1, "b": 2])
      }
      guard case .validationFailed(let result) = error else { return nil }
      return result.errors?.first?.errors?.map(\.message)
    }
    let first = "Object has 2 properties which is less than minimum of 3"
    let second = "Object has 2 properties which is less than minimum of 4"
    let a = JSONObject().minProperties(3)
    let b = JSONObject().minProperties(4)
    #expect(try messages(["a": a, "b": b]) == [first, second])
    #expect(try messages(["b": b, "a": a]) == [second, first])
  }

  @Test func formatValidatorsOnlyApplyWhereTheyWereGiven() throws {
    let component = JSONString().format("email")
    let context = Context(
      dialect: .draft2020_12,
      formatValidators: DefaultFormatValidators.all
    )
    for _ in 0 ..< 2 {
      #expect(try component.parseAndValidate("no address") == "no address")
      #expect(throws: ParseAndValidateIssue.self) {
        try component.parseAndValidate("no address", validationContext: context)
      }
    }
  }

  @Test func moreDefinitionsThanAreRemembered() throws {
    for round in 0 ..< 2 {
      for limit in 0 ..< 200 {
        let component = try maximum("\(limit)")
        #expect(try component.parseAndValidate(.integer(limit)) == Double(limit), "\(round)")
        #expect(throws: ParseAndValidateIssue.self) {
          try component.parseAndValidate(.integer(limit + 1))
        }
      }
    }
  }
}

struct PropertyParsingTests {
  private final class Counter: Sendable {
    private let counts = LockIsolated<[String: Int]>([:])
    var values: [String: Int] { counts.read { $0 } }
    func count(_ name: String) { counts.withLock { $0[name, default: 0] += 1 } }
  }

  /// All properties are parsed exactly once, and all errors are reported in order.
  @Test func propertiesAfterAnInvalidOneAreParsedToo() {
    let counter = Counter()
    func property(
      _ name: String
    )
      -> JSONPropertyComponents.CompactMap<
        JSONProperty<JSONComponents.CompactMap<JSONInteger, Int>>, Int
      >
    {
      JSONProperty(key: name) {
        JSONInteger()
          .compactMap {
            counter.count(name)
            return $0 > 0 ? $0 : nil
          }
      }
      .required()
    }
    let object = JSONObject {
      property("a")
      property("b")
      property("c")
      property("d")
      property("e")
    }

    let parsed = object.parse(["a": 1, "b": 0, "c": 3, "e": -1])
    #expect(
      parsed.errors == [
        .compactMapValueNil(value: 0),
        .missingRequiredProperty(property: "d"),
        .compactMapValueNil(value: -1),
      ]
    )
    #expect(counter.values == ["a": 1, "b": 1, "c": 1, "e": 1])
  }

  @Test func requiredPropertiesCanBeNull() {
    let object = JSONObject {
      JSONProperty(key: "a") { JSONInteger().orNull(style: .type) }.required()
    }
    #expect(object.parse(["a": nil]).value == .some(nil))
    #expect(object.parse(["a": 1]).value == .some(1))
    #expect(object.parse([:]).errors == [.missingRequiredProperty(property: "a")])
  }

  @Test func optionalPropertiesCanBeNullOrMissing() {
    let object = JSONObject {
      JSONProperty(key: "a") { JSONInteger().orNull(style: .type) }.flatMapOptional()
    }
    #expect(object.parse(["a": nil]).value == .some(nil))
    #expect(object.parse(["a": 1]).value == .some(1))
    #expect(object.parse([:]).value == .some(nil))
    #expect(
      object.parse(["a": "b"]).errors == [.typeMismatch(expected: .integer, actual: "b")]
    )
  }
}
