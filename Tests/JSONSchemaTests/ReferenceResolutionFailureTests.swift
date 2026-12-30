import Testing

@testable import JSONSchema

struct ReferenceResolutionFailureTests {
  @Test(arguments: ["$ref", "$dynamicRef"])
  func malformedReferenceUriIsOnlyDiagnosedWhenReached(keyword: String) throws {
    let raw: JSONValue = [
      "properties": [
        "value": .object([JSONKey(keyword): "https://[invalid"])
      ]
    ]
    let validator = try Validator.compile(raw)
    #expect(validator.isValid([:]))
    let result = validator.validate(["value": 1])
    #expect(!result.isValid)
    #expect(!validator.isValid(["value": 1]))
    let propertyIssue = try #require(result.errors?.first)
    let referenceIssue = try #require(propertyIssue.errors?.first)
    #expect(referenceIssue.keyword == keyword)
    #expect(referenceIssue.message.contains("Invalid reference URI"))
  }

  @Test(arguments: ["$ref", "$dynamicRef"])
  func failedResolutionCanBeRetriedAndSuccessIsCached(keyword: String) throws {
    let context = Context(dialect: .draft2020_12)
    let reference = "https://example.com/eventually-available"
    let schema = try Schema(
      rawSchema: .object([JSONKey(keyword): .string(reference)]),
      context: context
    )

    #expect(!schema.validate("hello").isValid)

    context.remoteSchemaStorage = [reference: ["type": "string"]]
    #expect(schema.validate("hello").isValid)
    #expect(!schema.validate(42).isValid)

    // Replacing the shared registry entry must not replace the initialized reference.
    context.cacheSchema(try Schema(rawSchema: false, context: context), at: reference)
    #expect(schema.validate("hello").isValid)
    #expect(!schema.validate(42).isValid)
  }

  @Test(
    arguments: ["$ref", "$dynamicRef"],
    ["#/$defs/missing", "#missing", "#/$defs/text/missing"]
  )
  func unresolvedFragmentDoesNotFallBackToTheReferencingRoot(
    keyword: String,
    reference: String
  ) throws {
    let schema = try Schema(
      rawSchema: .object([
        JSONKey(keyword): .string(reference),
        "$defs": ["text": ["type": "string"]],
      ]),
      context: Context(dialect: .draft2020_12)
    )
    let result = schema.validate("hello")
    #expect(!result.isValid)
    let error = try #require(result.errors?.first)
    #expect(error.keyword == keyword)
    #expect(error.message.contains("Unable to resolve"))
  }

  @Test(arguments: ["$ref", "$dynamicRef"])
  func aMissingFragmentInABooleanDocumentIsNotTheWholeDocument(keyword: String) throws {
    let schema = try Schema(
      rawSchema: .object([JSONKey(keyword): "https://example.com/boolean#/missing"]),
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: ["https://example.com/boolean": true]
      )
    )
    #expect(!schema.validate("hello").isValid)
  }

  @Test(arguments: ["", "#", "#/$defs/text", "#text"])
  func wholeDocumentsAndExistingFragmentsStillResolve(fragment: String) throws {
    let schema = try Schema(
      rawSchema: ["$ref": .string("https://example.com/document" + fragment)],
      context: Context(
        dialect: .draft2020_12,
        remoteSchema: [
          "https://example.com/document": [
            "type": "string",
            "$defs": ["text": ["$anchor": "text", "type": "string"]],
          ]
        ]
      )
    )
    #expect(schema.validate("hello").isValid)
    #expect(!schema.validate(42).isValid)
  }
}
