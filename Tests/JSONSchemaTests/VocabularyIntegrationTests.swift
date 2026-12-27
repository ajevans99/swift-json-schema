import Foundation
import Testing

@testable import JSONSchema

struct VocabularyIntegrationTests {
  @Test func testRealWorldVocabularyScenario() throws {
    // Test a schema that mimics the official JSON Schema meta-schema
    let metaSchemaLike = """
      {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "$id": "https://example.com/my-schema",
          "$vocabulary": {
              "https://json-schema.org/draft/2020-12/vocab/core": true,
              "https://json-schema.org/draft/2020-12/vocab/applicator": true,
              "https://json-schema.org/draft/2020-12/vocab/validation": true,
              "https://json-schema.org/draft/2020-12/vocab/meta-data": true,
              "https://json-schema.org/draft/2020-12/vocab/format-annotation": true,
              "https://json-schema.org/draft/2020-12/vocab/content": true,
              "https://json-schema.org/draft/2020-12/vocab/unevaluated": true
          },
          "type": "object",
          "properties": {
              "name": { "type": "string" },
              "age": { "type": "number", "minimum": 0 }
          },
          "required": ["name"]
      }
      """

    let jsonData = metaSchemaLike.data(using: .utf8)!
    let rawSchema = try JSONDecoder().decode(JSONValue.self, from: jsonData)

    // Should successfully create the schema
    let schema = try Schema(rawSchema: rawSchema, context: .init(dialect: .draft2020_12))

    // Test validation with the schema
    let validInstance = JSONValue.object([
      "name": .string("John"),
      "age": .number(30),
    ])

    let result = schema.validate(validInstance)
    #expect(result.isValid)

    // Test with invalid instance
    let invalidInstance = JSONValue.object([
      "age": .number(-5)  // Missing required "name", invalid age
    ])

    let invalidResult = schema.validate(invalidInstance)
    #expect(!invalidResult.isValid)
  }

  @Test func testSchemaWithoutValidationVocabulary() throws {
    // Test a schema whose meta-schema omits the validation vocabulary which defines 'minimum'
    // When validation vocab is omitted, minimum should not work, so -5 should pass
    let schemaWithoutValidationVocab = """
      {
          "$schema": "https://example.com/no-validation",
          "type": "object",
          "properties": {
              "name": { "type": "string" },
              "age": { "type": "number", "minimum": 0 }
          },
          "required": ["name"]
      }
      """

    let jsonData = schemaWithoutValidationVocab.data(using: .utf8)!
    let rawSchema = try JSONDecoder().decode(JSONValue.self, from: jsonData)

    // Should successfully create the schema
    let schema = try Schema(
      rawSchema: rawSchema,
      context: .init(
        dialect: .draft2020_12,
        remoteSchema: [
          "https://example.com/no-validation": [
            "$vocabulary": [
              "https://json-schema.org/draft/2020-12/vocab/core": true,
              "https://json-schema.org/draft/2020-12/vocab/applicator": true,
              "https://json-schema.org/draft/2020-12/vocab/meta-data": true,
            ]
          ]
        ]
      )
    )

    // Test with -5 - this should pass because validation vocabulary is omitted
    // so 'minimum' keyword is not recognized/active
    let instanceWithNegative = JSONValue.object([
      "name": .string("John"),
      "age": .number(-5),
    ])

    let result = schema.validate(instanceWithNegative)
    #expect(
      result.isValid,
      "Validation should pass when validation vocabulary is omitted, so minimum constraint is ignored"
    )

    // Also test that type validation is also ignored (since type is in validation vocabulary)
    let instanceWithWrongType = JSONValue.object([
      "name": .string("John"),
      "age": .string("not a number"),
    ])

    let typeResult = schema.validate(instanceWithWrongType)
    #expect(
      typeResult.isValid,
      "Type validation should also be ignored since validation vocabulary is omitted"
    )
  }

  /// Reduced from OpenAPI 3.1's `schema-base/2022-10-07`, `dialect/base` and `meta/base`.
  @Test func openAPISchemaValidatesDocumentsWithSchemas() throws {
    let base = "https://spec.openapis.org/oas/3.1"
    let draft = Dialect.draft2020_12.rawValue
    let schema = try Schema(
      rawSchema: [
        "$id": .string("\(base)/schema-base/2022-10-07"),
        "$schema": .string(draft),
        "$ref": .string("\(base)/schema/2022-10-07"),
        "$defs": [
          "schema": ["$dynamicAnchor": "meta", "$ref": .string("\(base)/dialect/base")]
        ],
      ],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: [
          "\(base)/schema/2022-10-07": [
            "$id": .string("\(base)/schema/2022-10-07"),
            "$schema": .string(draft),
            "type": "object",
            "properties": [
              "components": [
                "properties": ["schemas": ["additionalProperties": ["$dynamicRef": "#meta"]]]
              ]
            ],
            "$defs": ["schema": ["$dynamicAnchor": "meta", "type": ["object", "boolean"]]],
          ],
          "\(base)/dialect/base": [
            "$id": .string("\(base)/dialect/base"),
            "$schema": .string(draft),
            "$vocabulary": [
              "https://json-schema.org/draft/2020-12/vocab/core": true,
              "https://json-schema.org/draft/2020-12/vocab/validation": true,
              "https://spec.openapis.org/oas/3.1/vocab/base": false,
            ],
            "$dynamicAnchor": "meta",
            "allOf": [["$ref": .string(draft)], ["$ref": .string("\(base)/meta/base")]],
          ],
          "\(base)/meta/base": [
            "$id": .string("\(base)/meta/base"),
            "$schema": .string(draft),
            "$vocabulary": ["https://spec.openapis.org/oas/3.1/vocab/base": true],
            "$dynamicAnchor": "meta",
            "type": ["object", "boolean"],
            "properties": ["discriminator": ["$ref": "#/$defs/discriminator"]],
            "$defs": [
              "discriminator": [
                "type": "object",
                "properties": ["propertyName": ["type": "string"]],
                "required": ["propertyName"],
              ]
            ],
          ],
        ]
      )
    )

    func document(_ schema: JSONValue) -> JSONValue { ["components": ["schemas": ["Pet": schema]]] }
    func leaves(_ errors: [ValidationError]) -> [ValidationError] {
      errors.flatMap { error in error.errors.map { $0.isEmpty ? [error] : leaves($0) } ?? [error] }
    }

    #expect(schema.validate(document(["discriminator": ["propertyName": "kind"]])).isValid)

    let errors = leaves(
      schema.validate(document(["discriminator": ["propertyName": 1]])).errors ?? []
    )
    #expect(errors.map(\.keyword) == ["type"])
    #expect(
      errors.map(\.instanceLocation.description)
        == ["#/components/schemas/Pet/discriminator/propertyName"]
    )
  }
}
