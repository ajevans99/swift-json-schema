import Testing

@testable import JSONSchema

struct MissingPropertiesTests {
  @Test func requiredReportsEveryMissingPropertyInSchemaOrder() throws {
    let schema = try Schema(instance: #"{"required":["d","a","b","c","b"]}"#)
    let result = schema.validate(["a": 1])
    let errors = try #require(result.errors)
    #expect(
      errors.map(\.message) == [
        "Required property 'd' is missing",
        "Required property 'b' is missing",
        "Required property 'c' is missing",
      ]
    )
    #expect(errors.allSatisfy { $0.keyword == "required" && $0.errors == nil })
    #expect(errors.allSatisfy { $0.keywordLocation == "/required" && $0.instanceLocation == "" })
    #expect(result.isEvaluationComplete)
  }

  @Test func dependentRequiredReportsEveryMissingProperty() throws {
    let schema = try Schema(
      instance: #"{"dependentRequired":{"a":["b","c"],"x":["y"],"d":["c"]}}"#
    )
    #expect(
      schema.validate(["a": 1, "d": 1]).errors?.map(\.message) == [
        "Property 'b' is missing, which is required when 'a' is present",
        "Property 'c' is missing, which is required when 'a' is present",
        "Property 'c' is missing, which is required when 'd' is present",
      ]
    )
  }

  /// Names that only differ in how they are encoded, or that contain the end of a message, can
  /// lead to the same one.
  @Test func dependentRequiredReportsEachMessageOnce() throws {
    let separator = "' is missing, which is required when '"
    let schema = try Schema(
      rawSchema: [
        "dependentRequired": [
          "a": ["\u{e9}", "e\u{301}", .string("b\(separator)x")],
          .init("x\(separator)a"): ["b"],
        ]
      ],
      context: Context(dialect: .draft2020_12)
    )
    let result = schema.validate(["a": 1, .init("x\(separator)a"): 1])
    #expect(
      result.errors?.map(\.message) == [
        "Property '\u{e9}\(separator)a' is present",
        "Property 'b\(separator)x\(separator)a' is present",
      ]
    )
  }

  @Test func aNameListedTwiceIsReportedOnce() throws {
    let required = try Schema(instance: #"{"required":["b","b"]}"#)
    #expect(required.validate([:]).errors?.map(\.message) == ["Required property 'b' is missing"])
    let dependent = try Schema(instance: #"{"dependentRequired":{"a":["b","b"]}}"#)
    #expect(dependent.validate(["a": 1]).errors?.count == 1)
  }

  /// Every error for a keyword has the locations a single one would have.
  @Test func locationsMatchThoseOfASingleMissingProperty() throws {
    let schema = try Schema(
      instance: ##"""
        {
          "$id": "https://example.com/root",
          "properties": {"child": {"$ref": "nested#/$defs/item"}},
          "$defs": {
            "nested": {
              "$id": "https://example.com/nested",
              "$defs": {"item": {"required": ["a", "b"]}}
            }
          }
        }
        """##
    )
    let single = try basicErrors(schema.validate(["child": ["b": 1]]))
    let both = try basicErrors(schema.validate(["child": [:]]))
    #expect(single.count == 1)
    #expect(both.count == 2)
    #expect(both.first == single.first)
    for key in ["keywordLocation", "absoluteKeywordLocation", "instanceLocation"] {
      #expect(both.last?.object?[key] == single.first?.object?[key])
    }
    #expect(both.last?.object?["error"] == "Required property 'b' is missing")
  }

  private func basicErrors(_ result: ValidationResult) throws -> [JSONValue] {
    try #require(try result.renderedOutput(level: .basic).object?["errors"]?.array)
  }
}
