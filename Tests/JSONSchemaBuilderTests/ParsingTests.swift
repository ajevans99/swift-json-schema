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

/// Components like clients write them, which don't know anything about the document around them.
private struct ClientComponent<Wrapped: JSONSchemaComponent>: JSONSchemaComponent {
  var wrapped: Wrapped
  var schemaValue: SchemaValue {
    get { wrapped.schemaValue }
    set { wrapped.schemaValue = newValue }
  }

  func parse(_ value: JSONValue) -> Parsed<Wrapped.Output, ParseIssue> { wrapped.parse(value) }
}

private struct ClientProperty<Wrapped: JSONPropertyComponent>: JSONPropertyComponent {
  let wrapped: Wrapped
  var key: String { wrapped.key }
  var isRequired: Bool { wrapped.isRequired }
  var value: Wrapped.Value { wrapped.value }

  func parse(_ input: [JSONKey: JSONValue]) -> Parsed<Wrapped.Output, ParseIssue> {
    wrapped.parse(input)
  }
}

private struct ClientProperties<Wrapped: PropertyCollection>: PropertyCollection {
  let wrapped: Wrapped
  var schemaValue: SchemaValue { wrapped.schemaValue }
  var requiredKeys: [String] { wrapped.requiredKeys }

  func validate(_ dictionary: [JSONKey: JSONValue]) -> Parsed<Wrapped.Output, ParseIssue> {
    wrapped.validate(dictionary)
  }
}

struct ClientComponentTests {
  /// Its branches can only be told apart by evaluating the whole document, because one of them has
  /// a reference.
  private var choice: JSONComposition.OneOf<String> {
    JSONComposition.OneOf(into: String.self) {
      JSONString().minLength(5).map { "long \($0)" }
      ShortString().map { "short \($0)" }
    }
  }

  private struct ShortString: JSONSchemaComponent {
    var schemaValue: SchemaValue = ["$ref": "#/$defs/short"]

    func parse(_ value: JSONValue) -> Parsed<String, ParseIssue> { JSONString().parse(value) }
  }

  private func document<Component: JSONSchemaComponent>(
    _ component: Component
  ) -> some JSONSchemaComponent<Component.Output> {
    var document = component
    document.schemaValue["$defs"] = ["short": ["maxLength": 3]]
    return document
  }

  @Test(
    arguments: [
      (["a": "abc", "b": ["abcdef", "abc"]], ["short abc", "long abcdef", "short abc"]),
      (["a": "abcd", "b": ["abcd", 1, "abc"]], nil),
      (["b": [["c"], "abc"]], nil),
      (["a": 1, "b": "abc"], nil),
      ([], nil),
    ] as [(JSONValue, [String]?)]
  )
  func clientComponentsKeepTheirPlaceInTheDocument(
    instance: JSONValue,
    expectedOutput: [String]?
  ) throws {
    let component = document(
      JSONObject {
        JSONProperty(key: "a") { choice }.required()
        JSONProperty(key: "b") { JSONArray { choice } }.required()
      }
      .map { (a: String, b: [String]) in [a] + b }
    )
    let clientComponent = document(
      ClientComponent(
        wrapped: JSONObject(
          with: {
            ClientProperties(
              wrapped: JSONPropertySchemaBuilder.buildBlock(
                ClientProperty(
                  wrapped: JSONProperty(key: "a") { ClientComponent(wrapped: choice) }.required()
                ),
                JSONProperty(key: "b") {
                  ClientComponent(wrapped: JSONArray { ClientComponent(wrapped: choice) })
                }
                .required()
              )
            )
          }
        )
      )
      .map { (a: String, b: [String]) in [a] + b }
    )
    #expect(clientComponent.schemaValue == component.schemaValue)
    #expect(component.parse(instance).value == expectedOutput)
    #expect(clientComponent.parse(instance) == component.parse(instance))

    let output = Result { try component.parseAndValidate(instance) }
    let clientOutput = Result { try clientComponent.parseAndValidate(instance) }
    #expect((try? output.get()) == expectedOutput)
    #expect((try? clientOutput.get()) == expectedOutput)
    #expect("\(clientOutput)" == "\(output)")
  }
}

struct IgnoredIssueTests {
  /// Rejects some values that its schema accepts.
  private static func only(_ accepted: String...) -> some JSONSchemaComponent<String> {
    JSONString().compactMap { accepted.contains($0) ? $0 : nil }
  }

  @Test func issuesWithPartsThatNeedNotBeValidAreDropped() {
    let object = JSONObject {
      JSONProperty(key: "anyOf") {
        JSONComposition.AnyOf(into: String.self) {
          Self.only("x")
          Self.only("y")
        }
      }
      JSONProperty(key: "not") { JSONComposition.Not { Self.only("x") } }
      JSONProperty(key: "names") { JSONObject().propertyNames { Self.only("x") } }
      JSONProperty(key: "patterns") {
        JSONObject().patternProperties { JSONProperty(key: "^y") { Self.only("x") } }
      }
      JSONProperty(key: "last") { JSONInteger() }
    }
    func instance(_ value: JSONValue, last: JSONValue) -> JSONValue {
      ["anyOf": value, "not": value, "names": ["y": 1], "patterns": ["y": value], "last": last]
    }

    let parsed = object.parse(instance("y", last: 1))
    #expect(parsed.errors == nil)
    #expect(parsed.value?.0 == "y")
    #expect(parsed.value?.2?.1.raw == [])
    #expect(parsed.value?.3?.1.matches.isEmpty == true)
    #expect(parsed.value?.4 == 1)
    #expect(
      object.parse(instance("y", last: "z")).errors
        == [.typeMismatch(expected: .integer, actual: "z")]
    )

    // The issues with the branches are only part of the one with the composition.
    #expect(
      object.parse(instance("z", last: "z")).errors
        == [
          .compositionFailure(
            type: .anyOf,
            reason: "did not match any",
            nestedErrors: [.compactMapValueNil(value: "z"), .compactMapValueNil(value: "z")]
          ),
          .typeMismatch(expected: .integer, actual: "z"),
        ]
    )
  }
}
