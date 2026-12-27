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

  @Test(arguments: [
    ##"{"$ref":"#/definitions/value","definitions":{"value":{"type":"integer"}}}"##,
    ##"{"$ref":"#/properties/value","properties":{"value":{"type":"integer"}}}"##,
    ##"{"$ref":"#/$defs/value","$defs":{"value":{"type":"integer"}}}"##,
    ##"{"allOf":[{"$ref":"#/$defs/value"}],"$defs":{"value":{"type":"integer"}}}"##,
  ])
  func serializationKeepsReferenceTargets(source: String) throws {
    var object = try #require(try JSONValue.parse(source).object)
    object["$schema"] = .string(Dialect.draft7.rawValue)
    let schema = try Schema(rawSchema: .object(object), context: .init(dialect: .draft7))
    #expect(schema.jsonValue == .object(object))

    let decoded = try JSONDecoder().decode(Schema.self, from: JSONEncoder().encode(schema))
    #expect(decoded == schema)
    #expect(decoded.validate(1).isValid)
    #expect(!decoded.validate("a").isValid)
  }

  @Test func serializedReferenceSiblingsStayIgnored() throws {
    let schema = try Schema(
      rawSchema: [
        "$schema": "http://json-schema.org/draft-07/schema#",
        "$ref": "#/definitions/value",
        "definitions": ["value": ["type": "integer"]],
        "minimum": 10,
      ],
      context: .init(dialect: .draft7)
    )
    let decoded = try JSONDecoder().decode(Schema.self, from: JSONEncoder().encode(schema))
    #expect(decoded.jsonValue.object?["minimum"] == 10)
    #expect(decoded.validate(1).isValid)
  }

  @Test func additionalItemsValidatesWhenAPositionalItemFails() throws {
    let schema = try Schema(
      rawSchema: ["items": [["type": "string"]], "additionalItems": ["type": "string"]],
      context: .init(dialect: .draft7)
    )
    let output = try schema.validate([1, 2]).renderedOutput(level: .basic)
    let locations = output.object?["errors"]?.array?
      .compactMap {
        $0.object?["keywordLocation"]?.string
      }
    #expect(locations == ["/items/0/type", "/additionalItems/type"])

    let loop = try Schema(
      rawSchema: [
        "not": ["items": [false], "additionalItems": ["$ref": "#/not/additionalItems"]]
      ],
      context: .init(dialect: .draft7)
    )
    #expect(!loop.validate([1, 2]).isEvaluationComplete)
  }

  @Test(arguments: [
    (
      "https://json-schema.org/draft/2020-12/schema#/properties/definitions",
      ##"{"name":{"type":"string"}}"##, ##"{"name":5}"##
    ),
    (
      "https://json-schema.org/draft/2020-12/schema#meta", ##"{"type":"string"}"##, ##"{"type":1}"##
    ),
  ])
  func metaSchemaFragmentsUseTheMetaSchemaDialect(
    reference: String,
    valid: String,
    invalid: String
  )
    throws
  {
    let schema = try Schema(
      rawSchema: ["$ref": .string(reference)],
      context: .init(dialect: .draft7)
    )
    let accepted = schema.validate(try JSONValue.parse(valid))
    #expect(accepted.isValid && accepted.isEvaluationComplete)
    let rejected = schema.validate(try JSONValue.parse(invalid))
    #expect(!rejected.isValid && rejected.isEvaluationComplete)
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
