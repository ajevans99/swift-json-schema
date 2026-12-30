import Foundation
import Testing

@testable import JSONSchema

struct SchemaTests {
  @Test(arguments: [false, true])
  func metaValidationUsesReceiverWhenContextIsShared(invalidFirst: Bool) throws {
    let context = Context(dialect: .draft2020_12)
    let documents: [JSONValue] =
      invalidFirst ? [["minLength": -1], true] : [true, ["minLength": -1]]
    for (index, document) in documents.enumerated() {
      let uri = try #require(URL(string: "https://example.com/document-\(index)"))
      let schema = try Schema(rawSchema: document, context: context, baseURI: uri)
      #expect(try schema.validateAgainstMetaSchema().isValid == (document == true))
    }
  }

  @Test func trueBooleanSchema() throws {
    let truthy: JSONValue = .boolean(true)
    let schema = try Schema(rawSchema: truthy, context: Context(dialect: .draft2020_12))
    #expect(schema.validate(.integer(4)).isValid)
  }

  @Test func falseBooleanSchema() throws {
    let falsy: JSONValue = .boolean(false)
    let schema = try Schema(rawSchema: falsy, context: Context(dialect: .draft2020_12))
    #expect(schema.validate(.integer(4)).isValid == false)
  }

  @Test func invalidSchema() {
    let string = JSONValue.string("Not a valid schema.")
    #expect(throws: SchemaIssue.schemaShouldBeBooleanOrObject) {
      try Schema(rawSchema: string, context: Context(dialect: .draft2020_12))
    }
  }

  @Test func keywordCount() throws {
    let addressRawSchema: JSONValue = [
      "type": "object",
      "properties": [
        "street_address": ["type": "string"],
        "city": ["type": "string"],
        "state": ["type": "string"],
      ],
      "required": ["street_address", "city", "state"],
    ]

    let rawSchema: JSONValue = [
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "$vocabulary": [
        "https://json-schema.org/draft/2020-12/vocab/core": true,
        "https://json-schema.org/draft/2020-12/vocab/applicator": true,
        "https://json-schema.org/draft/2020-12/vocab/validation": true,
      ],
      "$id": "https://example.com/my-schema",
      "$ref": "https://example.com/another-schema#",
      "$defs": ["address": addressRawSchema],
      "$anchor": "addressAnchor",
      "$dynamicRef": "#dynamicAnchor",
      "$dynamicAnchor": "dynamicAnchor",
      "$comment": "This is a test schema to demonstrate identifier keywords.",
      "type": "object",
      "properties": [
        "name": ["type": "string"],
        "age": ["type": "integer"],
        "address": ["$ref": "#/$defs/address"],
      ],
      "required": ["name", "age"],
    ]
    let schema = try #require(
      try Schema(rawSchema: rawSchema, context: Context(dialect: .draft2020_12)).schema
        as? ObjectSchema
    )

    #expect(rawSchema.object?.keys.count == schema.keywords.count)
  }

  @Test func classifiedStoragePreservesSerializationOnlyKeywords() throws {
    let raw: JSONValue = [
      "$id": "https://example.test/schema",
      "$defs": ["positive": ["type": "integer", "minimum": 1]],
      "$comment": "not a validation step",
      "type": "integer",
      "minimum": 1,
      "title": "a number",
    ]
    let schema = try Schema(rawSchema: raw, context: .init(dialect: .draft2020_12))
    #expect(schema.jsonValue == raw)
    #expect(schema.validate(2).isValid)
    #expect(!schema.validate(0).isValid)
  }

  @Test func defsAndRefs() throws {
    let rawSchema: JSONValue = [
      "$defs": [
        "positiveInteger": [
          "type": "integer",
          "minimum": 1,
        ]
      ],
      "type": "object",
      "properties": [
        "age": ["$ref": "#/$defs/positiveInteger"]
      ],
    ]

    let validInstance: JSONValue = ["age": 1]
    let invalidInstance: JSONValue = ["age": 0]

    let schema = try Schema(rawSchema: rawSchema, context: Context(dialect: .draft2020_12))
    #expect(schema.validate(validInstance).isValid)
    #expect(schema.validate(invalidInstance).isValid == false)
  }

  @Test func validationResult() throws {
    let rawSchema: JSONValue = [
      "type": "object",
      "properties": [
        "name": ["type": "string"],
        "age": ["type": "integer", "minimum": 0],
      ],
    ]

    let instance: JSONValue = ["name": 123, "age": -5]

    let schema = try Schema(rawSchema: rawSchema, context: .init(dialect: .draft2020_12))
    let result = schema.validate(instance)
    #expect(result.isValid == false)
    #expect(result.errors?.count == 1)
    // The `properties` keyword still records its annotation (which property
    // names it applied to) even though both sub-validations failed — that
    // matches the spec definition ("the set of instance property names
    // matched by this keyword") and is what allows sibling
    // `unevaluatedProperties` to behave correctly.
    let propertiesAnnotation = result.annotations?.first
    #expect(propertiesAnnotation?.keyword == Keywords.Properties.name)
    #expect(propertiesAnnotation?.jsonValue == .array([.string("name"), .string("age")]))
  }

  @Test func validationOutputAPI() throws {
    let trueSchema = try Schema(rawSchema: .boolean(true), context: .init(dialect: .draft2020_12))
    let basicOutput = try trueSchema.validate(.string("ok"), output: .basic)
    let outputObject = try #require(basicOutput.object)
    #expect(outputObject["valid"] == .boolean(true))
    #expect(outputObject["keywordLocation"] == .string(""))
    #expect(outputObject["instanceLocation"] == .string(""))

    let falseSchema = try Schema(rawSchema: .boolean(false), context: .init(dialect: .draft2020_12))
    let flagOutput = try falseSchema.validate(.string("ok"), output: .flag)
    #expect(flagOutput == .boolean(false))

    let nestedSchema: JSONValue = [
      "type": "object",
      "properties": [
        "name": ["type": "string", "minLength": 2]
      ],
    ]

    let nestedInstance: JSONValue = ["name": "a"]
    let schema = try Schema(rawSchema: nestedSchema, context: .init(dialect: .draft2020_12))

    let detailedOutput = try schema.validate(nestedInstance, output: .detailed)
    let detailedObject = try #require(detailedOutput.object)
    let detailedErrors = try #require(detailedObject["errors"]?.array)
    #expect(detailedErrors.count == 1)
    let detailedLeaf = try #require(detailedErrors.first?.object)
    #expect(detailedLeaf["keywordLocation"] == .string("/properties/name/minLength"))

    let verboseOutput = try schema.validate(nestedInstance, output: .verbose)
    let verboseObject = try #require(verboseOutput.object)
    let verboseErrors = try #require(verboseObject["errors"]?.array)
    #expect(verboseErrors.count == 1)
    let verboseBranch = try #require(verboseErrors.first?.object)
    #expect(verboseBranch["keywordLocation"] == .string("/properties"))
    let nestedVerboseErrors = try #require(verboseBranch["errors"]?.array)
    let nestedVerboseLeaf = try #require(nestedVerboseErrors.first?.object)
    #expect(nestedVerboseLeaf["keywordLocation"] == .string("/properties/name/minLength"))
  }

  @Test func metaSchema() throws {
    let metaSchema = try Dialect.draft2020_12.loadMetaSchema()
    let result = metaSchema.validate(.object(["minLength": 1]))
    #expect(result.isValid == true)
  }

  @Test func metaSchemaLoadsHaveIndependentContexts() throws {
    let first = try Dialect.draft2020_12.loadMetaSchema()
    let second = try Dialect.draft2020_12.loadMetaSchema()
    #expect(first.context !== second.context)
    #expect(first.rawSchema == second.rawSchema)
    #expect(!first.validate(["properties": ["name": ["type": 1]]]).isValid)
    #expect(second.validate(["properties": ["name": ["type": "string"]]]).isValid)
    #expect(first.validate(["minLength": 1]).isValid)
  }

  @Test func cachedMetaSchemaDocumentsSupportConcurrentLoads() async throws {
    try await withThrowingTaskGroup(of: Bool.self) { group in
      for index in 0 ..< 32 {
        group.addTask {
          let schema = try Dialect.draft2020_12.loadMetaSchema()
          let valid = index.isMultiple(of: 2)
          let instance: JSONValue = ["properties": ["name": ["type": valid ? "string" : 1]]]
          let result = schema.validate(instance)
          return result.isEvaluationComplete && result.isValid == valid
        }
      }
      for try await correct in group {
        #expect(correct)
      }
    }
  }

  @Test func formatValidators() throws {
    let rawSchema: JSONValue = [
      "type": "string",
      "format": "uuid",
    ]

    let valid: JSONValue = .string("00000000-0000-0000-0000-000000000000")
    let invalid: JSONValue = .string("not-a-uuid")

    let schema = try Schema(
      rawSchema: rawSchema,
      context: Context(
        dialect: .draft2020_12,
        formatValidators: [UUIDFormatValidator()]
      )
    )

    #expect(schema.validate(valid).isValid)
    #expect(schema.validate(invalid).isValid == false)
  }

  @Test func metaschemaRejectsInvalidDefinitions() throws {
    let metaschema = try Dialect.draft2020_12.loadMetaSchema()
    let metaURL = try #require(URL(string: "https://json-schema.org/draft/2020-12/schema"))
    let metaAnchor = try #require(metaschema.context.documentDynamicAnchors[metaURL]?["meta"])
    #expect(metaAnchor.pointer == JSONPointer())
    let invalid: JSONValue = [
      "$defs": [
        "foo": [
          "type": 1
        ]
      ]
    ]

    let result = metaschema.validate(invalid)
    #expect(result.isValid == false, "\(result)")
  }

  @Test func validationMetaRejectsBadTypeKeyword() throws {
    let loader = try FileLoader<JSONValue>(
      bundle: .jsonSchemaResources
    )
    let rawSchema = try loader.loadFile(named: "validation")
    let schema = try Schema(
      rawSchema: rawSchema,
      context: Context(dialect: .draft2020_12),
      baseURI: URL(string: "https://json-schema.org/draft/2020-12/meta/validation")!
    )

    let result = schema.validate(["type": 1])
    #expect(result.isValid == false, "\(result)")
  }

  @Test func dynamicRefMetaValidationRejectsBadType() throws {
    let metaschema = try Dialect.draft2020_12.loadMetaSchema()
    let baseURL = try #require(URL(string: "https://json-schema.org/draft/2020-12/schema"))
    let dynamicRefSchema = try Schema(
      rawSchema: ["$dynamicRef": "#meta"],
      context: metaschema.context,
      baseURI: baseURL
    )

    let result = dynamicRefSchema.validate(["type": 1])
    #expect(result.isValid == false, "\(result)")
  }

  @Test func defsSchemaRejectsInvalidEntry() throws {
    let loader = try FileLoader<JSONValue>(
      bundle: .jsonSchemaResources
    )
    let raw = try loader.loadFile(named: "core")
    let defsSchema = try #require(raw.object?["properties"]?.object?["$defs"])
    let schema = try Schema(
      rawSchema: defsSchema,
      context: Context(dialect: .draft2020_12),
      baseURI: URL(string: "https://json-schema.org/draft/2020-12/meta/core")!
    )

    let result = schema.validate(["foo": ["type": 1]])
    #expect(result.isValid == false, "\(result)")
  }

  @Test func absoluteKeywordLocationLocalRef() throws {
    let baseURL = try #require(URL(string: "https://example.com/schemas/root"))
    let rawSchema: JSONValue = [
      "$id": JSONValue.string(baseURL.absoluteString),
      "$defs": [
        "nonEmpty": [
          "type": "string",
          "minLength": 2,
        ]
      ],
      "allOf": [
        ["$ref": "#/$defs/nonEmpty"]
      ],
    ]

    let schema = try Schema(
      rawSchema: rawSchema,
      context: Context(dialect: .draft2020_12),
      baseURI: baseURL
    )

    let result = schema.validate(.string(""))
    let allOfError = try #require(result.errors?.first)
    #expect(allOfError.keywordLocation == JSONPointer(tokens: ["allOf"]))

    let referenceFailure = try #require(allOfError.errors?.first)
    #expect(referenceFailure.keywordLocation == JSONPointer(tokens: ["allOf", "0", "$ref"]))

    let dereferencedError = try #require(referenceFailure.errors?.first)
    #expect(
      dereferencedError.keywordLocation
        == JSONPointer(tokens: ["allOf", "0", "$ref", "minLength"])
    )
    #expect(
      dereferencedError.absoluteKeywordLocation
        == URL(string: "https://example.com/schemas/root#/$defs/nonEmpty/minLength")
    )
  }

  @Test func chainedRefKeywordLocations() throws {
    let baseURL = try #require(URL(string: "https://example.com/chained"))
    let rawSchema: JSONValue = [
      "$id": JSONValue.string(baseURL.absoluteString),
      "$defs": [
        "A": ["$ref": "#/$defs/B"],
        "B": ["type": "integer"],
      ],
      "properties": [
        "x": ["$ref": "#/$defs/A"]
      ],
    ]

    let schema = try Schema(
      rawSchema: rawSchema,
      context: Context(dialect: .draft2020_12),
      baseURI: baseURL
    )

    let result = schema.validate(["x": "wrong"])
    #expect(result.isValid == false)

    let propertiesError = try #require(result.errors?.first)
    #expect(propertiesError.keywordLocation == JSONPointer(tokens: ["properties"]))

    let outerRefError = try #require(propertiesError.errors?.first)
    #expect(
      outerRefError.keywordLocation == JSONPointer(tokens: ["properties", "x", "$ref"])
    )

    // The inner $ref's location must be re-rooted under the outer $ref, not pasted at root.
    let innerRefError = try #require(outerRefError.errors?.first)
    #expect(
      innerRefError.keywordLocation
        == JSONPointer(tokens: ["properties", "x", "$ref", "$ref"])
    )
    #expect(
      innerRefError.absoluteKeywordLocation
        == URL(string: "https://example.com/chained#/$defs/A/$ref")
    )

    let typeError = try #require(innerRefError.errors?.first)
    #expect(
      typeError.keywordLocation
        == JSONPointer(tokens: ["properties", "x", "$ref", "$ref", "type"])
    )
    #expect(
      typeError.absoluteKeywordLocation
        == URL(string: "https://example.com/chained#/$defs/B/type")
    )
  }

  @Test func absoluteKeywordLocationRemoteRef() throws {
    let remoteURL = "https://example.com/strings.json"
    let remoteSchema: JSONValue = [
      "$id": JSONValue.string(remoteURL),
      "type": "string",
      "minLength": 5,
    ]

    let schema = try Schema(
      rawSchema: ["$ref": JSONValue.string(remoteURL)],
      context: Context(dialect: .draft2020_12, remoteSchema: [remoteURL: remoteSchema]),
      baseURI: URL(string: "https://example.com/root.json")!
    )

    let result = schema.validate(JSONValue.string("abc"))
    let refError = try #require(result.errors?.first)

    let dereferencedError = try #require(refError.errors?.first)
    #expect(dereferencedError.keywordLocation == JSONPointer(tokens: ["$ref", "minLength"]))
    #expect(
      dereferencedError.absoluteKeywordLocation
        == URL(string: "https://example.com/strings.json#/minLength")
    )
  }
}
