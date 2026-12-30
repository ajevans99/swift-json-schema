import Testing

@testable import JSONSchema

struct ResourceDiagnosticLocationTests {
  @Test func nestedObjectAndBooleanDiagnosticUrisAreRelativeToTheirResource() throws {
    let raw: JSONValue = [
      "$id": "https://example.com/root",
      "$ref": "https://example.com/child",
      "$defs": [
        "child": [
          "$id": "https://example.com/child",
          "properties": [
            "text": ["type": "string"],
            "forbidden": false,
          ],
        ]
      ],
    ]
    let validator = try Validator.compile(raw)
    let legacy = try Schema(rawSchema: raw, context: .init(dialect: .draft2020_12))
    let input: JSONValue = ["text": 1, "forbidden": true]
    for result in [legacy.validate(input), validator.validate(input)] {
      #expect(!result.isValid)
      let errors = leaves(result.errors ?? [])
      let type = try #require(errors.first { $0.keyword == "type" })
      let boolean = try #require(errors.first { $0.keyword == "boolean" })
      #expect(
        type.absoluteKeywordLocation?.absoluteString
          == "https://example.com/child#/properties/text/type"
      )
      #expect(
        boolean.absoluteKeywordLocation?.absoluteString
          == "https://example.com/child#/properties/forbidden"
      )
      #expect(type.keywordLocation == "/$ref/properties/text/type")
      #expect(boolean.keywordLocation == "/$ref/properties/forbidden")
    }
  }

  private func leaves(_ errors: [ValidationError]) -> [ValidationError] {
    errors.flatMap { error in
      if let nested = error.errors, !nested.isEmpty { return leaves(nested) }
      return [error]
    }
  }
}
