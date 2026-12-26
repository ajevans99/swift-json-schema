import Foundation
import Testing

@testable import JSONSchema

struct Draft7Tests {
  @Test(arguments: [
    "http://json-schema.org/draft-07/schema#",
    "http://json-schema.org/draft-07/schema",
  ])
  func schemaKeywordSelectsDraft7(uri: String) throws {
    let schema = try Schema(
      rawSchema: ["$schema": .string(uri), "dependencies": ["a": ["b"]]],
      context: .init(dialect: .draft2020_12)
    )
    #expect(schema.validate(["a": 1, "b": 2]).isValid)
    #expect(!schema.validate(["a": 1]).isValid)
  }

  @Test func decodingKeepsDraft7Keywords() throws {
    let json = #"""
      {
        "$schema": "http://json-schema.org/draft-07/schema#",
        "items": [{ "type": "integer" }],
        "additionalItems": false
      }
      """#
    let schema = try JSONDecoder().decode(Schema.self, from: Data(json.utf8))
    #expect(schema.validate([1]).isValid)
    #expect(!schema.validate([1, 2]).isValid)
  }

  @Test func validatesAgainstDraft7MetaSchema() throws {
    let schema = try Schema(
      rawSchema: [
        "$schema": "http://json-schema.org/draft-07/schema#",
        "definitions": ["name": ["type": "string"]],
        "items": [["$ref": "#/definitions/name"]],
      ],
      context: .init(dialect: .draft2020_12)
    )
    #expect(try schema.validateAgainstMetaSchema().isValid)
    #expect(try !Dialect.draft7.validateSchema(["definitions": ["name": ["type": 1]]]).isValid)
  }

  @Test func metaSchemaSelfReferencesResolveWithinTheLoadedCopy() throws {
    let metaSchema = try Dialect.draft7.loadMetaSchema()
    let resolver = ReferenceResolver(
      context: metaSchema.context,
      referenceURI: "#",
      location: .init(),
      baseURI: try #require(URL(string: Dialect.draft7.metaSchemaURI))
    )
    let target = try resolver.resolveSchema(isDynamic: false)
    #expect(target.context.sharesStorage(with: metaSchema.context))
  }

  @Test func dependenciesReportsMissingPropertiesWithSchemaFailures() throws {
    let schema = try Schema(
      rawSchema: ["dependencies": ["a": ["b", "c"], "d": ["minProperties": 5]]],
      context: .init(dialect: .draft7)
    )
    let output = try schema.validate(["a": 1, "d": 2]).renderedOutput(level: .basic)
    let messages = output.object?["errors"]?.array?.compactMap { $0.object?["error"]?.string }
    #expect(
      messages == [
        "Property 'b' is missing, which is required when 'a' is present",
        "Property 'c' is missing, which is required when 'a' is present",
        "Object has 2 properties which is less than minimum of 5",
      ]
    )
  }
}
