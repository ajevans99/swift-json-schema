import Testing

@testable import JSONSchema

struct RegexBracketCompatibilityTests {
  @Test(arguments: [
    (#"^(?=[^!*,;{}[\]~\n]+$)(?=(.*\w)).+$"#, "project-words", true),
    (#"^(?=[^!*,;{}[\]~\n]+$)(?=(.*\w)).+$"#, "project[words", false),
    (#"^[[]+$"#, "[[", true),
    (#"^[[]+$"#, "a", false),
    (#"^[\[]+$"#, "[", true),
    (#"^[\]]+$"#, "]", true),
    (#"^\[abc\]$"#, "[abc]", true),
    (#"^[a[b]$"#, "[", true),
    (#"^[a[b]$"#, "a", true),
    (#"^[a[b]$"#, "c", false),
    (#"^[a-z][[0-9]$"#, "a[", true),
    (#"^[a-z][[0-9]$"#, "a1", true),
    (#"^[é[日]+$"#, "é[日", true),
    (#"^[a[[b]+$"#, "a[[b", true),
    (#"^[\\[]+$"#, "\\[", true),
  ])
  func literalBracketMatchesECMAScript(pattern: String, input: String, valid: Bool) throws {
    for dialect in [Dialect.draft7, .draft2020_12] {
      let raw: JSONValue = ["pattern": .string(pattern)]
      let schema = try Schema(rawSchema: raw, context: .init(dialect: dialect))
      let validator = try Validator.compile(raw, dialect: dialect)
      #expect(schema.validate(.string(input)).isValid == valid)
      #expect(validator.isValid(.string(input)) == valid)
      let propertySchema: JSONValue = [
        "patternProperties": .object([JSONKey(pattern): true]),
        "additionalProperties": false,
      ]
      let object = try Validator.compile(propertySchema, dialect: dialect)
      #expect(object.isValid(.object([JSONKey(input): 1])) == valid)
    }
  }
}
