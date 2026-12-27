import Foundation
import Testing

@testable import JSONSchema

struct VocabularyTests {
  private static let core = "https://json-schema.org/draft/2020-12/vocab/core"
  private static let validation = "https://json-schema.org/draft/2020-12/vocab/validation"
  private static let custom = "https://example.com/vocab"
  private static let metaSchemaURI = "https://example.com/meta"

  /// A schema whose `$schema` names a meta-schema that declares `vocabulary`.
  private func schema(
    _ rawSchema: JSONValue = ["$schema": .string(metaSchemaURI), "type": "string"],
    governedBy vocabulary: JSONValue
  ) throws -> Schema {
    try Schema(
      rawSchema: rawSchema,
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: [Self.metaSchemaURI: ["$vocabulary": vocabulary]]
      )
    )
  }

  // MARK: Vocabularies from the meta-schema named in `$schema`

  @Test func metaSchemaVocabulariesSelectKeywords() throws {
    let withValidation = try schema(governedBy: [
      Self.core: true, Self.validation: true,
    ])
    #expect(withValidation.validate("test").isValid)
    #expect(!withValidation.validate(1).isValid)

    let withoutValidation = try schema(governedBy: [Self.core: true])
    #expect(withoutValidation.validate(1).isValid)
  }

  @Test func unsupportedRequiredVocabularyIsRefused() {
    #expect(throws: SchemaIssue.unsupportedRequiredVocabulary(Self.custom)) {
      try schema(governedBy: [Self.core: true, Self.custom: true])
    }
  }

  @Test func unsupportedOptionalVocabularyIsIgnored() throws {
    let schema = try schema(governedBy: [
      Self.core: true, Self.validation: true, Self.custom: false,
    ])
    #expect(schema.validate("test").isValid)
    #expect(!schema.validate(1).isValid)
  }

  @Test(arguments: ["not an object", [core: "not a boolean"]] as [JSONValue])
  func malformedMetaSchemaVocabularyIsRefused(vocabulary: JSONValue) {
    #expect(throws: SchemaIssue.invalidVocabularyFormat) {
      try schema(governedBy: vocabulary)
    }
  }

  @Test(
    arguments: [metaSchemaURI, "meta", "\(metaSchemaURI)#", nil],
    [metaSchemaURI, "\(metaSchemaURI)#"]
  )
  func metaSchemaThatNamesItselfIsGovernedByItsOwnVocabulary(
    id: String?,
    schemaURI: String
  ) throws {
    func metaSchema(_ vocabulary: JSONValue) throws -> Schema {
      var rawSchema: JSONValue.Object = [
        "$schema": .string(schemaURI),
        "$vocabulary": vocabulary,
        "type": "string",
      ]
      rawSchema["$id"] = id.map(JSONValue.string)
      return try Schema(
        rawSchema: .object(rawSchema),
        context: Context(dialect: .draft2020_12),
        baseURI: #require(URL(string: Self.metaSchemaURI))
      )
    }
    #expect(try metaSchema([Self.core: true]).validate(1).isValid)
    #expect(throws: SchemaIssue.unsupportedRequiredVocabulary(Self.custom)) {
      try metaSchema([Self.custom: true])
    }
  }

  @Test func schemaIsNotItsOwnMetaSchemaWhenAnotherResourceIsNamed() throws {
    let base = try #require(URL(string: Self.metaSchemaURI))
    let own: JSONValue = [
      "$id": "other", "$schema": .string(Self.metaSchemaURI),
      "$vocabulary": [Self.core: true], "type": "string",
    ]
    let embedded: JSONValue = [
      "$schema": .string(Self.metaSchemaURI), "$vocabulary": [Self.core: true], "type": "string",
    ]
    let context = { Context(dialect: .draft2020_12) }
    #expect(try !Schema(rawSchema: own, context: context(), baseURI: base).validate(1).isValid)
    let parent = try Schema(rawSchema: ["not": embedded], context: context(), baseURI: base)
    #expect(parent.validate(1).isValid)
  }

  @Test func schemaIsNotItsOwnMetaSchemaWhenItsSubschemaIsNamed() throws {
    let schema = try Schema(
      rawSchema: [
        "$id": .string(Self.metaSchemaURI),
        "$schema": .string("\(Self.metaSchemaURI)#/$defs/other"),
        "$vocabulary": [Self.core: true],
        "$defs": ["other": [:]],
        "type": "string",
      ],
      context: Context(dialect: .draft2020_12)
    )
    #expect(schema.validate("test").isValid)
    #expect(!schema.validate(1).isValid)
  }

  @Test func referencedDocumentWithUnsupportedVocabularyIsAnError() throws {
    let schema = try Schema(
      rawSchema: ["$ref": "https://example.com/document"],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: [
          "https://example.com/document": ["$schema": .string(Self.metaSchemaURI)],
          Self.metaSchemaURI: ["$vocabulary": [Self.custom: true]],
        ]
      )
    )
    let error = try #require(schema.validate("test").errors?.first)
    #expect(error.keyword == "$ref")
    #expect(error.message.contains(Self.custom))
  }

  @Test func embeddedSchemaWithUnsupportedVocabularyKeepsItsSupportedKeywords() throws {
    let schema = try schema(
      ["properties": ["value": ["$schema": .string(Self.metaSchemaURI), "type": "string"]]],
      governedBy: [Self.validation: true, Self.custom: true]
    )
    #expect(schema.validate(["value": "test"]).isValid)
    #expect(!schema.validate(["value": 1]).isValid)
  }

  // MARK: `$vocabulary` in a schema that isn't being processed as a meta-schema

  private static let ownVocabularies: [JSONValue] = [
    [custom: true],
    [core: true],
    "not an object",
  ]

  @Test(arguments: ownVocabularies)
  func ownVocabularyIsIgnored(vocabulary: JSONValue) throws {
    let schema = try Schema(
      rawSchema: [
        "$schema": .string(Dialect.draft2020_12.rawValue),
        "$vocabulary": vocabulary,
        "type": "object",
        "properties": ["a": ["type": "string"]],
        "required": ["a"],
      ],
      context: Context(dialect: .draft2020_12)
    )
    #expect(schema.validate(["a": "test"]).isValid)
    #expect(schema.validate([:]).errors?.map(\.keyword) == ["required"])
    #expect(schema.validate(["a": 1]).errors?.map(\.keyword) == ["properties"])
  }

  @Test(arguments: ownVocabularies)
  func ownVocabularyIsIgnoredInReferencedMetaSchema(vocabulary: JSONValue) throws {
    let schema = try Schema(
      rawSchema: ["$ref": .string(Self.metaSchemaURI)],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: [
          Self.metaSchemaURI: ["$vocabulary": vocabulary, "type": "object", "required": ["a"]]
        ]
      )
    )
    #expect(schema.validate(["a": 1]).isValid)
    let error = try #require(schema.validate([:]).errors?.first)
    #expect(error.errors?.map(\.keyword) == ["required"])
  }

  @Test(arguments: ownVocabularies)
  func ownVocabularyIsIgnoredInSubschema(vocabulary: JSONValue) throws {
    let schema = try Schema(
      rawSchema: ["properties": ["value": ["$vocabulary": vocabulary, "type": "string"]]],
      context: Context(dialect: .draft2020_12)
    )
    #expect(schema.validate(["value": "test"]).isValid)
    #expect(!schema.validate(["value": 1]).isValid)
  }
}
