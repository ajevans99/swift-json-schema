import Foundation
import Testing

@testable import JSONSchema

struct ResourceDialectTests {
  private let external = "https://example.com/external"
  private let rootID = "https://example.com/root"
  private let old = "http://json-schema.org/draft-07/schema#"
  private let modern = "https://json-schema.org/draft/2020-12/schema"

  @Test func aDraft7ExternalResourceIgnoresReferenceSiblings() throws {
    let validator = try Validator.compile(
      ["$ref": .string(external)],
      remoteSchemas: [
        external: [
          "$schema": .string(old),
          "$id": .string(external),
          "$ref": "#/definitions/item",
          "type": "number",
          "definitions": ["item": ["type": "string"]],
        ]
      ]
    )
    try expect(validator, "good", valid: true)
    try expect(validator, 42, valid: false, leaf: "type")
  }

  @Test func a2020ExternalResourceAppliesReferenceSiblingsFromDraft7Root() throws {
    let validator = try Validator.compile(
      ["$ref": .string(external)],
      dialect: .draft7,
      remoteSchemas: [
        external: [
          "$schema": .string(modern),
          "$id": .string(external),
          "$ref": "#/$defs/item",
          "maxLength": 3,
          "$defs": ["item": ["type": "string"]],
        ]
      ]
    )
    try expect(validator, "ok", valid: true)
    try expect(validator, "long", valid: false, leaf: "maxLength")
    try expect(validator, 42, valid: false, leaf: "type")
  }

  @Test func anEmbeddedResourceSelectsItsOwnDialectByIdentifier() throws {
    let validator = try Validator.compile([
      "$id": .string(rootID),
      "$ref": .string(external),
      "$defs": [
        "legacy": [
          "$schema": .string(old),
          "$id": .string(external),
          "properties": [
            "value": ["$ref": "#/definitions/item", "type": "number"]
          ],
          "definitions": ["item": ["type": "string"]],
        ]
      ],
    ])
    try expect(validator, ["value": "good"], valid: true)
    try expect(validator, ["value": 42], valid: false, leaf: "type")
  }

  @Test func aFragmentCrossingAnIntermediateResourceInheritsItsDialect() throws {
    let validator = try Validator.compile([
      "$id": .string(rootID),
      "$ref": "#/$defs/legacy/properties/value",
      "$defs": [
        "legacy": [
          "$schema": .string(old),
          "$id": .string(external),
          "properties": [
            "value": ["$ref": "#/definitions/item", "type": "number"]
          ],
          "definitions": ["item": ["type": "string"]],
        ]
      ],
    ])
    try expect(validator, "good", valid: true)
    try expect(validator, 42, valid: false, leaf: "type")
  }

  @Test func aDeclaredExternalDialectSurvivesDirectFragmentLookup() throws {
    let validator = try Validator.compile(
      ["$ref": .string(external + "#/definitions/target")],
      remoteSchemas: [
        external: [
          "$schema": .string(old),
          "$id": .string(external),
          "definitions": [
            "item": ["type": "string"],
            "target": ["$ref": "#/definitions/item", "type": "number"],
          ],
        ]
      ]
    )
    try expect(validator, "good", valid: true)
    try expect(validator, 42, valid: false, leaf: "type")
  }

  @Test func anUndeclaredExternalDocumentUsesTheRootDefaultNotTheReferringResource() throws {
    let legacy = "https://example.com/legacy"
    let validator = try Validator.compile(
      ["$ref": .string(legacy)],
      remoteSchemas: [
        legacy: ["$schema": .string(old), "$ref": .string(external)],
        external: [
          "$ref": "#/$defs/item",
          "maxLength": 3,
          "$defs": ["item": ["type": "string"]],
        ],
      ]
    )
    try expect(validator, "ok", valid: true)
    try expect(validator, "long", valid: false, leaf: "maxLength")
  }

  @Test func aRootDeclarationSelectsTheFallbackForUndeclaredExternalDocuments() throws {
    let validator = try Validator.compile(
      ["$schema": .string(old), "$ref": .string(external)],
      remoteSchemas: [
        external: [
          "$ref": "#/definitions/item",
          "type": "number",
          "definitions": ["item": ["type": "string"]],
        ]
      ]
    )
    try expect(validator, "good", valid: true)
    try expect(validator, 42, valid: false, leaf: "type")
  }

  @Test func anOrdinarySubschemaDoesNotSelectAnotherDialect() throws {
    let validator = try Validator.compile([
      "$defs": ["text": ["type": "string"]],
      "properties": [
        "value": [
          "$schema": .string(old),
          "$ref": "#/$defs/text",
          "maxLength": 3,
        ]
      ],
    ])
    try expect(validator, ["value": "ok"], valid: true)
    try expect(validator, ["value": "long"], valid: false, leaf: "maxLength")
  }

  @Test func aNestedResourceWithoutASchemaDeclarationInheritsTheContainingDialect() throws {
    let inner = "https://example.com/inner"
    let validator = try Validator.compile([
      "$id": .string(rootID),
      "$ref": .string(inner),
      "$defs": [
        "legacy": [
          "$schema": .string(old),
          "$id": .string(external),
          "definitions": [
            "inner": [
              "$id": .string(inner),
              "properties": ["value": ["$ref": "#/definitions/text", "type": "number"]],
              "definitions": ["text": ["type": "string"]],
            ]
          ],
        ]
      ],
    ])
    try expect(validator, ["value": "good"], valid: true)
    try expect(validator, ["value": 42], valid: false, leaf: "type")
  }

  @Test func aResourceDeclarationDoesNotInheritAnotherResourcesVocabularies() throws {
    let meta = "https://example.com/meta"
    let validator = try Validator.compile(
      [
        "$schema": .string(meta),
        "properties": [
          "legacy": [
            "$id": "https://example.com/old",
            "$schema": .string(old),
            "type": "string",
          ],
          "modern": [
            "$id": "https://example.com/new",
            "$schema": .string(modern),
            "type": "string",
          ],
          "ordinary": ["type": "string"],
        ],
      ],
      remoteSchemas: [
        meta: [
          "$id": .string(meta),
          "$schema": .string(modern),
          "$vocabulary": [
            "https://json-schema.org/draft/2020-12/vocab/core": true,
            "https://json-schema.org/draft/2020-12/vocab/applicator": true,
          ],
        ]
      ]
    )
    try expect(validator, ["legacy": "ok", "modern": "ok", "ordinary": 1], valid: true)
    try expect(validator, ["legacy": 1, "modern": "ok"], valid: false, leaf: "type")
    try expect(validator, ["legacy": "ok", "modern": 1], valid: false, leaf: "type")
  }

  @Test func twoDialectsInOneGraphRemainIndependentAcrossEvaluations() async throws {
    let validator = try Validator.compile(
      [
        "properties": [
          "legacy": ["$ref": .string(external)],
          "modern": ["$ref": "#/$defs/modern"],
        ],
        "$defs": [
          "modern": [
            "$ref": "#/$defs/text",
            "maxLength": 3,
          ],
          "text": ["type": "string"],
        ],
      ],
      remoteSchemas: [
        external: [
          "$schema": .string(old),
          "$ref": "#/definitions/text",
          "maxLength": 3,
          "definitions": ["text": ["type": "string"]],
        ]
      ]
    )
    await withTaskGroup(of: Bool.self) { group in
      for index in 0 ..< 32 {
        group.addTask {
          let input: JSONValue = [
            "legacy": "long", "modern": index.isMultiple(of: 2) ? "ok" : "long",
          ]
          let detailed = validator.validate(input)
          let valid = index.isMultiple(of: 2)
          return detailed.isEvaluationComplete && detailed.isValid == valid
            && validator.isValid(input) == valid
        }
      }
      for await matched in group { #expect(matched) }
    }
  }

  private func expect(
    _ validator: Validator,
    _ input: JSONValue,
    valid: Bool,
    leaf: String? = nil
  ) throws {
    // Check both modes cold and warm; no mode may silently switch dialect.
    for _ in 0 ..< 2 {
      let detailed = validator.validate(input)
      #expect(detailed.isEvaluationComplete)
      #expect(detailed.isValid == valid)
      #expect(validator.isValid(input) == valid)
      if let leaf {
        let errors = try #require(detailed.errors)
        #expect(leaves(errors).contains { $0.keyword == leaf })
      }
    }
  }

  private func leaves(_ errors: [ValidationError]) -> [ValidationError] {
    errors.flatMap { error in
      if let nested = error.errors, !nested.isEmpty { return leaves(nested) }
      return [error]
    }
  }
}
